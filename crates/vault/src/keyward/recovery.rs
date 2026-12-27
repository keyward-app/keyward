//! Recovery phrase: create, check by typing, and the way back in without a
//! password. The phrase and its keys never leave this module in any form but
//! the proof the server knows it by.

use base64::{engine::general_purpose::STANDARD as BASE64, Engine as _};
use keyward_kw::client::{Api, Device, Error};
use keyward_kw::crypto::{open_private_key, seal_blob, KdfParams, MasterKey};
use keyward_kw::model::{
    CreateRecoveryKeyReq, LoginResp, RecoveryFinishKdf, RecoveryFinishReq, RecoveryKeyStateDto, RecoveryOpenResp,
};
use keyward_kw::recovery::{
    build_recovery_material, derive_recovery_keys, open_recovery, sign_recovery_finish, RecoveryError,
    RecoveryFinishFields, RecoveryOpenResult,
};
use zeroize::Zeroizing;

use super::{kdf_fault, login, KwSession};
use crate::session::Session;

/// What a new password is derived with, the same as the web client's. An
/// account that has more keeps it: a device takes less for a downgrade and
/// does not sign in.
const KDF: KdfParams = KdfParams { memory: 65_536, iters: 3, parallel: 4 };

fn refuse(e: Error) -> anyhow::Error {
    match e {
        Error::RecoveryUnknown => keyward_core::fault!("err.recoveryUnknown"),
        Error::RecoveryMismatch => keyward_core::fault!("err.recoveryMismatch"),
        Error::RecoveryKeyGone => keyward_core::fault!("err.recoveryGone"),
        Error::RecoveryNonceInvalid => keyward_core::fault!("err.recoveryExpired"),
        Error::RecoveryPendingExists { .. } => keyward_core::fault!("err.recoveryPendingExists"),
        Error::SecondFactorRequired => keyward_core::fault!("err.recoveryNeedsCode"),
        Error::SecondFactorInvalid => keyward_core::fault!("err.badTwoFactor"),
        Error::BadCredentials => keyward_core::fault!("err.badPassword"),
        Error::Unauthorized => keyward_core::fault!("err.sessionEnded"),
        Error::Insecure => keyward_core::fault!("err.serverNeedsHttps"),
        e => keyward_core::fault!("err.recoveryFailed", "reason" => e),
    }
}

fn phrase_fault(e: RecoveryError) -> anyhow::Error {
    match e {
        RecoveryError::WrongWordCount(n) => keyward_core::fault!("err.recoveryWordCount", "n" => n),
        RecoveryError::UnknownWords(_, at) => {
            let at = at.iter().map(usize::to_string).collect::<Vec<_>>().join(", ");
            keyward_core::fault!("err.recoveryUnknownWords", "positions" => at)
        }
        RecoveryError::BadChecksum => keyward_core::fault!("err.recoveryChecksum"),
        _ => keyward_core::fault!("err.recoveryBlob"),
    }
}

/// The typed words, checked before anything is asked of the server.
pub(crate) fn parse(typed: &str) -> anyhow::Result<Zeroizing<[u8; 32]>> {
    keyward_kw::recovery::parse_phrase(typed).map(Zeroizing::new).map_err(phrase_fault)
}

fn token(db: &Session) -> anyhow::Result<&str> {
    db.access_token.as_deref().ok_or_else(|| keyward_core::fault!("err.noTokens"))
}

fn account(db: &Session) -> anyhow::Result<&KwSession> {
    db.keyward.as_ref().ok_or_else(|| keyward_core::fault!("err.noTokens"))
}

/// Repeating it with the same entropy is safe: the server answers with the
/// same row. `replace_pending` is the unchecked phrase the person agreed to
/// replace, not the latest one: another device may have made its own since.
pub(super) async fn create(
    api: &Api,
    db: &Session,
    entropy: &[u8; 32],
    password: &str,
    code: Option<&str>,
    replace_pending: Option<&str>,
) -> anyhow::Result<()> {
    let kw = account(db)?;
    let salt = BASE64.decode(&kw.kdf_salt).map_err(|_| keyward_core::fault!("err.nothingToUnlock"))?;
    let master = MasterKey::derive(password, &salt, &kw.kdf).map_err(kdf_fault)?;
    let keys = open_private_key(&kw.protected_private_key, &master.unlock_key(), &kw.user_id)
        .map_err(|_| keyward_core::fault!("err.badPassword"))?;
    let made = build_recovery_material(entropy, &keys.x25519_priv, &keys.ed25519_seed, &kw.user_id)
        .map_err(|e| keyward_core::fault!("err.recoveryFailed", "reason" => e))?;
    let body = CreateRecoveryKeyReq {
        auth_hash: BASE64.encode(master.auth_hash()),
        second_factor_code: code.map(str::to_string),
        recovery_auth: made.recovery_auth,
        blob: made.blob,
        recovery_public_key: made.recovery_public_key,
        recovery_public_key_sig: made.recovery_public_key_sig,
        replace_pending: replace_pending.map(str::to_string),
    };
    api.create_recovery_key(token(db)?, &body).await.map_err(refuse)?;
    Ok(())
}

/// Opens the server's copy with the typed words before telling the server to
/// rely on them.
pub(super) async fn confirm(api: &Api, db: &Session, entropy: &[u8; 32]) -> anyhow::Result<()> {
    let profile = &account(db)?.sync.as_ref().ok_or_else(|| keyward_core::fault!("err.noTokens"))?.profile;
    let keys = derive_recovery_keys(entropy);
    let hash: String = keys.auth_hash.iter().map(|b| format!("{b:02x}")).collect();
    let rows = api.list_recovery_keys(token(db)?).await.map_err(refuse)?;
    let row = rows.iter().find(|r| r.auth_hash == hash).ok_or_else(|| keyward_core::fault!("err.recoveryMismatch"))?;
    // An active phrase with another one waiting is the old paper; alone, it is
    // the new one whose answer was lost.
    let pending = row.state == "pending";
    if !pending && rows.len() > 1 {
        return Err(keyward_core::fault!("err.recoveryMismatch"));
    }
    let opened = open_recovery(
        entropy,
        &profile.user_id,
        &row.blob,
        &profile.public_key,
        &profile.identity_public_key,
        &row.recovery_public_key,
        &row.recovery_public_key_sig,
    )
    .map_err(phrase_fault)?;
    if !opened.recovery_key_trusted {
        return Err(keyward_core::fault!("err.recoveryBlob"));
    }
    if pending {
        api.confirm_recovery_key(token(db)?, &row.id, &BASE64.encode(keys.auth)).await.map_err(refuse)?;
    }
    Ok(())
}

/// The answer may be lost after the password was saved, also by a proxy that
/// answers for the server.
fn maybe_saved(e: &Error) -> bool {
    match e {
        Error::Unreachable(_) => true,
        Error::Other { status, .. } => *status >= 500 || (200..300).contains(status),
        _ => false,
    }
}

fn finish_body(
    entropy: &[u8; 32],
    account: &RecoveryOpenResp,
    keys: &RecoveryOpenResult,
    password: &str,
    kdf: &KdfParams,
    device: &Device<'_>,
) -> anyhow::Result<RecoveryFinishReq> {
    let broken = |what: &str| keyward_core::fault!("err.recoveryFailed", "reason" => what);
    let mut salt = [0u8; 16];
    rand::RngCore::fill_bytes(&mut rand::rngs::OsRng, &mut salt);
    let master = MasterKey::derive(password, &salt, kdf).map_err(kdf_fault)?;
    let (key, auth_hash) = (master.unlock_key(), Zeroizing::new(master.auth_hash()));
    let mut pair = Zeroizing::new([0u8; 64]);
    pair[..32].copy_from_slice(&keys.x25519_priv);
    pair[32..].copy_from_slice(&keys.ed25519_seed);
    let wrapped = seal_blob(&pair[..], &key.0, account.user_id.as_bytes()).map_err(|_| broken("the key was not wrapped"))?;
    // The server cannot check what it stores: a wrapping that does not open
    // would lose the vault.
    let again = open_private_key(&wrapped, &key, &account.user_id).map_err(|_| broken("the key does not open"))?;
    if again.x25519_priv != keys.x25519_priv || again.ed25519_seed != keys.ed25519_seed {
        return Err(broken("the key does not open"));
    }
    let nonce = BASE64.decode(&account.nonce).map_err(|_| broken("the nonce is not base64"))?;
    let salt = BASE64.encode(salt);
    let signature = sign_recovery_finish(
        &keys.ed25519_seed,
        &account.user_id,
        &nonce,
        &RecoveryFinishFields {
            auth_hash: &auth_hash,
            kdf_salt: &salt,
            kdf_type: kdf.kdf_type_str(),
            kdf_memory: kdf.memory,
            kdf_iters: kdf.iters,
            kdf_parallel: kdf.parallel,
            protected_private_key: &wrapped,
            device_id: device.id,
        },
    );
    Ok(RecoveryFinishReq {
        recovery_auth: BASE64.encode(derive_recovery_keys(entropy).auth),
        nonce: account.nonce.clone(),
        signature,
        new_auth_hash: BASE64.encode(*auth_hash),
        new_kdf_salt: salt,
        kdf: RecoveryFinishKdf {
            kdf_type: kdf.kdf_type_str().into(),
            memory: kdf.memory,
            iters: kdf.iters,
            parallel: kdf.parallel,
        },
        new_protected_private_key: wrapped,
        device_id: device.id.to_string(),
        device_name: Some(device.name.to_string()),
        platform: Some(device.platform.to_string()),
    })
}

/// Sets the new password, then signs in with it the usual way. `changed` runs
/// as soon as the old password is known to be dead, whatever comes after.
/// Everything starts from `open` each time: a nonce is good for one attempt.
pub(super) async fn recover(
    api: &Api,
    email: &str,
    known: Option<&KwSession>,
    entropy: &[u8; 32],
    password: &str,
    device: &Device<'_>,
    mut changed: impl FnMut(),
) -> anyhow::Result<(LoginResp, KwSession)> {
    let proof = Zeroizing::new(BASE64.encode(derive_recovery_keys(entropy).auth));
    let account = api.recovery_open(&proof).await.map_err(refuse)?;
    // The server finds the account by the phrase alone, so it may be another
    // one than the person is looking at.
    let known = known.filter(|k| k.user_id == account.user_id);
    if known.is_none() && account.email.trim().to_lowercase() != email.trim().to_lowercase() {
        return Err(keyward_core::fault!("err.recoveryOtherAccount", "email" => account.email));
    }
    let keys = open_recovery(
        entropy,
        &account.user_id,
        &account.blob,
        &account.public_key,
        &account.identity_public_key,
        &account.recovery_public_key,
        &account.recovery_public_key_sig,
    )
    .map_err(phrase_fault)?;

    let now = api.prelogin(&account.email).await.map_err(refuse)?;
    let mut kdf = KDF;
    for k in [Some(KdfParams { memory: now.kdf_memory, iters: now.kdf_iters, parallel: now.kdf_parallel }), known.map(|k| k.kdf.clone())]
        .into_iter()
        .flatten()
    {
        kdf.memory = kdf.memory.max(k.memory);
        kdf.iters = kdf.iters.max(k.iters);
        kdf.parallel = kdf.parallel.max(k.parallel);
    }
    kdf.check().map_err(kdf_fault)?;

    let body = finish_body(entropy, &account, &keys, password, &kdf, device)?;
    match api.recovery_finish(&body).await {
        Ok(_) => {
            changed();
            login::log_in(api, &account.email, password, device, known)
                .await
                .map_err(|e| keyward_core::fault!("err.recoveredSignIn", "reason" => e))
        }
        Err(e) if maybe_saved(&e) => {
            let entered = login::log_in(api, &account.email, password, device, known).await.map_err(|login| {
                // Only a refused password says that it was not saved.
                if login.to_string() == "err.badPassword" { refuse(e) } else { keyward_core::fault!("err.recoveryUnsure", "reason" => e) }
            })?;
            changed();
            Ok(entered)
        }
        Err(e) => Err(refuse(e)),
    }
}

/// A phrase just made: the words for the paper and the mark that tells one
/// paper from another.
pub struct NewPhrase {
    entropy: Zeroizing<[u8; 32]>,
}

impl NewPhrase {
    pub fn generate() -> Self {
        Self { entropy: Zeroizing::new(keyward_kw::recovery::generate_entropy()) }
    }

    pub fn words(&self) -> Vec<&'static str> {
        keyward_kw::recovery::words_from_entropy(&self.entropy)
    }

    pub fn mark(&self) -> String {
        keyward_kw::recovery::phrase_mark(&derive_recovery_keys(&self.entropy).auth_hash)
    }
}

impl crate::Vault {
    fn keyward_only(&self) -> anyhow::Result<Api> {
        if !self.is_keyward() {
            return Err(keyward_core::fault!("err.unsupportedByServer"));
        }
        Api::new(&self.identity().0).map_err(refuse)
    }

    /// As of the last sync. None: a server that knows no recovery phrases.
    pub fn recovery_state(&self) -> Option<RecoveryKeyStateDto> {
        self.session().ok()?.keyward.as_ref()?.sync.as_ref()?.profile.recovery_key.clone()
    }

    pub async fn create_recovery_phrase(
        &self,
        phrase: &NewPhrase,
        password: &str,
        code: Option<&str>,
        replace_pending: Option<&str>,
    ) -> anyhow::Result<()> {
        let api = self.keyward_only()?;
        // The sync refreshes the tokens under the account's lock.
        self.sync().await?;
        create(&api, &self.db()?, &phrase.entropy, password, code, replace_pending).await?;
        self.sync().await?;
        Ok(())
    }

    /// `typed` is what the person read from the paper.
    pub async fn confirm_recovery_phrase(&self, typed: &str) -> anyhow::Result<()> {
        let entropy = parse(typed)?;
        let api = self.keyward_only()?;
        self.sync().await?;
        confirm(&api, &self.db()?, &entropy).await?;
        self.sync().await?;
        Ok(())
    }

    /// A new master password without the old one. On success the account is
    /// signed in and open.
    pub async fn recover(&mut self, typed: &str, new_password: &str) -> anyhow::Result<()> {
        let entropy = parse(typed)?;
        if new_password.chars().count() < 12 {
            return Err(keyward_core::fault!("err.passwordTooShort"));
        }
        let api = self.keyward_only()?;
        let (_, email) = self.identity();
        let (id, name) = (login::device_id()?, login::device_name());
        let device = Device { id: &id, name: &name, platform: Api::platform() };
        // A session that does not read must not stand in the way of the last
        // hope, but it is not written over before the recovery went through.
        let mut db = crate::session::load(&self.account).ok().flatten().filter(|db| self.is_ours(db)).unwrap_or_default();
        let mut replaced = false;
        let entered = recover(&api, &email, db.keyward.as_ref(), &entropy, new_password, &device, || {
            replaced = true;
            // Both hold the old password, which opens nothing now.
            if let Err(e) = crate::biometric::forget(&email) {
                tracing::warn!(error = %e, "the password under Touch ID was not removed");
            }
            if let Err(e) = crate::pin::forget(&email) {
                tracing::warn!(error = %e, "the password under the PIN was not removed");
            }
        })
        .await;
        let (tokens, kw) = match entered {
            Ok(entered) => entered,
            Err(e) => {
                // The session on disk is the old password's: left as it is, it
                // would ask to be unlocked and refuse the new one.
                if replaced && db.keyward.is_some() {
                    db.access_token = None;
                    db.refresh_token = None;
                    self.save_db(&db)?;
                }
                return Err(e);
            }
        };
        db.access_token = Some(tokens.access_token);
        db.refresh_token = Some(tokens.refresh_token);
        db.keyward = Some(kw);
        self.save_db(&db)?;
        tracing::warn!(email = %email, "the master password was replaced with the recovery phrase");
        self.sync().await.map_err(|e| keyward_core::fault!("err.recoveredSignIn", "reason" => e))?;
        self.unlock(new_password)
    }
}

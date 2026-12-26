//! Logging in to keyward-server: prelogin, KDF checks, the password proof.

use base64::Engine as _;
use keyward_kw::client::{Api, Device, Error};
use keyward_kw::crypto::{KdfParams, MasterKey};

use super::{kdf_fault, KwSession};

/// A refusal of the server in words of ours. A wrong password is the same
/// fault as Bitwarden's.
pub(crate) fn refuse(e: Error) -> anyhow::Error {
    match e {
        Error::BadCredentials => keyward_core::fault!("err.badPassword"),
        Error::WeakKdf => keyward_core::fault!("err.kdfTooWeak"),
        Error::Insecure => keyward_core::fault!("err.serverNeedsHttps"),
        e => keyward_core::fault!("err.loginFailed", "reason" => e),
    }
}

/// The parameters the server asks for, checked: not below the floors and not
/// below what this account was last derived with.
pub(crate) fn checked(asked: KdfParams, known: Option<&KdfParams>) -> anyhow::Result<()> {
    asked.check().map_err(kdf_fault)?;
    let Some(known) = known else { return Ok(()) };
    if asked.memory < known.memory || asked.iters < known.iters || asked.parallel < known.parallel {
        return Err(keyward_core::fault!("err.kdfDowngrade"));
    }
    Ok(())
}

/// Prelogin, then the proof of the password, then the tokens. The session
/// comes back without a user id: the first sync says it.
pub(crate) async fn log_in(
    api: &Api,
    email: &str,
    password: &str,
    device: &Device<'_>,
    known: Option<&KwSession>,
) -> anyhow::Result<(keyward_kw::model::LoginResp, KwSession)> {
    let pre = api.prelogin(email).await.map_err(refuse)?;
    if pre.kdf_type != "argon2id" {
        return Err(keyward_core::fault!("err.kdfTooWeak"));
    }
    let kdf = KdfParams { memory: pre.kdf_memory, iters: pre.kdf_iters, parallel: pre.kdf_parallel };
    checked(kdf.clone(), known.map(|k| &k.kdf))?;
    let salt = base64::engine::general_purpose::STANDARD
        .decode(&pre.kdf_salt)
        .map_err(|_| keyward_core::fault!("err.loginFailed", "reason" => "the KDF salt is not base64"))?;
    let master = MasterKey::derive(password, &salt, &kdf).map_err(kdf_fault)?;
    let hash = zeroize::Zeroizing::new(base64::engine::general_purpose::STANDARD.encode(master.auth_hash()));
    let answer = api.login(email, &hash, device).await.map_err(refuse)?;
    let session = KwSession {
        user_id: known.map(|k| k.user_id.clone()).unwrap_or_default(),
        device_id: device.id.to_string(),
        kdf,
        kdf_salt: pre.kdf_salt,
        protected_private_key: answer.protected_private_key.clone(),
        personal_orgs: Vec::new(),
        sync: None,
    };
    Ok((answer, session))
}

/// This computer's id for keyward-server, which wants a UUID. The shared
/// `device_id` file may hold rbw's, which need not be one: then a file of its
/// own is used.
pub(crate) fn device_id() -> anyhow::Result<String> {
    let shared = crate::device_id()?;
    if keyward_kw::client::is_uuid(&shared) {
        return Ok(shared);
    }
    let ours = keyward_core::paths::device_id_file().with_file_name("device_id_keyward");
    if let Some(id) = std::fs::read_to_string(&ours).ok().map(|s| s.trim().to_string()).filter(|s| keyward_kw::client::is_uuid(s)) {
        return Ok(id);
    }
    let id = keyward_kw::client::random_uuid();
    keyward_core::paths::write_private(&ours, id.as_bytes())
        .map_err(|e| keyward_core::fault!("err.sessionNotSaved", "reason" => e))?;
    Ok(id)
}

#[cfg(target_os = "macos")]
fn computer_name() -> Option<String> {
    let out = std::process::Command::new("/usr/sbin/scutil").args(["--get", "ComputerName"]).output().ok()?;
    out.status.success().then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

#[cfg(not(target_os = "macos"))]
fn computer_name() -> Option<String> {
    std::fs::read_to_string("/etc/hostname").ok()
}

/// The name the account's device list shows: this computer's, up to 100
/// characters.
pub(crate) fn device_name() -> String {
    let host = computer_name()
        .map(|h| h.trim().chars().take(100).collect::<String>())
        .filter(|h| !h.is_empty());
    host.unwrap_or_else(|| "keyward desktop".into())
}

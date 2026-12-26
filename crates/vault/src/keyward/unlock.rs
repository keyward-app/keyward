//! Unlocking: the master password opens the wrapped private key. Only the
//! 32-byte X25519 secret is kept in memory; vault keys are unwrapped from it
//! when something is read.

use base64::Engine as _;
use keyward_kw::crypto::{open_private_key, CryptoError, MasterKey};
use zeroize::Zeroizing;

use super::{kdf_fault, KwSession};

pub(crate) fn unlock(password: &str, session: &KwSession) -> anyhow::Result<Zeroizing<[u8; 32]>> {
    if session.user_id.is_empty() {
        return Err(keyward_core::fault!("err.nothingToUnlock"));
    }
    let salt = base64::engine::general_purpose::STANDARD
        .decode(&session.kdf_salt)
        .map_err(|_| keyward_core::fault!("err.nothingToUnlock"))?;
    // The stored parameters pass the floors again: a session file altered on
    // disk must not weaken the derivation.
    let master = MasterKey::derive(password, &salt, &session.kdf).map_err(kdf_fault)?;
    let material = open_private_key(&session.protected_private_key, &master.unlock_key(), &session.user_id)
        .map_err(|e| match e {
            CryptoError::DecryptFail => keyward_core::fault!("err.badPassword"),
            _ => keyward_core::fault!("err.nothingToUnlock"),
        })?;
    Ok(Zeroizing::new(material.x25519_priv))
}

/// Whether the password opens the very key the vault is open with.
pub(crate) fn opens(password: &str, session: &KwSession, mine: &[u8; 32]) -> anyhow::Result<bool> {
    match unlock(password, session) {
        Ok(opened) => Ok(*opened == *mine),
        Err(e) if e.to_string() == "err.badPassword" => Ok(false),
        Err(e) => Err(e),
    }
}

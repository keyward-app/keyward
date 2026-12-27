//! A keyward-server account: the counterparts of Bitwarden's login, unlock,
//! sync and read. Transport and cryptography are `keyward-kw`; this layer is
//! what the vault keeps on disk and in memory. `lib.rs` only dispatches here.

pub(crate) mod login;
pub(crate) mod read;
pub(crate) mod recovery;
pub(crate) mod sync;
pub(crate) mod unlock;
pub(crate) mod write;

#[cfg(test)]
mod tests;

use keyward_kw::crypto::KdfParams;
use keyward_kw::model::SyncResp;

/// The part of the sealed session that belongs to keyward-server: the KDF the
/// account was derived with (the floor against a later downgrade), the
/// wrapped private key and the last sync answer, all ciphertext.
#[derive(Clone, serde::Serialize, serde::Deserialize)]
pub(crate) struct KwSession {
    /// Empty until the first sync says it.
    pub user_id: String,
    /// The id the login was made with: the server refreshes tokens only for it.
    pub device_id: String,
    pub kdf: KdfParams,
    /// The server's salt, base64.
    pub kdf_salt: String,
    pub protected_private_key: String,
    /// Organisations the account's own: a sync does not say which.
    #[serde(default)]
    pub personal_orgs: Vec<String>,
    #[serde(default)]
    pub sync: Option<SyncResp>,
}

/// The server's refusal of a KDF, in words of ours.
pub(crate) fn kdf_fault(e: keyward_kw::crypto::CryptoError) -> anyhow::Error {
    match e {
        keyward_kw::crypto::CryptoError::WeakKdf(_) => keyward_core::fault!("err.kdfTooWeak"),
        e => keyward_core::fault!("err.loginFailed", "reason" => e),
    }
}

//! End-to-end cryptography mirroring the keyward-server TypeScript/Swift packages.
//!
//! Blob format: version(0x01,1 byte) || nonce(12) || ciphertext || tag(16)  — base64 on the wire.
//! Sealed format: version(0x01,1 byte) || libsodium crypto_box_seal output.
//! Item AAD: "keyward:item:v1" || u32_be(len) || vault_id || u32_be(len) || item_id || u32_be(len) || item_type.
//! KDF: Argon2id → 32-byte master_key; HKDF-SHA256(master_key, salt=∅, info) → unlock_key / auth_hash.

use aes_gcm::{
    aead::{Aead, KeyInit, Payload},
    Aes256Gcm, Nonce,
};
use argon2::{Algorithm, Argon2, Params, Version};
use base64::{engine::general_purpose::STANDARD as BASE64, Engine};
use crypto_box::{PublicKey as X25519Pub, SecretKey as X25519Sec};
use hkdf::Hkdf;
use rand::rngs::OsRng;
use sha2::Sha256;
use zeroize::Zeroize;

// ── Error ─────────────────────────────────────────────────────────────────────

#[derive(Debug, thiserror::Error)]
pub enum CryptoError {
    #[error("KDF error: {0}")]
    Kdf(String),
    #[error("KDF params too weak: {0}")]
    WeakKdf(&'static str),
    #[error("blob too short")]
    BlobTooShort,
    #[error("unsupported version byte {0:#04x}")]
    UnsupportedVersion(u8),
    #[error("decryption failed")]
    DecryptFail,
    #[error("base64 decode error: {0}")]
    Base64(#[from] base64::DecodeError),
    #[error("bad protected_private_key: expected 64-byte plaintext")]
    BadPrivateKeyLen,
}

// ── KDF ───────────────────────────────────────────────────────────────────────

pub const KDF_MEMORY_MIN: u32 = 65_536;
pub const KDF_MEMORY_MAX: u32 = 1_048_576;
pub const KDF_ITERS_MIN: u32 = 3;
pub const KDF_ITERS_MAX: u32 = 10;
pub const KDF_PARALLEL_MIN: u32 = 1;
pub const KDF_PARALLEL_MAX: u32 = 16;

/// Argon2id parameters received from the server. Use [`KdfParams::check`] before trusting them.
#[derive(Clone, serde::Serialize, serde::Deserialize)]
pub struct KdfParams {
    pub memory: u32,   // KiB
    pub iters: u32,
    pub parallel: u32,
}

impl KdfParams {
    /// The KDF type name as it appears on the wire (always "argon2id" for now).
    pub fn kdf_type_str(&self) -> &'static str {
        "argon2id"
    }

    /// Reject values below the §3.2 floors (downgrade-defense).
    pub fn check(&self) -> Result<(), CryptoError> {
        if self.memory < KDF_MEMORY_MIN {
            return Err(CryptoError::WeakKdf("memory below floor"));
        }
        if self.memory > KDF_MEMORY_MAX {
            return Err(CryptoError::WeakKdf("memory above ceiling"));
        }
        if self.iters < KDF_ITERS_MIN {
            return Err(CryptoError::WeakKdf("iters below floor"));
        }
        if self.iters > KDF_ITERS_MAX {
            return Err(CryptoError::WeakKdf("iters above ceiling"));
        }
        if self.parallel < KDF_PARALLEL_MIN {
            return Err(CryptoError::WeakKdf("parallel below floor"));
        }
        if self.parallel > KDF_PARALLEL_MAX {
            return Err(CryptoError::WeakKdf("parallel above ceiling"));
        }
        Ok(())
    }
}

/// 32-byte Argon2id master key. Zeroizes on drop; never printed.
pub struct MasterKey([u8; 32]);

impl MasterKey {
    /// Derive master_key = Argon2id(password, salt, params). Runs params.check() first.
    pub fn derive(password: &str, salt: &[u8], params: &KdfParams) -> Result<Self, CryptoError> {
        params.check()?;
        let argon_params =
            Params::new(params.memory, params.iters, params.parallel, Some(32))
                .map_err(|e| CryptoError::Kdf(e.to_string()))?;
        let argon = Argon2::new(Algorithm::Argon2id, Version::V0x13, argon_params);
        let mut key = [0u8; 32];
        argon
            .hash_password_into(password.as_bytes(), salt, &mut key)
            .map_err(|e| CryptoError::Kdf(e.to_string()))?;
        Ok(MasterKey(key))
    }

    /// auth_hash = HKDF-SHA256(master_key, salt=∅, info="keyward:auth").
    pub fn auth_hash(&self) -> [u8; 32] {
        hkdf_expand(&self.0, b"keyward:auth")
    }

    /// Raw 32 bytes — use only for tests or when the caller must pass the bytes somewhere.
    pub fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }

    /// unlock_key = HKDF-SHA256(master_key, salt=∅, info="keyward:enc").
    pub fn unlock_key(&self) -> UnlockKey {
        UnlockKey(hkdf_expand(&self.0, b"keyward:enc"))
    }
}

impl Drop for MasterKey {
    fn drop(&mut self) {
        self.0.zeroize();
    }
}

// No Debug impl — secret material must not leak into logs.

/// 32-byte AES-256-GCM encryption key derived from the master key. Zeroizes on drop.
pub struct UnlockKey(pub [u8; 32]);

impl Drop for UnlockKey {
    fn drop(&mut self) {
        self.0.zeroize();
    }
}

fn hkdf_expand(prk: &[u8], info: &[u8]) -> [u8; 32] {
    // Salt = empty slice, matching the TS `new Uint8Array(0)` / RFC 5869 §2.2.
    let hk = Hkdf::<Sha256>::new(Some(&[]), prk);
    let mut out = [0u8; 32];
    hk.expand(info, &mut out).expect("HKDF 32-byte expand always fits");
    out
}

// ── AES-256-GCM blob ─────────────────────────────────────────────────────────

const BLOB_VERSION: u8 = 0x01;
const NONCE_LEN: usize = 12;
const TAG_LEN: usize = 16;
const BLOB_MIN: usize = 1 + NONCE_LEN + TAG_LEN; // version + nonce + empty-ct-tag

/// Decrypt `version || nonce || ct+tag` (base64) → plaintext. AAD is bound.
pub fn open(blob_b64: &str, key: &[u8; 32], aad: &[u8]) -> Result<Vec<u8>, CryptoError> {
    let blob = BASE64.decode(blob_b64)?;
    if blob.len() < BLOB_MIN {
        return Err(CryptoError::BlobTooShort);
    }
    if blob[0] != BLOB_VERSION {
        return Err(CryptoError::UnsupportedVersion(blob[0]));
    }
    let nonce = Nonce::try_from(&blob[1..1 + NONCE_LEN]).expect("nonce slice is 12 bytes");
    let ct = &blob[1 + NONCE_LEN..];
    let key_arr: &[u8; 32] = key;
    Aes256Gcm::new_from_slice(key_arr)
        .expect("32-byte key")
        .decrypt(&nonce, Payload { msg: ct, aad })
        .map_err(|_| CryptoError::DecryptFail)
}

/// Encrypt plaintext → base64(`version || nonce || ct+tag`). AAD is bound.
pub fn seal_blob(plaintext: &[u8], key: &[u8; 32], aad: &[u8]) -> Result<String, CryptoError> {
    use rand::RngCore;
    let mut nonce_bytes = [0u8; NONCE_LEN];
    OsRng.fill_bytes(&mut nonce_bytes);
    let nonce = Nonce::try_from(nonce_bytes.as_slice()).expect("nonce slice is 12 bytes");
    let ct = Aes256Gcm::new_from_slice(key)
        .expect("32-byte key")
        .encrypt(&nonce, Payload { msg: plaintext, aad })
        .map_err(|_| CryptoError::DecryptFail)?;
    let mut blob = Vec::with_capacity(1 + NONCE_LEN + ct.len());
    blob.push(BLOB_VERSION);
    blob.extend_from_slice(&nonce);
    blob.extend_from_slice(&ct);
    Ok(BASE64.encode(&blob))
}

// ── Item AAD ─────────────────────────────────────────────────────────────────

const ITEM_AAD_PREFIX: &[u8] = b"keyward:item:v1";

/// Build the GCM AAD that binds a ciphertext to its vault/item/type context.
/// Format: prefix || u32_be(len(vault_id)) || vault_id || … for item_id, item_type.
pub fn item_aad(vault_id: &str, item_id: &str, item_type: &str) -> Vec<u8> {
    fn len_prefix(s: &str) -> impl Iterator<Item = u8> + '_ {
        let len = s.len() as u32;
        len.to_be_bytes().into_iter().chain(s.bytes())
    }
    ITEM_AAD_PREFIX
        .iter()
        .copied()
        .chain(len_prefix(vault_id))
        .chain(len_prefix(item_id))
        .chain(len_prefix(item_type))
        .collect()
}

// ── Sealed box ───────────────────────────────────────────────────────────────

const SEALED_VERSION: u8 = 0x01;

/// Open a sealed blob (`version || crypto_box_seal(payload, recipient_pub)`) with the recipient's X25519 secret key.
pub fn open_sealed(blob_b64: &str, x25519_secret: &X25519Sec) -> Result<Vec<u8>, CryptoError> {
    let blob = BASE64.decode(blob_b64)?;
    if blob.is_empty() {
        return Err(CryptoError::BlobTooShort);
    }
    if blob[0] != SEALED_VERSION {
        return Err(CryptoError::UnsupportedVersion(blob[0]));
    }
    x25519_secret
        .unseal(&blob[1..])
        .map_err(|_| CryptoError::DecryptFail)
}

/// [`open_sealed`] with the secret key as its 32 raw bytes.
pub fn open_sealed_bytes(blob_b64: &str, x25519_secret: &[u8; 32]) -> Result<Vec<u8>, CryptoError> {
    open_sealed(blob_b64, &X25519Sec::from(*x25519_secret))
}

/// Seal a payload to a recipient X25519 public key → base64(`version || crypto_box_seal(payload, pub)`).
pub fn seal_to_public_key(
    plaintext: &[u8],
    recipient_pub: &X25519Pub,
) -> Result<String, CryptoError> {
    let sealed = recipient_pub
        .seal(&mut OsRng, plaintext)
        .map_err(|_| CryptoError::DecryptFail)?;
    let mut blob = Vec::with_capacity(1 + sealed.len());
    blob.push(SEALED_VERSION);
    blob.extend_from_slice(&sealed);
    Ok(BASE64.encode(&blob))
}

// ── Private key unwrapping ────────────────────────────────────────────────────

/// Private key material recovered from `protected_private_key`.
pub struct PrivateKeyMaterial {
    pub x25519_priv: [u8; 32],
    pub ed25519_seed: [u8; 32],
}

impl Drop for PrivateKeyMaterial {
    fn drop(&mut self) {
        self.x25519_priv.zeroize();
        self.ed25519_seed.zeroize();
    }
}

/// Decrypt `protected_private_key` blob using `unlock_key` (enc_key) with `user_id` as AAD.
/// Plaintext layout: x25519_priv(32) || ed25519_seed(32).
pub fn open_private_key(
    blob_b64: &str,
    unlock_key: &UnlockKey,
    user_id: &str,
) -> Result<PrivateKeyMaterial, CryptoError> {
    let pt = open(blob_b64, &unlock_key.0, user_id.as_bytes())?;
    if pt.len() != 64 {
        return Err(CryptoError::BadPrivateKeyLen);
    }
    let mut x25519_priv = [0u8; 32];
    let mut ed25519_seed = [0u8; 32];
    x25519_priv.copy_from_slice(&pt[..32]);
    ed25519_seed.copy_from_slice(&pt[32..]);
    Ok(PrivateKeyMaterial { x25519_priv, ed25519_seed })
}

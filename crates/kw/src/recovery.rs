//! Recovery phrase crypto (design §recovery, shared vectors pinned in tests/recovery.json).
//!
//! Entropy flow:
//!   32-byte OS random → BIP-39 24 words (8-bit checksum, English)
//!   HKDF-SHA256(entropy, salt=∅, info) → enc_key / auth_token / box_priv
//!   blob = 0x01 || nonce(12) || AES-256-GCM(x25519_priv||ed25519_seed, aad) || tag(16)  = 93 bytes
//!
//! The blob AAD is `b"keyward:recovery:v1:" || user_id.to_lowercase()`.
//! recovery_auth sent on the wire is base64(HKDF(entropy, "keyward:recovery:auth")).
//! auth_hash stored on the server is SHA-256(recovery_auth).

use base64::{engine::general_purpose::STANDARD as BASE64, Engine};
use bip39::Language;
use crypto_box::SecretKey as X25519Sec;
use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use hkdf::Hkdf;
use rand::RngCore;
use sha2::{Digest, Sha256};
use zeroize::Zeroize;

use crate::crypto::{open, seal_blob, CryptoError};

// ── Error ─────────────────────────────────────────────────────────────────────

#[derive(Debug, thiserror::Error)]
pub enum RecoveryError {
    #[error("expected 24 words, got {0}")]
    WrongWordCount(usize),
    #[error("unknown words at positions: {0}")]
    UnknownWords(String, Vec<usize>),
    #[error("checksum mismatch — one or more words are wrong")]
    BadChecksum,
    #[error("blob invalid: {0}")]
    BlobInvalid(&'static str),
    #[error("the blob's keys are not this account's")]
    KeysDiffer,
    #[error("crypto error: {0}")]
    Crypto(#[from] CryptoError),
}

impl RecoveryError {
    /// One-based positions of unrecognised words, if any.
    pub fn positions(&self) -> Option<&[usize]> {
        if let Self::UnknownWords(_, p) = self { Some(p) } else { None }
    }
}

// ── Constants ─────────────────────────────────────────────────────────────────

const ENTROPY_LEN: usize = 32;
const WORD_COUNT: usize = 24;
const BITS_PER_WORD: usize = 11;
/// 1(version) + 12(nonce) + 64(plaintext) + 16(tag)
const BLOB_LEN: usize = 93;

const AAD_PREFIX: &[u8] = b"keyward:recovery:v1:";
const INFO_ENC: &[u8] = b"keyward:recovery:enc";
const INFO_AUTH: &[u8] = b"keyward:recovery:auth";
const INFO_BOX: &[u8] = b"keyward:recovery:box";
const CTX_PUB: &[u8] = b"keyward:recovery:pub:v1";
const CTX_FINISH: &[u8] = b"keyward:recovery:finish:v1";
const CTX_PUBKEY: &[u8] = b"keyward:pubkey:v1";

// ── HKDF helper (empty salt, matching the TS empty Uint8Array) ────────────────

fn hkdf_expand(ikm: &[u8], info: &[u8]) -> [u8; 32] {
    let hk = Hkdf::<Sha256>::new(Some(&[]), ikm);
    let mut out = [0u8; 32];
    hk.expand(info, &mut out).expect("HKDF 32-byte expand always fits");
    out
}

// ── Phrase encode / decode ────────────────────────────────────────────────────

/// Generate 32 OS-random bytes suitable as recovery entropy.
pub fn generate_entropy() -> [u8; ENTROPY_LEN] {
    let mut b = [0u8; ENTROPY_LEN];
    rand::rngs::OsRng.fill_bytes(&mut b);
    b
}

/// Encode 32 bytes of entropy as 24 BIP-39 English words (8-bit checksum).
pub fn words_from_entropy(entropy: &[u8; ENTROPY_LEN]) -> Vec<&'static str> {
    let checksum = Sha256::digest(entropy)[0];
    // 32 bytes entropy + 1 byte checksum = 264 bits → 24 × 11 bits
    let extended: [u8; 33] = {
        let mut e = [0u8; 33];
        e[..32].copy_from_slice(entropy);
        e[32] = checksum;
        e
    };
    let list = Language::English.word_list();
    (0..WORD_COUNT)
        .map(|word| {
            let mut index = 0usize;
            for bit in 0..BITS_PER_WORD {
                let at = word * BITS_PER_WORD + bit;
                let byte = extended[at >> 3];
                index = (index << 1) | (((byte >> (7 - (at & 7))) & 1) as usize);
            }
            list[index]
        })
        .collect()
}

/// Parse a typed phrase (any case, any whitespace). Returns the 32-byte entropy on success.
/// Errors: `WrongWordCount`, `UnknownWords` (with 1-based positions), `BadChecksum`.
pub fn parse_phrase(typed: &str) -> Result<[u8; ENTROPY_LEN], RecoveryError> {
    let words: Vec<&str> = typed.split_whitespace().collect();
    if words.len() != WORD_COUNT {
        return Err(RecoveryError::WrongWordCount(words.len()));
    }
    let english = Language::English;
    let mut bad_positions = Vec::new();
    let mut indexes = Vec::with_capacity(WORD_COUNT);
    for (i, w) in words.iter().enumerate() {
        let lower = w.to_lowercase();
        // trim() is implicit in split_whitespace
        match english.find_word(&lower) {
            Some(idx) => indexes.push(idx as usize),
            None => bad_positions.push(i + 1),
        }
    }
    if !bad_positions.is_empty() {
        return Err(RecoveryError::UnknownWords(
            format!("unknown words at positions: {}", bad_positions.iter().map(|n| n.to_string()).collect::<Vec<_>>().join(", ")),
            bad_positions,
        ));
    }
    // Reconstruct 33 bytes (264 bits) from 24 × 11-bit indexes
    let mut extended = [0u8; 33];
    for (word, &index) in indexes.iter().enumerate() {
        for bit in 0..BITS_PER_WORD {
            let at = word * BITS_PER_WORD + bit;
            if (index >> (BITS_PER_WORD - 1 - bit)) & 1 != 0 {
                extended[at >> 3] |= 0x80 >> (at & 7);
            }
        }
    }
    let entropy: &[u8; 32] = extended[..32].try_into().unwrap();
    let checksum_byte = extended[32];
    if Sha256::digest(entropy)[0] != checksum_byte {
        return Err(RecoveryError::BadChecksum);
    }
    Ok(*entropy)
}

// ── Key derivation ────────────────────────────────────────────────────────────

/// All keys derived from recovery entropy. Zeroize on drop; never printed.
pub struct RecoveryKeys {
    /// AES-256-GCM key for the blob.
    pub enc: [u8; 32],
    /// Raw auth token; base64 of this is sent on the wire.
    pub auth: [u8; 32],
    /// SHA-256(auth); hex of this is stored on the server.
    pub auth_hash: [u8; 32],
    /// X25519 private key (recovery box key).
    pub box_priv: [u8; 32],
    /// X25519 public key corresponding to box_priv.
    pub box_pub: [u8; 32],
}

impl Drop for RecoveryKeys {
    fn drop(&mut self) {
        self.enc.zeroize();
        self.auth.zeroize();
        self.auth_hash.zeroize();
        self.box_priv.zeroize();
        self.box_pub.zeroize();
    }
}

// No Debug impl — secret material must not leak into logs.

pub fn derive_recovery_keys(entropy: &[u8; ENTROPY_LEN]) -> RecoveryKeys {
    let enc = hkdf_expand(entropy, INFO_ENC);
    let auth = hkdf_expand(entropy, INFO_AUTH);
    let auth_hash: [u8; 32] = Sha256::digest(auth).into();
    let box_priv = hkdf_expand(entropy, INFO_BOX);
    let box_pub: [u8; 32] = *X25519Sec::from(box_priv).public_key().as_bytes();
    RecoveryKeys { enc, auth, auth_hash, box_priv, box_pub }
}

/// 4-character uppercase mark that tells one paper from another (first 4 hex chars of auth_hash).
pub fn phrase_mark(auth_hash: &[u8; 32]) -> String {
    format!("{:02X}{:02X}", auth_hash[0], auth_hash[1])
}

// ── Blob seal / open ──────────────────────────────────────────────────────────

fn blob_aad(user_id: &str) -> Vec<u8> {
    let lower = user_id.to_lowercase();
    let mut aad = Vec::with_capacity(AAD_PREFIX.len() + lower.len());
    aad.extend_from_slice(AAD_PREFIX);
    aad.extend_from_slice(lower.as_bytes());
    aad
}

/// Encrypt the account's private key material into a 93-byte recovery blob (base64).
pub fn seal_recovery_blob(
    enc: &[u8; 32],
    x25519_priv: &[u8; 32],
    ed25519_seed: &[u8; 32],
    user_id: &str,
) -> Result<String, CryptoError> {
    let mut plaintext = [0u8; 64];
    plaintext[..32].copy_from_slice(x25519_priv);
    plaintext[32..].copy_from_slice(ed25519_seed);
    let aad = blob_aad(user_id);
    let result = seal_blob(&plaintext, enc, &aad);
    plaintext.zeroize();
    result
}

/// Decrypt a recovery blob returned by the server.
/// Returns zeroize-on-drop private key material.
pub fn open_recovery_blob(
    enc: &[u8; 32],
    blob_b64: &str,
    user_id: &str,
) -> Result<RecoveryPrivKeys, RecoveryError> {
    let raw = BASE64.decode(blob_b64).map_err(|_| RecoveryError::BlobInvalid("blob is not valid base64"))?;
    if raw.len() != BLOB_LEN {
        return Err(RecoveryError::BlobInvalid("blob must be 93 bytes"));
    }
    if raw[0] != 0x01 {
        return Err(RecoveryError::BlobInvalid("unsupported blob version"));
    }
    let aad = blob_aad(user_id);
    let pt = open(blob_b64, enc, &aad)?;
    if pt.len() != 64 {
        return Err(RecoveryError::BlobInvalid("blob decrypted to wrong length"));
    }
    let mut keys = RecoveryPrivKeys { x25519_priv: [0u8; 32], ed25519_seed: [0u8; 32] };
    keys.x25519_priv.copy_from_slice(&pt[..32]);
    keys.ed25519_seed.copy_from_slice(&pt[32..]);
    Ok(keys)
}

/// Private keys recovered from the blob. Zeroizes on drop; never printed.
pub struct RecoveryPrivKeys {
    pub x25519_priv: [u8; 32],
    pub ed25519_seed: [u8; 32],
}

impl std::fmt::Debug for RecoveryPrivKeys {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RecoveryPrivKeys").finish_non_exhaustive()
    }
}

impl Drop for RecoveryPrivKeys {
    fn drop(&mut self) {
        self.x25519_priv.zeroize();
        self.ed25519_seed.zeroize();
    }
}

// ── Build recovery material (for create) ──────────────────────────────────────

/// All fields needed for POST /account/recovery-key (except auth_hash and second_factor_code).
pub struct RecoveryMaterial {
    pub recovery_auth: String,
    pub blob: String,
    pub recovery_public_key: String,
    pub recovery_public_key_sig: String,
}

/// Build the material for creating a recovery key from the account's unlocked private keys.
pub fn build_recovery_material(
    entropy: &[u8; ENTROPY_LEN],
    x25519_priv: &[u8; 32],
    ed25519_seed: &[u8; 32],
    user_id: &str,
) -> Result<RecoveryMaterial, CryptoError> {
    let keys = derive_recovery_keys(entropy);
    let blob = seal_recovery_blob(&keys.enc, x25519_priv, ed25519_seed, user_id)?;
    let pub_msg = pub_message(user_id, &keys.box_pub);
    let sk = SigningKey::from_bytes(ed25519_seed);
    let sig = sk.sign(&pub_msg);
    Ok(RecoveryMaterial {
        recovery_auth: BASE64.encode(keys.auth),
        blob,
        recovery_public_key: BASE64.encode(keys.box_pub),
        recovery_public_key_sig: BASE64.encode(sig.to_bytes()),
    })
}

fn pub_message(user_id: &str, box_pub: &[u8; 32]) -> Vec<u8> {
    let lower = user_id.to_lowercase();
    let mut msg = Vec::with_capacity(CTX_PUB.len() + lower.len() + 32);
    msg.extend_from_slice(CTX_PUB);
    msg.extend_from_slice(lower.as_bytes());
    msg.extend_from_slice(box_pub);
    msg
}

// ── Open recovery ─────────────────────────────────────────────────────────────

/// Result of opening a server-provided recovery blob.
pub struct RecoveryOpenResult {
    pub x25519_priv: [u8; 32],
    pub ed25519_seed: [u8; 32],
    /// False when the server's recovery_public_key or its signature does not match this phrase.
    /// A wrong recovery_public_key MUST NOT block recovery, but MUST block confirm.
    pub recovery_key_trusted: bool,
}

impl std::fmt::Debug for RecoveryOpenResult {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RecoveryOpenResult")
            .field("recovery_key_trusted", &self.recovery_key_trusted)
            .finish_non_exhaustive()
    }
}

impl Drop for RecoveryOpenResult {
    fn drop(&mut self) {
        self.x25519_priv.zeroize();
        self.ed25519_seed.zeroize();
    }
}

/// Open a recovery blob returned by /recovery/open and check that it holds the account's keys.
/// `BLOB_INVALID` means the wrong phrase or a damaged blob; `KEYS_DIFFER` means the blob opened
/// but the keys are not this account's (the server's protected_private_key and the blob disagree).
pub fn open_recovery(
    entropy: &[u8; ENTROPY_LEN],
    user_id: &str,
    blob_b64: &str,
    // 97-byte signed envelope: 0x01 || x25519_pub(32) || ed25519_sig(64)
    public_key_b64: &str,
    identity_public_key_b64: &str,
    recovery_public_key_b64: &str,
    recovery_public_key_sig_b64: &str,
) -> Result<RecoveryOpenResult, RecoveryError> {
    let keys = derive_recovery_keys(entropy);
    let priv_keys = open_recovery_blob(&keys.enc, blob_b64, user_id)?;

    // Derive the Ed25519 public key from the seed and compare with identity_public_key.
    let signing_key = SigningKey::from_bytes(&priv_keys.ed25519_seed);
    let identity_pub: [u8; 32] = signing_key.verifying_key().to_bytes();
    let expected_identity = decode_b64(identity_public_key_b64)
        .map_err(|_| RecoveryError::BlobInvalid("identity_public_key is not valid base64"))?;
    if identity_pub != expected_identity.as_slice() {
        return Err(RecoveryError::KeysDiffer);
    }

    // Verify the account's public_key envelope: 0x01 || x25519_pub(32) || ed25519_sig(64)
    let envelope = decode_b64(public_key_b64)
        .map_err(|_| RecoveryError::BlobInvalid("public_key is not valid base64"))?;
    if envelope.len() != 97 || envelope[0] != 0x01 {
        return Err(RecoveryError::KeysDiffer);
    }
    let account_box_pub: [u8; 32] = envelope[1..33].try_into().unwrap();
    let env_sig_bytes: [u8; 64] = envelope[33..97].try_into().unwrap();
    let pubkey_msg = {
        let uid_bytes = user_id.as_bytes(); // NOT lowercased — matches keys.ts signPublicKey
        let mut m = Vec::with_capacity(CTX_PUBKEY.len() + uid_bytes.len() + 32);
        m.extend_from_slice(CTX_PUBKEY);
        m.extend_from_slice(uid_bytes);
        m.extend_from_slice(&account_box_pub);
        m
    };
    let vk = VerifyingKey::from_bytes(&identity_pub)
        .map_err(|_| RecoveryError::KeysDiffer)?;
    let env_sig = Signature::from_bytes(&env_sig_bytes);
    if vk.verify(&pubkey_msg, &env_sig).is_err() {
        return Err(RecoveryError::KeysDiffer);
    }

    // The blob's box_priv must correspond to the account's x25519 public key.
    let derived_box_pub: [u8; 32] = *X25519Sec::from(priv_keys.x25519_priv).public_key().as_bytes();
    if derived_box_pub != account_box_pub {
        return Err(RecoveryError::KeysDiffer);
    }

    // Check recovery_public_key (does not stop recovery, only determines trust).
    let recovery_key_trusted = check_recovery_public_key(
        recovery_public_key_b64,
        recovery_public_key_sig_b64,
        &keys.box_pub,
        &identity_pub,
        user_id,
    );

    Ok(RecoveryOpenResult {
        x25519_priv: priv_keys.x25519_priv,
        ed25519_seed: priv_keys.ed25519_seed,
        recovery_key_trusted,
    })
}

fn check_recovery_public_key(
    rk_b64: &str,
    rk_sig_b64: &str,
    expected_pub: &[u8; 32],
    identity_pub: &[u8; 32],
    user_id: &str,
) -> bool {
    let rk = match decode_b64(rk_b64) {
        Ok(b) if b.len() == 32 => b,
        _ => return false,
    };
    if rk.as_slice() != expected_pub.as_slice() {
        return false;
    }
    let sig_bytes = match decode_b64(rk_sig_b64) {
        Ok(b) if b.len() == 64 => b,
        _ => return false,
    };
    let sig = Signature::from_bytes(sig_bytes.as_slice().try_into().unwrap());
    let vk = match VerifyingKey::from_bytes(identity_pub) {
        Ok(v) => v,
        Err(_) => return false,
    };
    let msg = pub_message(user_id, expected_pub);
    vk.verify(&msg, &sig).is_ok()
}

fn decode_b64(s: &str) -> Result<Vec<u8>, ()> {
    BASE64.decode(s).map_err(|_| ())
}

// ── Finish (new password after recovery) ─────────────────────────────────────

/// Fields the caller provides for building the finish signature.
pub struct RecoveryFinishFields<'a> {
    /// Raw 32-byte new_auth_hash.
    pub auth_hash: &'a [u8; 32],
    /// base64 kdf_salt (the string as it goes on the wire).
    pub kdf_salt: &'a str,
    pub kdf_type: &'a str,
    pub kdf_memory: u32,
    pub kdf_iters: u32,
    pub kdf_parallel: u32,
    /// base64 protected_private_key (the string as it goes on the wire).
    pub protected_private_key: &'a str,
    pub device_id: &'a str,
}

/// Sign the finish message with the identity key from the blob.
/// `nonce` is the raw 32 bytes from the server's /recovery/open answer.
pub fn sign_recovery_finish(
    ed25519_seed: &[u8; 32],
    user_id: &str,
    nonce: &[u8],
    fields: &RecoveryFinishFields<'_>,
) -> String {
    let digest = recovery_finish_digest(fields);
    let lower = user_id.to_lowercase();
    let mut msg = Vec::with_capacity(CTX_FINISH.len() + lower.len() + nonce.len() + 32);
    msg.extend_from_slice(CTX_FINISH);
    msg.extend_from_slice(lower.as_bytes());
    msg.extend_from_slice(nonce);
    msg.extend_from_slice(&digest);
    let sk = SigningKey::from_bytes(ed25519_seed);
    BASE64.encode(sk.sign(&msg).to_bytes())
}

/// SHA-256 of the 8 length-prefixed fields (matches finish_fields_digest in the TS reference).
pub fn recovery_finish_digest(f: &RecoveryFinishFields<'_>) -> [u8; 32] {
    let u32be = |n: u32| n.to_be_bytes();
    let mut hasher = Sha256::new();
    // Helper: length-prefix a byte slice
    let mut update = |data: &[u8]| {
        hasher.update(u32be(data.len() as u32));
        hasher.update(data);
    };
    update(f.auth_hash);
    update(f.kdf_salt.as_bytes());
    update(f.kdf_type.as_bytes());
    update(&u32be(f.kdf_memory));
    update(&u32be(f.kdf_iters));
    update(&u32be(f.kdf_parallel));
    update(f.protected_private_key.as_bytes());
    update(f.device_id.as_bytes());
    hasher.finalize().into()
}

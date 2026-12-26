//! Tests for keyward_kw::recovery.
//! Vectors from tests/recovery.json (copied from keyward-server-2fa).

use base64::{engine::general_purpose::STANDARD as BASE64, Engine};
use keyward_kw::recovery::{
    build_recovery_material, derive_recovery_keys, generate_entropy, open_recovery,
    open_recovery_blob, parse_phrase, recovery_finish_digest, seal_recovery_blob,
    sign_recovery_finish, words_from_entropy, RecoveryError, RecoveryFinishFields,
};
use serde::Deserialize;

// ── Shared vectors ────────────────────────────────────────────────────────────

#[derive(Deserialize)]
struct PhraseVec {
    entropy_hex: String,
    phrase: String,
}

#[derive(Deserialize)]
struct FinishVec {
    nonce: String,
    auth_hash: String,
    kdf_salt: String,
    kdf_type: String,
    kdf_memory: u32,
    kdf_iters: u32,
    kdf_parallel: u32,
    protected_private_key: String,
    device_id: String,
    fields_sha256_hex: String,
    signature: String,
}

#[derive(Deserialize)]
struct AccountVec {
    entropy_hex: String,
    phrase: String,
    user_id: String,
    x25519_private: String,
    identity_seed: String,
    identity_public_key: String,
    recovery_enc: String,
    recovery_auth: String,
    auth_hash_hex: String,
    recovery_box_private: String,
    recovery_public_key: String,
    recovery_public_key_sig: String,
    blob: String,
    finish: FinishVec,
}

#[derive(Deserialize)]
struct Vectors {
    phrases: Vec<PhraseVec>,
    accounts: Vec<AccountVec>,
}

fn load_vectors() -> Vectors {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/recovery.json");
    let raw = std::fs::read_to_string(path).expect("recovery.json missing");
    serde_json::from_str(&raw).expect("recovery.json parse error")
}

fn from_hex(h: &str) -> Vec<u8> {
    (0..h.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&h[i..i + 2], 16).unwrap())
        .collect()
}

// ── Phrase round-trip vectors ─────────────────────────────────────────────────

#[test]
fn phrase_vectors_encode() {
    let vecs = load_vectors();
    for v in &vecs.phrases {
        let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
        let words = words_from_entropy(&entropy);
        assert_eq!(words.join(" "), v.phrase, "entropy {}", v.entropy_hex);
    }
}

#[test]
fn phrase_vectors_decode() {
    let vecs = load_vectors();
    for v in &vecs.phrases {
        let expected: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
        let got = parse_phrase(&v.phrase).unwrap_or_else(|e| panic!("parse {}: {e}", v.phrase));
        assert_eq!(got, expected);
    }
}

#[test]
fn phrase_vectors_account_encode() {
    let vecs = load_vectors();
    for v in &vecs.accounts {
        let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
        let words = words_from_entropy(&entropy);
        assert_eq!(words.join(" "), v.phrase, "account entropy {}", v.entropy_hex);
    }
}

// ── Key derivation vectors ────────────────────────────────────────────────────

#[test]
fn key_derivation_vectors() {
    let vecs = load_vectors();
    for v in &vecs.accounts {
        let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
        let keys = derive_recovery_keys(&entropy);
        assert_eq!(BASE64.encode(keys.enc), v.recovery_enc, "enc {}", v.entropy_hex);
        assert_eq!(BASE64.encode(keys.auth), v.recovery_auth, "auth {}", v.entropy_hex);
        assert_eq!(
            keys.auth_hash.iter().map(|b| format!("{b:02x}")).collect::<String>(),
            v.auth_hash_hex,
            "auth_hash {}",
            v.entropy_hex
        );
        assert_eq!(BASE64.encode(keys.box_priv), v.recovery_box_private, "box_priv {}", v.entropy_hex);
        assert_eq!(BASE64.encode(keys.box_pub), v.recovery_public_key, "box_pub {}", v.entropy_hex);
    }
}

// ── Blob seal / open vectors ──────────────────────────────────────────────────

#[test]
fn blob_open_vectors() {
    let vecs = load_vectors();
    for v in &vecs.accounts {
        let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
        let keys = derive_recovery_keys(&entropy);
        let x25519_private: [u8; 32] = BASE64.decode(&v.x25519_private).unwrap().try_into().unwrap();
        let identity_seed: [u8; 32] = BASE64.decode(&v.identity_seed).unwrap().try_into().unwrap();

        let priv_keys = open_recovery_blob(&keys.enc, &v.blob, &v.user_id).unwrap();
        assert_eq!(priv_keys.x25519_priv, x25519_private, "x25519_priv {}", v.entropy_hex);
        assert_eq!(priv_keys.ed25519_seed, identity_seed, "ed25519_seed {}", v.entropy_hex);
    }
}

#[test]
fn blob_seal_roundtrip() {
    let vecs = load_vectors();
    let v = &vecs.accounts[0];
    let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
    let keys = derive_recovery_keys(&entropy);
    let x25519_private: [u8; 32] = BASE64.decode(&v.x25519_private).unwrap().try_into().unwrap();
    let identity_seed: [u8; 32] = BASE64.decode(&v.identity_seed).unwrap().try_into().unwrap();

    let sealed = seal_recovery_blob(&keys.enc, &x25519_private, &identity_seed, &v.user_id).unwrap();
    let opened = open_recovery_blob(&keys.enc, &sealed, &v.user_id).unwrap();
    assert_eq!(opened.x25519_priv, x25519_private);
    assert_eq!(opened.ed25519_seed, identity_seed);
}

#[test]
fn blob_open_wrong_length_fails() {
    let vecs = load_vectors();
    let v = &vecs.accounts[0];
    let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
    let keys = derive_recovery_keys(&entropy);
    // Too short (92 bytes base64).
    let raw = BASE64.decode(&v.blob).unwrap();
    let short = BASE64.encode(&raw[..92]);
    let err = open_recovery_blob(&keys.enc, &short, &v.user_id).unwrap_err();
    assert!(matches!(err, keyward_kw::recovery::RecoveryError::BlobInvalid(_)), "short: {err}");
    // Too long (94 bytes base64).
    let mut long_raw = raw.clone();
    long_raw.push(0);
    let long = BASE64.encode(&long_raw);
    let err2 = open_recovery_blob(&keys.enc, &long, &v.user_id).unwrap_err();
    assert!(matches!(err2, keyward_kw::recovery::RecoveryError::BlobInvalid(_)), "long: {err2}");
}

#[test]
fn blob_open_wrong_user_id_fails() {
    let vecs = load_vectors();
    let v = &vecs.accounts[0];
    let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
    let keys = derive_recovery_keys(&entropy);
    let err = open_recovery_blob(&keys.enc, &v.blob, "wrong-user-id").unwrap_err();
    assert!(matches!(err, keyward_kw::recovery::RecoveryError::Crypto(_)), "got: {err}");
}

#[test]
fn blob_open_tampered_fails() {
    let vecs = load_vectors();
    let v = &vecs.accounts[0];
    let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
    let keys = derive_recovery_keys(&entropy);
    let mut raw = BASE64.decode(&v.blob).unwrap();
    raw[20] ^= 0xff; // flip a ciphertext byte
    let tampered = BASE64.encode(&raw);
    let err = open_recovery_blob(&keys.enc, &tampered, &v.user_id).unwrap_err();
    assert!(matches!(err, keyward_kw::recovery::RecoveryError::Crypto(_)), "got: {err}");
}

// ── open_recovery: key verification ──────────────────────────────────────────

#[test]
fn open_recovery_vectors() {
    let vecs = load_vectors();
    for v in &vecs.accounts {
        let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();

        // Build the public_key envelope: 0x01 || x25519_pub(32) || ed25519_sig(64)
        // For the vector we construct it from known values.
        use ed25519_dalek::{Signer, SigningKey};
        let identity_seed: [u8; 32] = BASE64.decode(&v.identity_seed).unwrap().try_into().unwrap();
        let x25519_public = BASE64.decode(
            // derive from x25519_private
            &{
                let priv_bytes: [u8; 32] = BASE64.decode(&v.x25519_private).unwrap().try_into().unwrap();
                let pub_bytes = *crypto_box::SecretKey::from(priv_bytes).public_key().as_bytes();
                BASE64.encode(pub_bytes)
            }
        ).unwrap();
        let ctx = b"keyward:pubkey:v1";
        let user_id_bytes = v.user_id.as_bytes();
        let mut msg = Vec::new();
        msg.extend_from_slice(ctx);
        msg.extend_from_slice(user_id_bytes);
        msg.extend_from_slice(&x25519_public);
        let sk = SigningKey::from_bytes(&identity_seed);
        let sig = sk.sign(&msg);
        let mut envelope = vec![0x01u8];
        envelope.extend_from_slice(&x25519_public);
        envelope.extend_from_slice(&sig.to_bytes());
        let public_key_b64 = BASE64.encode(&envelope);

        let result = open_recovery(
            &entropy,
            &v.user_id,
            &v.blob,
            &public_key_b64,
            &v.identity_public_key,
            &v.recovery_public_key,
            &v.recovery_public_key_sig,
        ).unwrap();
        assert!(result.recovery_key_trusted, "recovery_key_trusted false for {}", v.entropy_hex);

        let x25519_private: [u8; 32] = BASE64.decode(&v.x25519_private).unwrap().try_into().unwrap();
        assert_eq!(result.x25519_priv, x25519_private);
    }
}

#[test]
fn open_recovery_wrong_user_id_blocked() {
    let vecs = load_vectors();
    let v = &vecs.accounts[0];
    let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
    let err = open_recovery(&entropy, "wrong-id", &v.blob, "AAAA", "AAAA", "AAAA", "AAAA").unwrap_err();
    // Expects BlobInvalid or KeysDiffer (the blob AAD mismatch gives DecryptFail -> Crypto)
    assert!(matches!(err, RecoveryError::Crypto(_) | RecoveryError::BlobInvalid(_) | RecoveryError::KeysDiffer));
}

#[test]
fn open_recovery_bad_recovery_key_does_not_block_recovery() {
    // A bad recovery_public_key sets recovery_key_trusted=false but does NOT return an error.
    let vecs = load_vectors();
    let v = &vecs.accounts[0];
    let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();

    use ed25519_dalek::{Signer, SigningKey};
    let identity_seed: [u8; 32] = BASE64.decode(&v.identity_seed).unwrap().try_into().unwrap();
    let priv_bytes: [u8; 32] = BASE64.decode(&v.x25519_private).unwrap().try_into().unwrap();
    let x25519_public = BASE64.decode(&{
        let pub_bytes = *crypto_box::SecretKey::from(priv_bytes).public_key().as_bytes();
        BASE64.encode(pub_bytes)
    }).unwrap();
    let ctx = b"keyward:pubkey:v1";
    let mut msg = Vec::new();
    msg.extend_from_slice(ctx);
    msg.extend_from_slice(v.user_id.as_bytes());
    msg.extend_from_slice(&x25519_public);
    let sk = SigningKey::from_bytes(&identity_seed);
    let sig = sk.sign(&msg);
    let mut envelope = vec![0x01u8];
    envelope.extend_from_slice(&x25519_public);
    envelope.extend_from_slice(&sig.to_bytes());
    let public_key_b64 = BASE64.encode(&envelope);

    let result = open_recovery(
        &entropy, &v.user_id, &v.blob,
        &public_key_b64, &v.identity_public_key,
        "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=", // bad recovery_public_key
        &v.recovery_public_key_sig,
    ).unwrap(); // must succeed
    assert!(!result.recovery_key_trusted, "should be untrusted");
}

#[test]
fn open_recovery_tampered_envelope_blocked() {
    let vecs = load_vectors();
    let v = &vecs.accounts[0];
    let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
    // All-zeros envelope: wrong length triggers KeysDiffer
    let err = open_recovery(&entropy, &v.user_id, &v.blob, "AAAA", &v.identity_public_key, &v.recovery_public_key, &v.recovery_public_key_sig).unwrap_err();
    assert!(matches!(err, RecoveryError::KeysDiffer));
}

// ── Finish digest and signature vectors ──────────────────────────────────────

#[test]
fn finish_digest_vectors() {
    let vecs = load_vectors();
    for v in &vecs.accounts {
        let f = &v.finish;
        let auth_hash: [u8; 32] = BASE64.decode(&f.auth_hash).unwrap().try_into().unwrap();
        let fields = RecoveryFinishFields {
            auth_hash: &auth_hash,
            kdf_salt: &f.kdf_salt,
            kdf_type: &f.kdf_type,
            kdf_memory: f.kdf_memory,
            kdf_iters: f.kdf_iters,
            kdf_parallel: f.kdf_parallel,
            protected_private_key: &f.protected_private_key,
            device_id: &f.device_id,
        };
        let digest = recovery_finish_digest(&fields);
        let got = digest.iter().map(|b| format!("{b:02x}")).collect::<String>();
        assert_eq!(got, f.fields_sha256_hex, "fields_sha256 {}", v.entropy_hex);
    }
}

#[test]
fn finish_signature_uses_server_nonce() {
    // The finish must use the nonce from /recovery/open — not one it generates itself.
    // This is verified by using the pinned nonce from the vector and comparing with the pinned sig.
    let vecs = load_vectors();
    for v in &vecs.accounts {
        let identity_seed: [u8; 32] = BASE64.decode(&v.identity_seed).unwrap().try_into().unwrap();
        let f = &v.finish;
        let nonce = BASE64.decode(&f.nonce).unwrap();
        let auth_hash: [u8; 32] = BASE64.decode(&f.auth_hash).unwrap().try_into().unwrap();
        let fields = RecoveryFinishFields {
            auth_hash: &auth_hash,
            kdf_salt: &f.kdf_salt,
            kdf_type: &f.kdf_type,
            kdf_memory: f.kdf_memory,
            kdf_iters: f.kdf_iters,
            kdf_parallel: f.kdf_parallel,
            protected_private_key: &f.protected_private_key,
            device_id: &f.device_id,
        };
        let sig = sign_recovery_finish(&identity_seed, &v.user_id, &nonce, &fields);
        assert_eq!(sig, f.signature, "signature mismatch for {}", v.entropy_hex);

        // A different nonce must produce a different signature.
        let mut bad_nonce = nonce.clone();
        bad_nonce[0] ^= 0xff;
        let bad_sig = sign_recovery_finish(&identity_seed, &v.user_id, &bad_nonce, &fields);
        assert_ne!(bad_sig, f.signature, "different nonce must give different sig");
    }
}

// ── build_recovery_material ───────────────────────────────────────────────────

#[test]
fn build_recovery_material_produces_correct_auth_and_key() {
    let vecs = load_vectors();
    let v = &vecs.accounts[0];
    let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
    let x25519_private: [u8; 32] = BASE64.decode(&v.x25519_private).unwrap().try_into().unwrap();
    let identity_seed: [u8; 32] = BASE64.decode(&v.identity_seed).unwrap().try_into().unwrap();

    let mat = build_recovery_material(&entropy, &x25519_private, &identity_seed, &v.user_id).unwrap();
    assert_eq!(mat.recovery_auth, v.recovery_auth);
    assert_eq!(mat.recovery_public_key, v.recovery_public_key);
    // The sig is deterministic (Ed25519 is deterministic)
    assert_eq!(mat.recovery_public_key_sig, v.recovery_public_key_sig);
}

// ── Phrase input errors ───────────────────────────────────────────────────────

#[test]
fn parse_phrase_wrong_count() {
    let err = parse_phrase("abandon").unwrap_err();
    let RecoveryError::WrongWordCount(n) = err else { panic!("wrong variant: {err:?}") };
    assert_eq!(n, 1);
}

#[test]
fn parse_phrase_empty_is_wrong_count() {
    let err = parse_phrase("").unwrap_err();
    let RecoveryError::WrongWordCount(n) = err else { panic!("wrong variant: {err:?}") };
    assert_eq!(n, 0);
}

#[test]
fn parse_phrase_unknown_words() {
    // Replace one known word with something invalid
    let vecs = load_vectors();
    let valid = vecs.phrases[0].phrase.clone();
    let bad = valid.replacen("abandon", "xyzzy", 1);
    let err = parse_phrase(&bad).unwrap_err();
    let RecoveryError::UnknownWords(_, positions) = &err else { panic!("wrong variant: {err:?}") };
    assert_eq!(positions, &[1]);
}

#[test]
fn parse_phrase_bad_checksum() {
    // A phrase with all valid words but wrong checksum
    // "zoo" x23 + "abandon" — the checksum of this sequence is wrong
    let phrase = "zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo abandon";
    let err = parse_phrase(phrase).unwrap_err();
    assert!(matches!(err, RecoveryError::BadChecksum), "got: {err:?}");
}

#[test]
fn parse_phrase_case_insensitive() {
    let vecs = load_vectors();
    let v = &vecs.phrases[0];
    let upper = v.phrase.to_uppercase();
    let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
    assert_eq!(parse_phrase(&upper).unwrap(), entropy);
}

#[test]
fn parse_phrase_extra_whitespace() {
    let vecs = load_vectors();
    let v = &vecs.phrases[0];
    let spaced = v.phrase.split_whitespace().collect::<Vec<_>>().join("  ");
    let entropy: [u8; 32] = from_hex(&v.entropy_hex).try_into().unwrap();
    assert_eq!(parse_phrase(&spaced).unwrap(), entropy);
}

// ── generate_entropy ──────────────────────────────────────────────────────────

#[test]
fn generate_entropy_is_32_bytes_and_unique() {
    let a = generate_entropy();
    let b = generate_entropy();
    assert_eq!(a.len(), 32);
    assert_ne!(a, b);
}

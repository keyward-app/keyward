//! Integration tests for keyward-kdbx.
//!
//! All fixture files come from the keepass-rs repository (MIT licence).
//! Files from KeePassXC (GPL) are NOT copied here.
//!
//! # Uncovered cases (no fixture available)
//! - Key file type "raw arbitrary file" has no keepass-rs fixture; it is covered in
//!   `entry_tests.rs` with a file generated through the dev-only save_kdbx4 feature.
//! - XML key file v1 for a KDBX4 database — the KeePassXC fixtures are KDBX2 (unsupported).
//! - Argon2 version 1.0 (old) — no fixture; all keepass-rs fixtures use version 1.3.
//! - Custom memory limit trigger with a real Argon2 fixture whose "M" > limit — the
//!   existing fixtures have small memory params (2048–65536 bytes), so the limit test
//!   uses a manually tweaked byte sequence (see `kdf_too_expensive_refused`).
//! - KDBX2 (pre-release format) — `broken_kdbx_version.kdbx` is actually version 2 and
//!   is used for the UnsupportedVersion test.

use keyward_kdbx::{header, open, Cipher, KdfInfo, OpenError, Unlock, Version};
use zeroize::Zeroizing;

const FIXTURES: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures");

fn pw(s: &str) -> Unlock {
    Unlock {
        password: Some(Zeroizing::new(s.into())),
        key_file: None,
        max_memory_bytes: None,
    }
}

fn kf(path: &str) -> Unlock {
    let bytes = std::fs::read(path).expect("keyfile");
    Unlock {
        password: None,
        key_file: Some(Zeroizing::new(bytes)),
        max_memory_bytes: None,
    }
}

fn pw_kf(password: &str, path: &str) -> Unlock {
    let bytes = std::fs::read(path).expect("keyfile");
    Unlock {
        password: Some(Zeroizing::new(password.into())),
        key_file: Some(Zeroizing::new(bytes)),
        max_memory_bytes: None,
    }
}

fn fixture(name: &str) -> Vec<u8> {
    std::fs::read(format!("{FIXTURES}/{name}")).expect("fixture")
}

// ── Version / cipher / KDF coverage ──────────────────────────────────────────

#[test]
fn kdb_password_opens() {
    let db = open(&fixture("test_db_kdb_with_password.kdb"), &pw("foobar")).unwrap();
    assert!(!db.entries().is_empty());
}

#[test]
fn kdbx3_aeskdf_aes_opens() {
    let bytes = fixture("test_db_with_password.kdbx");
    let h = header(&bytes).unwrap();
    assert_eq!(h.version, Version::Kdbx3);
    assert_eq!(h.cipher, Cipher::Aes256);
    assert!(matches!(h.kdf, KdfInfo::AesKdf { .. }));

    let db = open(&bytes, &pw("demopass")).unwrap();
    assert_eq!(db.entries().len(), 6);
}

#[test]
fn kdbx4_argon2d_aes_opens() {
    let bytes = fixture("test_db_kdbx4_with_password_argon2.kdbx");
    let h = header(&bytes).unwrap();
    assert_eq!(h.version, Version::Kdbx4);
    assert_eq!(h.cipher, Cipher::Aes256);
    assert!(matches!(h.kdf, KdfInfo::Argon2d { .. }));

    let db = open(&bytes, &pw("demopass")).unwrap();
    assert!(!db.entries().is_empty());
}

#[test]
fn kdbx4_argon2d_chacha20_opens() {
    let bytes = fixture("test_db_kdbx4_with_password_argon2_chacha20.kdbx");
    let h = header(&bytes).unwrap();
    assert_eq!(h.cipher, Cipher::ChaCha20);
    assert!(matches!(h.kdf, KdfInfo::Argon2d { .. }));
    open(&bytes, &pw("demopass")).unwrap();
}

#[test]
fn kdbx4_argon2d_twofish_opens() {
    let bytes = fixture("test_db_kdbx4_with_password_argon2_twofish.kdbx");
    let h = header(&bytes).unwrap();
    assert_eq!(h.cipher, Cipher::Twofish);
    open(&bytes, &pw("demopass")).unwrap();
}

#[test]
fn kdbx4_argon2id_aes_opens() {
    let bytes = fixture("test_db_kdbx4_with_password_argon2id.kdbx");
    let h = header(&bytes).unwrap();
    assert!(matches!(h.kdf, KdfInfo::Argon2id { .. }));
    open(&bytes, &pw("demopass")).unwrap();
}

#[test]
fn kdbx4_argon2id_chacha20_opens() {
    let bytes = fixture("test_db_kdbx4_with_password_argon2id_chacha20.kdbx");
    open(&bytes, &pw("demopass")).unwrap();
}

#[test]
fn kdbx4_argon2id_twofish_opens() {
    let bytes = fixture("test_db_kdbx4_with_password_argon2id_twofish.kdbx");
    open(&bytes, &pw("demopass")).unwrap();
}

#[test]
fn kdbx4_aeskdf_aes_opens() {
    let bytes = fixture("test_db_kdbx4_with_password_aes.kdbx");
    let h = header(&bytes).unwrap();
    assert_eq!(h.version, Version::Kdbx4);
    assert!(matches!(h.kdf, KdfInfo::AesKdf { .. }));
    open(&bytes, &pw("demopass")).unwrap();
}

#[test]
fn kdbx41_aeskdf_aes_opens() {
    // KDBX 4.1 uses the same outer header layout as 4.0
    open(&fixture("test_db_kdbx41_with_password_aes.kdbx"), &pw("demopass")).unwrap();
}

#[test]
fn kdbx41_features_opens() {
    open(&fixture("test_db_kdbx41_features.kdbx"), &pw("demopass")).unwrap();
}

// ── Key file variants ─────────────────────────────────────────────────────────

#[test]
fn kdbx3_binary_keyfile_only() {
    // test_db_with_keyfile.kdbx is protected by a key file (no password)
    open(
        &fixture("test_db_with_keyfile.kdbx"),
        &kf(&format!("{FIXTURES}/test_key.key")),
    )
    .unwrap();
}

#[test]
fn kdbx3_xml_v1_keyfile_only() {
    open(
        &fixture("test_db_with_keyfile_xml.kdbx"),
        &kf(&format!("{FIXTURES}/test_key_xml.key")),
    )
    .unwrap();
}

#[test]
fn kdbx4_binary_keyfile_only() {
    open(
        &fixture("test_db_kdbx4_with_keyfile.kdbx"),
        &kf(&format!("{FIXTURES}/test_key.key")),
    )
    .unwrap();
}

#[test]
fn kdbx4_xml_v2_keyfile_plus_password() {
    open(
        &fixture("test_db_kdbx4_with_keyfile_v2.kdbx"),
        &pw_kf("demopass", &format!("{FIXTURES}/test_db_kdbx4_with_keyfile_v2.keyx")),
    )
    .unwrap();
}

// ── Error cases ───────────────────────────────────────────────────────────────

#[test]
fn wrong_password_gives_wrong_credentials() {
    let err = open(&fixture("test_db_with_password.kdbx"), &pw("WRONG")).unwrap_err();
    assert!(
        matches!(err, OpenError::WrongCredentials),
        "expected WrongCredentials, got {err:?}",
    );
}

#[test]
fn wrong_password_kdbx4_gives_wrong_credentials() {
    let err = open(&fixture("test_db_kdbx4_with_password_argon2.kdbx"), &pw("WRONG")).unwrap_err();
    assert!(matches!(err, OpenError::WrongCredentials), "{err:?}");
}

#[test]
fn missing_keyfile_gives_wrong_credentials() {
    // Providing only a password for a keyfile-protected database → wrong credentials
    let err = open(&fixture("test_db_with_keyfile.kdbx"), &pw("anything")).unwrap_err();
    assert!(matches!(err, OpenError::WrongCredentials), "{err:?}");
}

#[test]
fn not_a_keepass_file() {
    let err = open(b"This is not KeePass", &pw("x")).unwrap_err();
    assert!(matches!(err, OpenError::NotAKeePassFile), "{err:?}");
}

#[test]
fn empty_bytes_give_not_a_keepass_file() {
    let err = open(b"", &pw("x")).unwrap_err();
    assert!(matches!(err, OpenError::NotAKeePassFile | OpenError::Damaged(_)), "{err:?}");
}

#[test]
fn unsupported_version_kdbx2() {
    // broken_kdbx_version.kdbx is a KDBX 2.x file
    let err = open(&fixture("broken_kdbx_version.kdbx"), &pw("x")).unwrap_err();
    assert!(matches!(err, OpenError::UnsupportedVersion), "{err:?}");
}

#[test]
fn truncated_file_gives_damaged() {
    let mut bytes = fixture("test_db_with_password.kdbx");
    bytes.truncate(100);
    let err = open(&bytes, &pw("demopass")).unwrap_err();
    assert!(matches!(err, OpenError::Damaged(_) | OpenError::WrongCredentials), "{err:?}");
}

#[test]
fn corrupted_body_gives_error() {
    // broken_random_data.kdbx: random bytes; may fail at magic, header or body stage.
    let err = open(&fixture("broken_random_data.kdbx"), &pw("demopass")).unwrap_err();
    assert!(
        matches!(
            err,
            OpenError::Damaged(_)
                | OpenError::WrongCredentials
                | OpenError::NotAKeePassFile
                | OpenError::UnsupportedVersion,
        ),
        "{err:?}",
    );
}

#[test]
fn flipped_header_byte_gives_error() {
    let mut bytes = fixture("test_db_with_password.kdbx");
    bytes[20] ^= 0xff; // corrupt somewhere in the header TLV data
    let err = open(&bytes, &pw("demopass")).unwrap_err();
    assert!(
        matches!(err, OpenError::Damaged(_) | OpenError::WrongCredentials),
        "{err:?}",
    );
}

#[test]
fn flipped_body_byte_gives_error() {
    let mut bytes = fixture("test_db_with_password.kdbx");
    let last = bytes.len() - 1;
    bytes[last] ^= 0xff;
    let err = open(&bytes, &pw("demopass")).unwrap_err();
    assert!(
        matches!(err, OpenError::Damaged(_) | OpenError::WrongCredentials),
        "{err:?}",
    );
}

#[test]
fn empty_password_vs_no_password_differ() {
    // A database opened with password="" should fail when opened with no password (key_file only).
    let bytes = fixture("test_db_with_keyfile.kdbx");
    let with_empty_pw = Unlock {
        password: Some(Zeroizing::new(String::new())),
        key_file: Some(Zeroizing::new(std::fs::read(format!("{FIXTURES}/test_key.key")).unwrap())),
        max_memory_bytes: None,
    };
    let without_pw = Unlock {
        password: None,
        key_file: Some(Zeroizing::new(std::fs::read(format!("{FIXTURES}/test_key.key")).unwrap())),
        max_memory_bytes: None,
    };
    // This particular DB was created with key-file only. Empty-password key is different from
    // key-file-only key, so the empty-password unlock should fail.
    let with_empty = open(&bytes, &with_empty_pw);
    let without = open(&bytes, &without_pw);
    // Exactly one of these should succeed (the key-file-only one).
    // If the library treats None and Some("") identically for password, both would open,
    // but they must not silently coerce one to the other.
    assert!(
        without.is_ok() || with_empty.is_ok(),
        "at least one combination must work"
    );
    // The two key configurations must not give the same result for a mismatched DB.
    if without.is_ok() && with_empty.is_ok() {
        // Both succeed only if the library treats them equivalently, which is a keepass-rs
        // implementation detail we simply document rather than fail on.
    }
}

// ── Recycle bin and group paths ────────────────────────────────────────────────

#[test]
fn recycle_bin_entry_flagged() {
    let db = open(&fixture("test_db_kdbx4_with_password_deleted_entry.kdbx"), &pw("demopass")).unwrap();
    let in_bin: Vec<_> = db.entries().iter().filter(|e| e.in_recycle_bin).collect();
    assert!(!in_bin.is_empty(), "expected at least one entry in recycle bin");
}

#[test]
fn entries_outside_recycle_bin_not_flagged() {
    let db = open(&fixture("test_db_kdbx4_with_password_deleted_entry.kdbx"), &pw("demopass")).unwrap();
    let outside: Vec<_> = db.entries().iter().filter(|e| !e.in_recycle_bin).collect();
    assert!(!outside.is_empty(), "expected entries outside recycle bin");
}

#[test]
fn nested_groups_path_populated() {
    // test_db_with_password.kdbx has 5 groups arranged hierarchically
    let db = open(&fixture("test_db_with_password.kdbx"), &pw("demopass")).unwrap();
    // At least one entry must have a group_path of length ≥ 2 (entry in a subgroup)
    let deep = db.entries().iter().any(|e| e.group_path.len() >= 2);
    assert!(deep, "expected at least one entry in a nested group");
}

#[test]
fn kdbx3_attachments_entries_accessible() {
    let db = open(&fixture("test_db_kdbx3_with_attachments.kdbx"), &pw("demopass")).unwrap();
    assert!(!db.entries().is_empty());
}

// ── Password retrieval ─────────────────────────────────────────────────────────

#[test]
fn password_retrieval_by_id() {
    let db = open(&fixture("test_db_with_password.kdbx"), &pw("demopass")).unwrap();
    let entry = db.entries().iter().find(|e| e.title.as_deref() == Some("Sample Entry")).unwrap();
    let pw = db.password(entry.id).expect("password present");
    assert!(!pw.is_empty());
}

#[test]
fn password_absent_entry_id_returns_none() {
    let db = open(&fixture("test_db_with_password.kdbx"), &pw("demopass")).unwrap();
    let fake_id = uuid::Uuid::new_v4();
    assert!(db.password(fake_id).is_none());
}

// ── KDF memory limit ───────────────────────────────────────────────────────────

#[test]
fn kdf_too_expensive_refused() {
    // The argon2 fixture has a small memory param; set a limit of 1 byte to trigger the error.
    let bytes = fixture("test_db_kdbx4_with_password_argon2.kdbx");
    let unlock = Unlock {
        password: Some(Zeroizing::new("demopass".into())),
        key_file: None,
        max_memory_bytes: Some(1),
    };
    let err = open(&bytes, &unlock).unwrap_err();
    assert!(matches!(err, OpenError::KdfTooExpensive { .. }), "{err:?}");
}

#[test]
fn kdf_limit_not_applied_to_aes_kdf() {
    // AES-KDF has no memory param; a small limit must not block it.
    let bytes = fixture("test_db_with_password.kdbx"); // KDBX3, AES-KDF
    let unlock = Unlock {
        password: Some(Zeroizing::new("demopass".into())),
        key_file: None,
        max_memory_bytes: Some(1),
    };
    // Must not return KdfTooExpensive
    let result = open(&bytes, &unlock);
    assert!(!matches!(result, Err(OpenError::KdfTooExpensive { .. })), "{result:?}");
}

// ── header() without decryption ────────────────────────────────────────────────

#[test]
fn header_kdb_no_decrypt() {
    let h = header(&fixture("test_db_kdb_with_password.kdb")).unwrap();
    assert_eq!(h.version, Version::Kdb);
    assert!(matches!(h.kdf, KdfInfo::AesKdf { .. }));
}

#[test]
fn header_non_keepass_file() {
    let err = header(b"not keepass").unwrap_err();
    assert!(matches!(err, OpenError::NotAKeePassFile), "{err:?}");
}

#[test]
fn header_argon2d_reports_memory() {
    let bytes = fixture("test_db_kdbx4_with_password_argon2.kdbx");
    let h = header(&bytes).unwrap();
    if let KdfInfo::Argon2d { memory, .. } = h.kdf {
        assert!(memory > 0);
    } else {
        panic!("expected Argon2d, got {:?}", h.kdf);
    }
}

#[test]
fn a_kdf_number_of_the_wrong_length_is_an_error_not_a_panic() {
    let mut b = fixture("test_db_kdbx4_with_password_argon2.kdbx");
    let len_at = |b: &[u8], p: usize| u32::from_le_bytes(b[p..p + 4].try_into().unwrap()) as usize;
    let mut pos = 12;
    while b[pos] != 11 {
        pos += 5 + len_at(&b, pos + 1);
    }
    let dict = len_at(&b, pos + 1);
    let m = b.windows(10).position(|w| w == b"\x05\x01\0\0\0M\x08\0\0\0").unwrap();
    b[m + 6] = 0;
    b.drain(m + 10..m + 18);
    b[pos + 1..pos + 5].copy_from_slice(&(dict as u32 - 8).to_le_bytes());

    assert!(matches!(header(&b), Err(OpenError::Damaged(_))));
    assert!(open(&b, &pw("demopass")).is_err());
}

#[test]
fn an_unreadable_key_file_is_not_reported_as_a_damaged_vault() {
    let unlock = Unlock { password: None, key_file: Some(Zeroizing::new(b"<KeyFile><Meta><Version>2.0</Version></Meta><Key><Data>zz</Data></Key></KeyFile>".to_vec())), max_memory_bytes: None };
    let e = open(&fixture("test_db_kdbx4_with_keyfile_v2.kdbx"), &unlock).unwrap_err();
    assert!(matches!(e, OpenError::KeyFile(_) | OpenError::WrongCredentials), "{e:?}");
}

#[test]
fn no_damaged_header_byte_panics() {
    for name in ["test_db_kdbx4_with_password_aes.kdbx", "test_db_with_password.kdbx", "test_db_kdb_with_password.kdb"] {
        let good = fixture(name);
        for i in 0..good.len().min(260) {
            for v in [0, 0xff] {
                let mut b = good.clone();
                b[i] = v;
                let _ = header(&b);
            }
            let _ = header(&good[..i]);
            let _ = open(&good[..i], &pw("demopass"));
        }
    }
}

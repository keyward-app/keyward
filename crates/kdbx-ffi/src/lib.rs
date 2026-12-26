//! Thin UniFFI layer over `keyward-kdbx`. Every function that can reach parsing returns
//! `Result`: a panic in a function without `Result` aborts the Swift process, while in one
//! with `Result` UniFFI turns it into a catchable Swift error.

use std::sync::Arc;

use keyward_kdbx as kdbx;
use zeroize::Zeroizing;

uniffi::setup_scaffolding!();

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum KdbxError {
    #[error("wrong credentials (password or key file incorrect)")]
    WrongCredentials,
    #[error("key file cannot be read: {message}")]
    KeyFile { message: String },
    #[error("not a KeePass file")]
    NotAKeePassFile,
    #[error("unsupported KeePass version")]
    UnsupportedVersion,
    #[error("file is damaged or truncated: {message}")]
    Damaged { message: String },
    #[error("KDF requires {required} bytes but caller limit is {limit}")]
    KdfTooExpensive { required: u64, limit: u64 },
    #[error("attachment is {size} bytes, the limit is {limit}")]
    AttachmentTooLarge { size: u64, limit: u64 },
    #[error("TOTP cannot be read: {message}")]
    TotpUnreadable { message: String },
}

impl From<kdbx::ReadError> for KdbxError {
    fn from(e: kdbx::ReadError) -> Self {
        match e {
            kdbx::ReadError::TooLarge { size, limit } => Self::AttachmentTooLarge { size, limit },
            kdbx::ReadError::Totp(message) => Self::TotpUnreadable { message },
        }
    }
}

impl From<kdbx::OpenError> for KdbxError {
    fn from(e: kdbx::OpenError) -> Self {
        match e {
            kdbx::OpenError::WrongCredentials => Self::WrongCredentials,
            kdbx::OpenError::KeyFile(message) => Self::KeyFile { message },
            kdbx::OpenError::NotAKeePassFile => Self::NotAKeePassFile,
            kdbx::OpenError::UnsupportedVersion => Self::UnsupportedVersion,
            kdbx::OpenError::Damaged(message) => Self::Damaged { message },
            kdbx::OpenError::KdfTooExpensive { required, limit } => Self::KdfTooExpensive { required, limit },
        }
    }
}

#[derive(Debug, uniffi::Enum)]
pub enum Version {
    Kdb,
    Kdbx3,
    Kdbx4,
}

#[derive(Debug, uniffi::Enum)]
pub enum Cipher {
    Aes256,
    Twofish,
    ChaCha20,
}

#[derive(Debug, uniffi::Enum)]
pub enum KdfKind {
    AesKdf,
    Argon2d,
    Argon2id,
}

#[derive(Debug, uniffi::Record)]
pub struct Header {
    pub version: Version,
    pub cipher: Cipher,
    pub kdf_kind: KdfKind,
    /// AES-KDF rounds, or Argon2 iterations.
    pub kdf_cost: u64,
    /// `None` for AES-KDF.
    pub memory_bytes: Option<u64>,
}

#[derive(Debug, uniffi::Record)]
pub struct Entry {
    pub id: String,
    pub title: Option<String>,
    pub username: Option<String>,
    pub url: Option<String>,
    pub group_path: Vec<String>,
    pub in_recycle_bin: bool,
    pub has_password: bool,
    pub has_totp: bool,
    pub has_passkey: bool,
    pub tags: Vec<String>,
    /// Unix seconds (UTC); only when the file says the entry expires.
    pub expires: Option<i64>,
    /// Unix seconds (UTC).
    pub modified: Option<i64>,
    pub attachments: Vec<AttachmentInfo>,
}

#[derive(Debug, uniffi::Record)]
pub struct AttachmentInfo {
    pub name: String,
    pub size: u64,
}

/// A custom field without its value; the value comes from `field_value`.
#[derive(Debug, uniffi::Record)]
pub struct CustomField {
    pub name: String,
    pub protected: bool,
}

#[uniffi::export]
pub fn header(bytes: Vec<u8>) -> Result<Header, KdbxError> {
    let h = kdbx::header(&bytes)?;
    let (kdf_kind, kdf_cost) = match h.kdf {
        kdbx::KdfInfo::AesKdf { rounds } => (KdfKind::AesKdf, rounds),
        kdbx::KdfInfo::Argon2d { iterations, .. } => (KdfKind::Argon2d, iterations),
        kdbx::KdfInfo::Argon2id { iterations, .. } => (KdfKind::Argon2id, iterations),
    };
    Ok(Header {
        version: match h.version {
            kdbx::Version::Kdb => Version::Kdb,
            kdbx::Version::Kdbx3 => Version::Kdbx3,
            kdbx::Version::Kdbx4 => Version::Kdbx4,
        },
        cipher: match h.cipher {
            kdbx::Cipher::Aes256 => Cipher::Aes256,
            kdbx::Cipher::Twofish => Cipher::Twofish,
            kdbx::Cipher::ChaCha20 => Cipher::ChaCha20,
        },
        kdf_kind,
        kdf_cost,
        memory_bytes: h.kdf.memory_bytes(),
    })
}

#[derive(uniffi::Object)]
pub struct KdbxVault {
    db: kdbx::Database,
}

/// The password must be UTF-8 (KeePass passwords are text); anything else cannot match.
#[uniffi::export]
pub fn open(
    bytes: Vec<u8>,
    password: Option<Vec<u8>>,
    key_file: Option<Vec<u8>>,
    max_memory_bytes: Option<u64>,
) -> Result<Arc<KdbxVault>, KdbxError> {
    let password = password.map(Zeroizing::new);
    let password = match &password {
        None => None,
        Some(p) => Some(Zeroizing::new(
            std::str::from_utf8(p).map_err(|_| KdbxError::WrongCredentials)?.to_owned(),
        )),
    };
    let unlock = kdbx::Unlock { password, key_file: key_file.map(Zeroizing::new), max_memory_bytes };
    let db = kdbx::open(&bytes, &unlock)?;
    Ok(Arc::new(KdbxVault { db }))
}

#[uniffi::export]
impl KdbxVault {
    pub fn entries(&self) -> Vec<Entry> {
        self.db
            .entries()
            .iter()
            .map(|e| Entry {
                id: e.id.to_string(),
                title: e.title.clone(),
                username: e.username.clone(),
                url: e.url.clone(),
                group_path: e.group_path.clone(),
                in_recycle_bin: e.in_recycle_bin,
                has_password: e.has_password,
                has_totp: e.has_totp,
                has_passkey: e.has_passkey,
                tags: e.tags.clone(),
                expires: e.expires,
                modified: e.modified,
                attachments: e.attachments.iter().map(|a| AttachmentInfo { name: a.name.clone(), size: a.size }).collect(),
            })
            .collect()
    }

    /// Everything below answers `None` / empty for an unknown or malformed id.
    /// `{REF:..@I:<uuid>}` is expanded in the password and notes.
    pub fn password(&self, id: String) -> Result<Option<Vec<u8>>, KdbxError> {
        let Ok(id) = id.parse::<kdbx::Uuid>() else { return Ok(None) };
        Ok(self.db.password(id).map(|p| p.as_bytes().to_vec()))
    }

    pub fn notes(&self, id: String) -> Result<Option<Vec<u8>>, KdbxError> {
        let Ok(id) = id.parse::<kdbx::Uuid>() else { return Ok(None) };
        Ok(self.db.notes(id).map(|p| p.as_bytes().to_vec()))
    }

    /// Custom fields sorted by name (the library keeps fields in a hash map, so file order is lost).
    pub fn fields(&self, id: String) -> Result<Vec<CustomField>, KdbxError> {
        let Ok(id) = id.parse::<kdbx::Uuid>() else { return Ok(Vec::new()) };
        Ok(self.db.custom_fields(id).into_iter().map(|f| CustomField { name: f.name, protected: f.protected }).collect())
    }

    pub fn field_value(&self, id: String, name: String) -> Result<Option<Vec<u8>>, KdbxError> {
        let Ok(id) = id.parse::<kdbx::Uuid>() else { return Ok(None) };
        Ok(self.db.field_value(id, &name).map(|v| v.as_bytes().to_vec()))
    }

    /// Throws `AttachmentTooLarge` when the stored size is over `max_bytes`; nothing is copied then.
    pub fn attachment(&self, id: String, name: String, max_bytes: u64) -> Result<Option<Vec<u8>>, KdbxError> {
        let Ok(id) = id.parse::<kdbx::Uuid>() else { return Ok(None) };
        Ok(self.db.attachment(id, &name, max_bytes)?.map(|v| v.to_vec()))
    }

    /// `otpauth://` or `steam://` as UTF-8 bytes. Throws `TotpUnreadable` for an entry with a TOTP that cannot be read.
    pub fn totp_uri(&self, id: String) -> Result<Option<Vec<u8>>, KdbxError> {
        let Ok(id) = id.parse::<kdbx::Uuid>() else { return Ok(None) };
        Ok(self.db.totp_uri(id)?.map(|v| v.as_bytes().to_vec()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const FX: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../kdbx/tests/fixtures/");

    fn fx(name: &str) -> Vec<u8> {
        std::fs::read(format!("{FX}{name}")).unwrap()
    }

    fn pw(s: &str) -> Option<Vec<u8>> {
        Some(s.as_bytes().to_vec())
    }

    #[test]
    fn error_mapping_is_one_to_one() {
        use kdbx::OpenError as E;
        let cases = [
            (E::WrongCredentials, "WrongCredentials"),
            (E::KeyFile("x".into()), "KeyFile"),
            (E::NotAKeePassFile, "NotAKeePassFile"),
            (E::UnsupportedVersion, "UnsupportedVersion"),
            (E::Damaged("x".into()), "Damaged"),
            (E::KdfTooExpensive { required: 2, limit: 1 }, "KdfTooExpensive { required: 2, limit: 1 }"),
        ];
        for (src, want) in [
            (kdbx::ReadError::TooLarge { size: 2, limit: 1 }, "AttachmentTooLarge { size: 2, limit: 1 }"),
            (kdbx::ReadError::Totp("x".into()), "TotpUnreadable"),
        ] {
            let got = format!("{:?}", KdbxError::from(src));
            assert!(got.starts_with(want), "{got} vs {want}");
        }
        for (src, want) in cases {
            let got = format!("{:?}", KdbxError::from(src));
            assert!(got.starts_with(want), "{got} vs {want}");
        }
    }

    #[test]
    fn header_reports_version_cipher_and_kdf() {
        let h = header(fx("test_db_kdbx4_with_password_argon2id_chacha20.kdbx")).unwrap();
        assert!(matches!(h.version, Version::Kdbx4));
        assert!(matches!(h.cipher, Cipher::ChaCha20));
        assert!(matches!(h.kdf_kind, KdfKind::Argon2id));
        assert!(h.kdf_cost > 0 && h.memory_bytes.is_some());
        let h = header(fx("test_db_kdbx4_with_password_aes.kdbx")).unwrap();
        assert!(matches!(h.kdf_kind, KdfKind::AesKdf));
        assert_eq!(h.memory_bytes, None);
    }

    #[test]
    fn open_errors_are_typed() {
        let argon = fx("test_db_kdbx4_with_password_argon2.kdbx");
        let cases: Vec<(&str, Result<Arc<KdbxVault>, KdbxError>)> = vec![
            ("wrong password", open(argon.clone(), pw("nope"), None, None)),
            ("non-utf8 password", open(argon.clone(), Some(vec![0xff, 0xfe]), None, None)),
            ("garbage", open(vec![7; 100], pw("x"), None, None)),
            ("too expensive", open(argon, pw("demopass"), None, Some(1))),
        ];
        let want = ["WrongCredentials", "WrongCredentials", "NotAKeePassFile", "KdfTooExpensive"];
        for ((name, got), want) in cases.into_iter().zip(want) {
            let got = format!("{:?}", got.err().unwrap_or_else(|| panic!("{name}: opened")));
            assert!(got.starts_with(want), "{name}: {got}");
        }
    }

    #[test]
    fn open_lists_entries_and_returns_password_bytes() {
        let v = open(fx("test_db_kdbx4_with_password_argon2.kdbx"), pw("demopass"), None, None).unwrap();
        let entries = v.entries();
        assert!(!entries.is_empty());
        assert!(entries.iter().any(|e| v.password(e.id.clone()).unwrap().is_some_and(|p| !p.is_empty())));
        assert_eq!(v.password("not-a-uuid".into()).unwrap(), None);
    }

    #[test]
    fn whole_entry_crosses_the_bridge() {
        let v = open(fx("generated_full.kdbx"), pw("pw"), None, None).unwrap();
        let one = v.entries().into_iter().find(|e| e.id == uuid(1)).unwrap();
        assert!(one.has_password && one.has_totp && !one.has_passkey);
        assert_eq!((one.expires, one.tags.len(), one.attachments.len()), (Some(1893553445), 2, 6));
        let f: Vec<_> = v.fields(uuid(1)).unwrap().into_iter().map(|f| (f.name, f.protected)).collect();
        assert_eq!(f, [("Регион".to_string(), false), ("Токен".to_string(), true)]);
        assert_eq!(v.field_value(uuid(1), "Токен".into()).unwrap().unwrap(), "tok-secret".as_bytes());
        assert_eq!(v.notes(uuid(1)).unwrap().unwrap(), "заметка".as_bytes());
        assert_eq!(v.attachment(uuid(1), "a.txt".into(), 5).unwrap().unwrap(), b"hello");
        assert!(v.totp_uri(uuid(3)).unwrap().unwrap().starts_with(b"steam://"));
    }

    #[test]
    fn bridge_errors_are_typed_and_bad_ids_are_empty() {
        let v = open(fx("generated_full.kdbx"), pw("pw"), None, None).unwrap();
        assert!(matches!(v.attachment(uuid(1), "a.txt".into(), 4), Err(KdbxError::AttachmentTooLarge { size: 5, limit: 4 })));
        assert!(matches!(v.totp_uri(uuid(4)), Err(KdbxError::TotpUnreadable { .. })));
        assert_eq!(v.notes("zzz".into()).unwrap(), None);
        assert_eq!(v.totp_uri("zzz".into()).unwrap(), None);
        assert_eq!(v.attachment("zzz".into(), "a".into(), 1).unwrap(), None);
        assert_eq!(v.field_value("zzz".into(), "a".into()).unwrap(), None);
        assert!(v.fields("zzz".into()).unwrap().is_empty());
    }

    fn uuid(n: u128) -> String {
        kdbx::Uuid::from_u128(n).to_string()
    }
}

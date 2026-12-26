//! Read-only KeePass (.kdb / .kdbx) file support.
//!
//! # Quick start
//!
//! ```no_run
//! use keyward_kdbx::{open, Unlock};
//! use zeroize::Zeroizing;
//!
//! let bytes = std::fs::read("vault.kdbx").unwrap();
//! let db = open(&bytes, &Unlock {
//!     password: Some(Zeroizing::new("hunter2".into())),
//!     key_file: None,
//!     max_memory_bytes: Some(128 * 1024 * 1024),
//! }).unwrap();
//! for e in db.entries() {
//!     println!("{:?}", e.title);
//! }
//! ```

mod header;
mod refs;
mod totp;
mod traverse;

use std::io::Cursor;

use keepass::db::EntryId;
use keepass::DatabaseKey;
pub use uuid::Uuid;
pub use zeroize::Zeroizing;

// ── Public types ─────────────────────────────────────────────────────────────

/// Credentials required to open a KeePass database.
pub struct Unlock {
    pub password: Option<Zeroizing<String>>,
    pub key_file: Option<Zeroizing<Vec<u8>>>,
    /// Maximum Argon2 memory the caller is willing to allocate. `None` = no limit.
    pub max_memory_bytes: Option<u64>,
}

// Never print secrets.
impl std::fmt::Debug for Unlock {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Unlock")
            .field("password", &self.password.as_ref().map(|_| "<redacted>"))
            .field("key_file", &self.key_file.as_ref().map(|_| "<redacted>"))
            .field("max_memory_bytes", &self.max_memory_bytes)
            .finish()
    }
}

/// A single password entry.
#[derive(Clone)]
pub struct Entry {
    pub id: Uuid,
    pub title: Option<String>,
    pub username: Option<String>,
    pub url: Option<String>,
    /// Group path from root to the entry's containing group.
    pub group_path: Vec<String>,
    pub in_recycle_bin: bool,
    pub has_password: bool,
    /// An `otp` or `TOTP Seed` field exists; whether it is readable shows on `Database::totp_uri`.
    pub has_totp: bool,
    /// A KeePassXC passkey is stored; its private key is never exposed.
    pub has_passkey: bool,
    pub tags: Vec<String>,
    /// Unix seconds (UTC); only when the file says the entry expires.
    pub expires: Option<i64>,
    /// Unix seconds (UTC) of the last modification.
    pub modified: Option<i64>,
    /// Sorted by name.
    pub attachments: Vec<AttachmentInfo>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AttachmentInfo {
    pub name: String,
    pub size: u64,
}

/// A custom field's name and whether the file marks it protected; the value comes from `Database::field_value`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CustomField {
    pub name: String,
    pub protected: bool,
}

#[derive(Debug, thiserror::Error)]
pub enum ReadError {
    #[error("attachment is {size} bytes, the limit is {limit}")]
    TooLarge { size: u64, limit: u64 },
    #[error("TOTP cannot be read: {0}")]
    Totp(String),
}

// Never print passwords.
impl std::fmt::Debug for Entry {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Entry")
            .field("id", &self.id)
            .field("title", &self.title)
            .field("username", &self.username)
            .field("url", &self.url)
            .field("group_path", &self.group_path)
            .field("in_recycle_bin", &self.in_recycle_bin)
            .field("has_password", &self.has_password)
            .field("has_totp", &self.has_totp)
            .field("has_passkey", &self.has_passkey)
            .field("tags", &self.tags)
            .field("expires", &self.expires)
            .field("modified", &self.modified)
            .field("attachments", &self.attachments)
            .finish()
    }
}

/// An opened KeePass database (read-only).
pub struct Database {
    inner: keepass::db::Database,
    entries: Vec<Entry>,
}

impl Database {
    /// All non-history entries in the database.
    pub fn entries(&self) -> &[Entry] {
        &self.entries
    }

    /// Standard fields below are returned with `{REF:..@I:<uuid>}` references expanded.
    /// `None` for an unknown entry or one without the field.
    pub fn password(&self, id: Uuid) -> Option<Zeroizing<String>> {
        refs::resolve(&self.inner, id, "Password").map(Zeroizing::new)
    }

    pub fn notes(&self, id: Uuid) -> Option<Zeroizing<String>> {
        refs::resolve(&self.inner, id, "Notes").map(Zeroizing::new)
    }

    /// Custom fields sorted by name (keepass-rs keeps fields in a hash map, so file order is lost).
    /// Standard, TOTP and `KPEX_PASSKEY_*` fields are not included.
    pub fn custom_fields(&self, id: Uuid) -> Vec<CustomField> {
        let Some(entry) = self.inner.entry(EntryId::from_uuid(id)) else { return Vec::new() };
        let mut out: Vec<CustomField> = entry
            .fields
            .iter()
            .filter(|(name, _)| !is_reserved(name))
            .map(|(name, v)| CustomField { name: name.clone(), protected: v.is_protected() })
            .collect();
        out.sort_by(|a, b| a.name.cmp(&b.name));
        out
    }

    /// Value of a custom field as stored (references are not expanded); `None` for reserved names too.
    pub fn field_value(&self, id: Uuid, name: &str) -> Option<Zeroizing<String>> {
        if is_reserved(name) {
            return None;
        }
        let entry = self.inner.entry(EntryId::from_uuid(id))?;
        Some(Zeroizing::new(entry.fields.get(name)?.get().clone()))
    }

    /// `Err(TooLarge)` is decided on the stored size before any copy is made.
    pub fn attachment(&self, id: Uuid, name: &str, max_bytes: u64) -> Result<Option<Zeroizing<Vec<u8>>>, ReadError> {
        let Some(entry) = self.inner.entry(EntryId::from_uuid(id)) else { return Ok(None) };
        let Some(att) = entry.attachment_by_name(name) else { return Ok(None) };
        let data = att.data.get();
        let size = data.len() as u64;
        if size > max_bytes {
            return Err(ReadError::TooLarge { size, limit: max_bytes });
        }
        Ok(Some(Zeroizing::new(data.clone())))
    }

    /// An `otpauth://` or `steam://` URI built from `otp` or from `TOTP Seed` + `TOTP Settings`.
    /// `Ok(None)`: no TOTP. `Err(Totp)`: there is one and it is unreadable.
    pub fn totp_uri(&self, id: Uuid) -> Result<Option<Zeroizing<String>>, ReadError> {
        let Some(entry) = self.inner.entry(EntryId::from_uuid(id)) else { return Ok(None) };
        let uri = totp::uri(&entry.fields).map_err(ReadError::Totp)?;
        Ok(uri.map(Zeroizing::new))
    }
}

fn is_reserved(name: &str) -> bool {
    ["Title", "UserName", "Password", "URL", "Notes"].contains(&name)
        || totp::FIELDS.contains(&name)
        || name.starts_with("KPEX_PASSKEY_")
}

// No Debug for Database: it would print protected field values through keepass internals.
impl std::fmt::Debug for Database {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Database")
            .field("entries", &self.entries.len())
            .finish()
    }
}

/// KeePass file version.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Version {
    Kdb,
    Kdbx3,
    Kdbx4,
}

/// Outer encryption cipher.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Cipher {
    Aes256,
    Twofish,
    ChaCha20,
}

/// Key derivation function and its cost parameters.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KdfInfo {
    AesKdf { rounds: u64 },
    Argon2d { memory: u64, iterations: u64, parallelism: u32 },
    Argon2id { memory: u64, iterations: u64, parallelism: u32 },
}

impl KdfInfo {
    /// Memory in bytes required by this KDF. `None` for AES-KDF (CPU-bound only).
    pub fn memory_bytes(&self) -> Option<u64> {
        match self {
            KdfInfo::AesKdf { .. } => None,
            KdfInfo::Argon2d { memory, .. } | KdfInfo::Argon2id { memory, .. } => Some(*memory),
        }
    }
}

/// Information extracted from the file header without decryption.
#[derive(Debug, Clone)]
pub struct HeaderInfo {
    pub version: Version,
    pub cipher: Cipher,
    pub kdf: KdfInfo,
}

/// Errors that can occur when opening a KeePass database.
#[derive(Debug, thiserror::Error)]
pub enum OpenError {
    #[error("wrong credentials (password or key file incorrect)")]
    WrongCredentials,
    #[error("key file cannot be read: {0}")]
    KeyFile(String),
    #[error("not a KeePass file")]
    NotAKeePassFile,
    #[error("unsupported KeePass version (only KDB and KDBX 3.x/4.x are supported)")]
    UnsupportedVersion,
    #[error("file is damaged or truncated: {0}")]
    Damaged(String),
    #[error("KDF requires {required} bytes but caller limit is {limit}")]
    KdfTooExpensive { required: u64, limit: u64 },
}

// ── Public API ────────────────────────────────────────────────────────────────

/// Parse only the outer header to obtain version, cipher and KDF parameters.
/// Does not decrypt the database; never touches key material.
pub fn header(bytes: &[u8]) -> Result<HeaderInfo, OpenError> {
    let h = header::parse(bytes)?;
    Ok(HeaderInfo { version: h.version, cipher: h.cipher, kdf: h.kdf })
}

/// Open and decrypt a KeePass database from raw bytes.
pub fn open(bytes: &[u8], unlock: &Unlock) -> Result<Database, OpenError> {
    // Check KDF memory before we let the KDF allocate anything.
    if let Some(limit) = unlock.max_memory_bytes {
        let h = header::parse(bytes)?;
        if let Some(required) = h.kdf.memory_bytes() {
            if required > limit {
                return Err(OpenError::KdfTooExpensive { required, limit });
            }
        }
    }

    let key = build_key(unlock)?;
    // keepass indexes into fields without checking their length, so a damaged
    // file can panic inside it.
    let kp_db = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| keepass::db::Database::parse(bytes, key)))
        .map_err(|_| OpenError::Damaged("malformed field".into()))?
        .map_err(map_open_error)?;
    Ok(build_database(kp_db))
}

// ── Internal helpers ──────────────────────────────────────────────────────────

fn build_key(unlock: &Unlock) -> Result<DatabaseKey, OpenError> {
    let mut key = DatabaseKey::new();

    if let Some(pw) = &unlock.password {
        key = key.with_password(pw.as_str());
    }

    if let Some(kf) = &unlock.key_file {
        key = key.with_keyfile(&mut Cursor::new(kf.as_slice())).map_err(|e| OpenError::KeyFile(e.to_string()))?;
    }

    Ok(key)
}

fn build_database(kp_db: keepass::db::Database) -> Database {
    let recycle_bin = kp_db.meta.recyclebin_uuid;

    let entries: Vec<Entry> = traverse::all_entries(&kp_db, recycle_bin)
        .map(|(e, group_path, in_recycle_bin)| {
            let id = e.id().uuid();
            let mut attachments: Vec<AttachmentInfo> = e
                .attachments_named()
                .map(|(name, a)| AttachmentInfo { name: name.to_owned(), size: a.data.get().len() as u64 })
                .collect();
            attachments.sort_by(|a, b| a.name.cmp(&b.name));
            Entry {
                id,
                title: refs::resolve(&kp_db, id, "Title"),
                username: refs::resolve(&kp_db, id, "UserName"),
                url: refs::resolve(&kp_db, id, "URL"),
                group_path,
                in_recycle_bin,
                has_password: e.fields.get("Password").is_some_and(|v| !v.get().is_empty()),
                has_totp: totp::present(&e.fields),
                has_passkey: e.fields.contains_key("KPEX_PASSKEY_PRIVATE_KEY_PEM"),
                tags: e.tags.clone(),
                expires: (e.times.expires == Some(true)).then(|| e.times.expiry.and_utc().timestamp()),
                modified: e.times.last_modification.map(|t| t.and_utc().timestamp()),
                attachments,
            }
        })
        .collect();

    Database { inner: kp_db, entries }
}

fn map_open_error(e: keepass::db::DatabaseOpenError) -> OpenError {
    use keepass::db::DatabaseOpenError as E;
    match e {
        E::Key(_) => OpenError::WrongCredentials,
        E::VersionParse(_) => {
            let msg = e.to_string().to_lowercase();
            if msg.contains("identifier") {
                OpenError::NotAKeePassFile
            } else if msg.contains("eof") || msg.contains("unexpected") {
                OpenError::Damaged(e.to_string())
            } else {
                OpenError::UnsupportedVersion
            }
        }
        E::UnsupportedVersion => OpenError::UnsupportedVersion,
        E::UnexpectedEof => OpenError::Damaged("unexpected end of file".into()),
        E::Io(io) => OpenError::Damaged(io.to_string()),
        E::Cryptography(_) => OpenError::WrongCredentials,
        E::Format(fe) => OpenError::Damaged(fe.to_string()),
        _ => OpenError::Damaged(e.to_string()),
    }
}

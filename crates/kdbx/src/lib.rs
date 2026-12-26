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
mod traverse;

use std::io::Cursor;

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

    /// Look up the plaintext password for the entry with the given id.
    pub fn password(&self, id: Uuid) -> Option<Zeroizing<String>> {
        let entry_id = keepass::db::EntryId::from_uuid(id);
        self.inner.entry(entry_id)?.get_password().map(|p| Zeroizing::new(p.to_owned()))
    }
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
        .map(|(e, group_path, in_recycle_bin)| Entry {
            id: e.id().uuid(),
            title: e.get_title().map(str::to_owned),
            username: e.get_username().map(str::to_owned),
            url: e.get_url().map(str::to_owned),
            group_path,
            in_recycle_bin,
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

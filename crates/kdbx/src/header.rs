//! Parse the outer KDBX/KDB header without decrypting the database.
//!
//! Enough to identify version, cipher and KDF parameters so a caller
//! with limited memory can decide whether to proceed before the KDF runs.

use crate::{Cipher, KdfInfo, OpenError, Version};

fn le16(b: &[u8]) -> u16 {
    u16::from(b[0]) | u16::from(b[1]) << 8
}
fn le32(b: &[u8]) -> u32 {
    u32::from(b[0]) | u32::from(b[1]) << 8 | u32::from(b[2]) << 16 | u32::from(b[3]) << 24
}
fn le64(b: &[u8]) -> u64 {
    u64::from(le32(b)) | u64::from(le32(&b[4..])) << 32
}

// KDBX identifier bytes 0-3.
const KDBX_MAGIC: [u8; 4] = [0x03, 0xd9, 0xa2, 0x9a];

// Second 4-byte word identifies the format generation.
const ID_KDB: u32 = 0xb54bfb65;
const ID_KDB2: u32 = 0xb54bfb66;
const ID_KDBX: u32 = 0xb54bfb67;

// Outer cipher suite UUIDs (16 bytes each, little-endian in file).
const CIPHER_AES256: [u8; 16] =
    hex16("31c1f2e6bf714350be5805216afc5aff");
const CIPHER_TWOFISH: [u8; 16] =
    hex16("ad68f29f576f4bb9a36ad47af965346c");
const CIPHER_CHACHA20: [u8; 16] =
    hex16("d6038a2b8b6f4cb5a524339a31dbb59a");

// KDF UUIDs used as the "$UUID" key in the variant dictionary.
const KDF_AES_KDBX3: [u8; 16] = hex16("c9d9f39a628a4460bf740d08c18a4fea");
const KDF_AES_KDBX4: [u8; 16] = hex16("7c02bb8279a74ac0927d114a00648238");
const KDF_ARGON2D: [u8; 16] = hex16("ef636ddf8c29444b91f7a9a403e30a0c");
const KDF_ARGON2ID: [u8; 16] = hex16("9e298b1956db4773b23dfc3ec6f0a1e6");

const fn hex16(s: &str) -> [u8; 16] {
    let b = s.as_bytes();
    let mut out = [0u8; 16];
    let mut i = 0;
    while i < 16 {
        out[i] = nibble(b[i * 2]) << 4 | nibble(b[i * 2 + 1]);
        i += 1;
    }
    out
}

const fn nibble(b: u8) -> u8 {
    match b {
        b'0'..=b'9' => b - b'0',
        b'a'..=b'f' => b - b'a' + 10,
        b'A'..=b'F' => b - b'A' + 10,
        _ => 0,
    }
}

pub struct HeaderInfo {
    pub version: Version,
    pub cipher: Cipher,
    pub kdf: KdfInfo,
}

pub fn parse(data: &[u8]) -> Result<HeaderInfo, OpenError> {
    if data.len() < 4 {
        return Err(OpenError::NotAKeePassFile);
    }
    if data[0..4] != KDBX_MAGIC {
        return Err(OpenError::NotAKeePassFile);
    }
    if data.len() < 12 {
        return Err(OpenError::Damaged("file too short".into()));
    }

    let format_id = le32(&data[4..8]);
    let minor = le16(&data[8..10]);
    let major = le16(&data[10..12]);

    match format_id {
        ID_KDB => parse_kdb(data),
        ID_KDB2 => Err(OpenError::UnsupportedVersion),
        ID_KDBX if major == 3 => parse_kdbx3(data, minor),
        ID_KDBX if major == 4 => parse_kdbx4(data, minor),
        _ => Err(OpenError::NotAKeePassFile),
    }
}

// KDB (KeePass 1.x) has a fixed-size header.
// flags @ offset 8: bit 2 = AES, bit 8 = Twofish
// transform_rounds @ offset 120 (u32)
fn parse_kdb(data: &[u8]) -> Result<HeaderInfo, OpenError> {
    if data.len() < 124 {
        return Err(OpenError::Damaged("KDB header truncated".into()));
    }
    let flags = le32(&data[8..12]);
    let cipher = if flags & 2 != 0 {
        Cipher::Aes256
    } else if flags & 8 != 0 {
        Cipher::Twofish
    } else {
        return Err(OpenError::Damaged("KDB: unknown cipher flags".into()));
    };
    let rounds = u64::from(le32(&data[120..124]));
    Ok(HeaderInfo {
        version: Version::Kdb,
        cipher,
        kdf: KdfInfo::AesKdf { rounds },
    })
}

// KDBX3: TLV stream with u16 lengths.
// Entry IDs we care about: 2 = outer cipher UUID, 6 = transform rounds
fn parse_kdbx3(data: &[u8], _minor: u16) -> Result<HeaderInfo, OpenError> {
    let mut pos = 12usize;
    let mut cipher_bytes: Option<[u8; 16]> = None;
    let mut rounds: Option<u64> = None;

    loop {
        let etype = *data.get(pos).ok_or_else(|| OpenError::Damaged("KDBX3 header truncated".into()))?;
        let elen = data
            .get(pos + 1..pos + 3)
            .ok_or_else(|| OpenError::Damaged("KDBX3 header truncated".into()))?;
        let elen = usize::from(le16(elen));
        let buf = data
            .get(pos + 3..pos + 3 + elen)
            .ok_or_else(|| OpenError::Damaged("KDBX3 header truncated".into()))?;
        pos += 3 + elen;

        match etype {
            0 => break,
            2 => {
                if buf.len() == 16 {
                    let mut arr = [0u8; 16];
                    arr.copy_from_slice(buf);
                    cipher_bytes = Some(arr);
                }
            }
            6 if buf.len() == 8 => rounds = Some(le64(buf)),
            _ => {}
        }
    }

    let cipher = map_cipher(cipher_bytes.ok_or_else(|| OpenError::Damaged("KDBX3: missing cipher".into()))?)?;
    let r = rounds.ok_or_else(|| OpenError::Damaged("KDBX3: missing transform rounds".into()))?;
    Ok(HeaderInfo {
        version: Version::Kdbx3,
        cipher,
        kdf: KdfInfo::AesKdf { rounds: r },
    })
}

// KDBX4: TLV stream with u32 lengths.
// Entry IDs: 2 = outer cipher UUID, 11 = KDF params (variant dictionary)
fn parse_kdbx4(data: &[u8], minor: u16) -> Result<HeaderInfo, OpenError> {
    let mut pos = 12usize;
    let mut cipher_bytes: Option<[u8; 16]> = None;
    let mut kdf: Option<KdfInfo> = None;

    loop {
        let etype = *data.get(pos).ok_or_else(|| OpenError::Damaged("KDBX4 header truncated".into()))?;
        let elen = data
            .get(pos + 1..pos + 5)
            .ok_or_else(|| OpenError::Damaged("KDBX4 header truncated".into()))?;
        let elen = le32(elen) as usize;
        let buf = data
            .get(pos + 5..pos + 5 + elen)
            .ok_or_else(|| OpenError::Damaged("KDBX4 header truncated".into()))?;
        pos += 5 + elen;

        match etype {
            0 => break,
            2 => {
                if buf.len() == 16 {
                    let mut arr = [0u8; 16];
                    arr.copy_from_slice(buf);
                    cipher_bytes = Some(arr);
                }
            }
            11 => {
                kdf = Some(parse_kdf_variant_dict(buf)?);
            }
            _ => {}
        }
    }

    let _ = minor; // 4.0 and 4.1 share the same header layout
    let cipher = map_cipher(cipher_bytes.ok_or_else(|| OpenError::Damaged("KDBX4: missing cipher".into()))?)?;
    let kdf = kdf.ok_or_else(|| OpenError::Damaged("KDBX4: missing KDF params".into()))?;
    Ok(HeaderInfo { version: Version::Kdbx4, cipher, kdf })
}

fn map_cipher(uuid: [u8; 16]) -> Result<Cipher, OpenError> {
    if uuid == CIPHER_AES256 {
        Ok(Cipher::Aes256)
    } else if uuid == CIPHER_TWOFISH {
        Ok(Cipher::Twofish)
    } else if uuid == CIPHER_CHACHA20 {
        Ok(Cipher::ChaCha20)
    } else {
        Err(OpenError::Damaged(format!("unknown cipher UUID: {:?}", uuid)))
    }
}

// Minimal variant dictionary parser: version(u16) then entries of
// (type:u8, key_len:u32, key:utf8, val_len:u32, val:bytes) until type==0.
fn parse_kdf_variant_dict(buf: &[u8]) -> Result<KdfInfo, OpenError> {
    if buf.len() < 2 {
        return Err(OpenError::Damaged("KDF variant dict too short".into()));
    }
    // version major byte must be 1; minor byte is ignored.
    let ver = le16(&buf[0..2]);
    if ver >> 8 != 1 {
        return Err(OpenError::Damaged(format!("KDF variant dict version {:#x}", ver)));
    }

    let mut pos = 2usize;
    let mut uuid_val: Option<Vec<u8>> = None;
    let mut memory: Option<u64> = None;
    let mut iterations: Option<u64> = None;
    let mut parallelism: Option<u32> = None;
    let mut rounds: Option<u64> = None;

    while pos < buf.len() {
        let vtype = buf[pos];
        if vtype == 0 {
            break;
        }
        pos += 1;
        let klen = le32(buf.get(pos..pos + 4).ok_or_else(|| OpenError::Damaged("KDF dict truncated".into()))?) as usize;
        pos += 4;
        let key = std::str::from_utf8(buf.get(pos..pos + klen).ok_or_else(|| OpenError::Damaged("KDF dict truncated".into()))?)
            .unwrap_or("");
        pos += klen;
        let vlen = le32(buf.get(pos..pos + 4).ok_or_else(|| OpenError::Damaged("KDF dict truncated".into()))?) as usize;
        pos += 4;
        let val = buf.get(pos..pos + vlen).ok_or_else(|| OpenError::Damaged("KDF dict truncated".into()))?;
        pos += vlen;

        match (vtype, key) {
            (0x42, "$UUID") => uuid_val = Some(val.to_vec()),
            (0x05, "M") if val.len() == 8 => memory = Some(le64(val)),
            (0x05, "I") if val.len() == 8 => iterations = Some(le64(val)),
            (0x04, "P") if val.len() == 4 => parallelism = Some(le32(val)),
            (0x05, "R") if val.len() == 8 => rounds = Some(le64(val)),
            _ => {}
        }
    }

    let uuid = uuid_val.ok_or_else(|| OpenError::Damaged("KDF dict: missing $UUID".into()))?;

    if uuid == KDF_ARGON2D || uuid == KDF_ARGON2ID {
        let memory = memory.ok_or_else(|| OpenError::Damaged("KDF dict: missing M".into()))?;
        let iterations = iterations.ok_or_else(|| OpenError::Damaged("KDF dict: missing I".into()))?;
        let parallelism = parallelism.ok_or_else(|| OpenError::Damaged("KDF dict: missing P".into()))?;
        let kdf = if uuid == KDF_ARGON2ID {
            KdfInfo::Argon2id { memory, iterations, parallelism }
        } else {
            KdfInfo::Argon2d { memory, iterations, parallelism }
        };
        return Ok(kdf);
    }

    if uuid == KDF_AES_KDBX3 || uuid == KDF_AES_KDBX4 {
        let r = rounds.ok_or_else(|| OpenError::Damaged("KDF dict: missing R".into()))?;
        return Ok(KdfInfo::AesKdf { rounds: r });
    }

    Err(OpenError::Damaged(format!("unknown KDF UUID: {:?}", uuid)))
}

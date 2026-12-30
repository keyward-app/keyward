//! A package held in memory: the bytes that were checked are the bytes that
//! are shown, and the bytes that are written.
//!
//! A package is somebody else's archive or folder, and both lie where another
//! program can change them between two looks. So everything is read once, and
//! nothing the daemon decides on is read a second time from the disk.
//!
//! What may be in it: ordinary files under one directory. An archive with a
//! link, a device, an absolute path or a `..` is refused whole: a package that
//! reaches outside its own directory has nothing worth mending. The sizes are
//! counted while reading: a zip bomb has to run into a limit before it runs
//! into free memory.

use std::collections::{BTreeMap, BTreeSet};
use std::io::Read;
use std::path::{Component, Path};

use anyhow::{bail, Context as _};

use super::package::MANIFEST;

/// The ceiling on a compressed file.
pub const PACKED_MAX: u64 = 64 * 1024 * 1024;

/// The ceiling on what is unpacked.
pub const UNPACKED_MAX: u64 = 256 * 1024 * 1024;

/// The ceiling on the number of entries.
pub const ENTRIES_MAX: usize = 10_000;

/// The format, from the file name.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    TarGz,
    Zip,
}

pub fn kind_of(name: &str) -> anyhow::Result<Kind> {
    let lower = name.to_lowercase();
    if lower.ends_with(".tar.gz") || lower.ends_with(".tgz") {
        Ok(Kind::TarGz)
    } else if lower.ends_with(".zip") {
        Ok(Kind::Zip)
    } else {
        bail!("{name} is neither a directory nor a .zip or .tar.gz archive")
    }
}

/// How much more may be read.
struct Room {
    bytes: u64,
    entries: usize,
}

impl Room {
    fn new() -> Self {
        Self { bytes: UNPACKED_MAX, entries: ENTRIES_MAX }
    }

    fn entry(&mut self) -> anyhow::Result<()> {
        self.entries = self.entries.checked_sub(1).with_context(|| format!("the package has more than {ENTRIES_MAX} entries"))?;
        Ok(())
    }

    /// Reads to the end or to the limit, whatever the size was said to be.
    fn read(&mut self, from: impl Read) -> anyhow::Result<Vec<u8>> {
        let mut out = Vec::new();
        from.take(self.bytes + 1).read_to_end(&mut out)?;
        self.bytes = self
            .bytes
            .checked_sub(out.len() as u64)
            .with_context(|| format!("unpacked it would be over {UNPACKED_MAX} bytes; a package like that is not installed"))?;
        Ok(out)
    }
}

/// A package: what every file in it is, by its path inside.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Parcel(BTreeMap<String, Vec<u8>>);

impl Parcel {
    /// What lies at a path a person chose: a folder or an archive.
    pub fn read(path: &Path) -> anyhow::Result<Self> {
        let missing = || keyward_core::fault!("err.pathMissing", "path" => path.display());
        if std::fs::metadata(path).map_err(|_| missing())?.is_dir() {
            return Self::folder(path);
        }
        let kind = kind_of(&path.file_name().unwrap_or_default().to_string_lossy())?;
        Self::open(kind, &read_file(path, PACKED_MAX, true)?)
    }

    /// An archive that is in memory already.
    pub fn open(kind: Kind, bytes: &[u8]) -> anyhow::Result<Self> {
        if bytes.len() as u64 > PACKED_MAX {
            bail!("the package is {} bytes, over the limit of {PACKED_MAX}", bytes.len());
        }
        let mut files = BTreeMap::new();
        let mut put = |name: String, body: Vec<u8>| -> anyhow::Result<()> {
            if files.insert(name.clone(), body).is_some() {
                bail!("the archive has \"{name}\" twice");
            }
            Ok(())
        };
        match kind {
            Kind::TarGz => untar(bytes, &mut put)?,
            Kind::Zip => unzip(bytes, &mut put)?,
        }
        Self(files).rooted()
    }

    /// A folder. A link in it is left behind: it leads anywhere at all.
    fn folder(root: &Path) -> anyhow::Result<Self> {
        // A folder that is no package is not read to its end.
        if !std::fs::symlink_metadata(root.join(MANIFEST)).is_ok_and(|m| m.is_file()) {
            bail!("cannot read {}", root.join(MANIFEST).display());
        }
        let mut room = Room::new();
        let mut files = BTreeMap::new();
        let mut stack = vec![(root.to_path_buf(), String::new())];
        while let Some((dir, at)) = stack.pop() {
            for entry in std::fs::read_dir(&dir).with_context(|| format!("cannot read {}", dir.display()))? {
                let entry = entry?;
                room.entry()?;
                let name = entry.file_name();
                let name = format!("{at}{}", name.to_str().with_context(|| format!("a name in {} is not text", dir.display()))?);
                let kind = entry.file_type()?;
                if kind.is_symlink() {
                    tracing::warn!(path = %entry.path().display(), "a link in a plugin package was skipped");
                } else if kind.is_dir() {
                    stack.push((entry.path(), format!("{name}/")));
                } else {
                    let body = read_file(&entry.path(), room.bytes, false)?;
                    room.bytes -= body.len() as u64;
                    files.insert(name, body);
                }
            }
        }
        Ok(Self(files))
    }

    /// The package itself, whether it lies in the archive openly or in a single
    /// directory: archives are built both ways, and the difference is of no
    /// interest to a person.
    fn rooted(self) -> anyhow::Result<Self> {
        if self.0.is_empty() {
            bail!("the archive has nothing to install");
        }
        if self.0.contains_key(MANIFEST) {
            return Ok(self);
        }
        let tops: BTreeSet<&str> = self.0.keys().map(|name| name.split('/').next().unwrap_or_default()).collect();
        let with: Vec<&str> = tops.iter().copied().filter(|t| self.0.contains_key(&format!("{t}/{MANIFEST}"))).collect();
        match with.as_slice() {
            [] => Err(keyward_core::fault!("err.archiveNoManifest", "manifest" => MANIFEST)),
            [_] if tops.len() > 1 => bail!("the archive has {} top directories at once; a package has to be one", tops.len()),
            [top] => {
                let top = (*top).to_string();
                let mut files = BTreeMap::new();
                for (name, body) in self.0 {
                    // The directory's own name can be a file in an archive.
                    let Some(inside) = name.strip_prefix(&top).and_then(|rest| rest.strip_prefix('/')) else {
                        return Err(keyward_core::fault!("err.archiveFileAndFolder", "name" => top));
                    };
                    files.insert(inside.to_string(), body);
                }
                Ok(Self(files))
            }
            many => Err(keyward_core::fault!("err.archiveManyPackages", "count" => many.len())),
        }
    }

    pub fn file(&self, name: &str) -> Option<&[u8]> {
        self.0.get(&plain(name)?).map(Vec::as_slice)
    }

    /// The fingerprint of one file, as the register remembers it.
    pub fn sha(&self, name: &str) -> anyhow::Result<String> {
        Ok(super::remote::digest(self.file(name).with_context(|| format!("the package has no file {name}"))?))
    }

    /// One fingerprint of every file, by its name and contents.
    pub fn tree(&self) -> String {
        use sha2::{Digest as _, Sha256};
        let mut h = Sha256::new();
        for (name, body) in &self.0 {
            h.update((name.len() as u64).to_be_bytes());
            h.update(name.as_bytes());
            h.update(Sha256::digest(body));
        }
        format!("{:x}", h.finalize())
    }

    /// Writes it into a directory that is not there yet, and looks at what came
    /// of it: two names that one disk takes for one, a full disk, a program
    /// that got in between — all of them are "not this package".
    ///
    /// The modes are set by us rather than taken from the archive: a package's
    /// author does not decide what will be executable on somebody's disk.
    pub fn write(&self, dest: &Path, exec: &str) -> anyhow::Result<()> {
        use std::io::Write as _;
        use std::os::unix::fs::{DirBuilderExt as _, OpenOptionsExt as _, PermissionsExt as _};
        let exec = plain(exec);
        std::fs::DirBuilder::new().mode(0o700).create(dest).with_context(|| format!("cannot create {}", dest.display()))?;
        for (name, body) in &self.0 {
            let path = dest.join(name);
            if let Some(dir) = path.parent() {
                std::fs::DirBuilder::new().mode(0o700).recursive(true).create(dir)?;
            }
            let mode = if exec.as_ref() == Some(name) { 0o755 } else { 0o644 };
            let mut file = std::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(mode)
                .open(&path)
                .with_context(|| format!("cannot write {}", path.display()))?;
            file.write_all(body)?;
            // Whatever the umask says.
            file.set_permissions(std::fs::Permissions::from_mode(mode))?;
        }
        self.check_at(dest)
    }

    /// Whether what lies there is this package and nothing more. We wrote no
    /// links, so one is somebody else's. A file at a time: a second copy of the
    /// whole is not needed to compare.
    fn check_at(&self, dest: &Path) -> anyhow::Result<()> {
        let other = || keyward_core::fault!("err.packageNotAsShown");
        if !std::fs::symlink_metadata(dest)?.is_dir() {
            return Err(other());
        }
        let mut same = 0;
        let mut stack = vec![(dest.to_path_buf(), String::new())];
        while let Some((dir, at)) = stack.pop() {
            for entry in std::fs::read_dir(&dir).with_context(|| format!("cannot read {}", dir.display()))? {
                let entry = entry?;
                let name = format!("{at}{}", entry.file_name().to_str().ok_or_else(other)?);
                let kind = entry.file_type()?;
                if kind.is_dir() {
                    stack.push((entry.path(), format!("{name}/")));
                    continue;
                }
                let body = self.0.get(&name).filter(|_| kind.is_file()).ok_or_else(other)?;
                if read_file(&entry.path(), body.len() as u64, false).map_err(|_| other())? != *body {
                    return Err(other());
                }
                same += 1;
            }
        }
        if same != self.0.len() {
            return Err(other());
        }
        Ok(())
    }
}

/// `./bin/run` and `bin/run` are one file.
fn plain(name: &str) -> Option<String> {
    let mut parts = Vec::new();
    for part in Path::new(name).components() {
        match part {
            Component::Normal(p) => parts.push(p.to_str()?),
            Component::CurDir => {}
            _ => return None,
        }
    }
    (!parts.is_empty()).then(|| parts.join("/"))
}

/// Reads one ordinary file, once. What is opened is what is asked about: a
/// device or a pipe that a link leads to never ends.
fn read_file(path: &Path, limit: u64, follow: bool) -> anyhow::Result<Vec<u8>> {
    use std::os::unix::fs::OpenOptionsExt as _;
    let flags = libc::O_NONBLOCK | if follow { 0 } else { libc::O_NOFOLLOW };
    let file = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(flags)
        .open(path)
        .with_context(|| format!("cannot read {}", path.display()))?;
    if !file.metadata()?.is_file() {
        return Err(keyward_core::fault!("err.notAPluginPackage", "url" => path.display()));
    }
    let mut out = Vec::new();
    file.take(limit + 1).read_to_end(&mut out)?;
    if out.len() as u64 > limit {
        return Err(keyward_core::fault!("err.packageTooBig", "path" => path.display()));
    }
    Ok(out)
}

/// The path of an archive's entry inside the package. `None` is the litter the
/// system's archiver puts alongside.
fn entry_name(name: &str) -> anyhow::Result<Option<String>> {
    if name.starts_with('/') || name.starts_with("~/") {
        bail!("the archive has an absolute path \"{name}\"");
    }
    if name.contains(['\\', '\0']) {
        bail!("the archive has an entry with a character that is no part of a name: \"{name}\"");
    }
    if Path::new(name).components().any(|c| c == Component::ParentDir) {
        bail!("the archive entry \"{name}\" leads outside the package");
    }
    let Some(name) = plain(name) else { return Ok(None) };
    let litter = name.split('/').next() == Some("__MACOSX")
        || name.rsplit('/').next().is_some_and(|last| last.starts_with("._") || last == ".DS_Store");
    Ok((!litter).then_some(name))
}

fn untar(bytes: &[u8], put: &mut dyn FnMut(String, Vec<u8>) -> anyhow::Result<()>) -> anyhow::Result<()> {
    let mut room = Room::new();
    // The headers count too: an archive of nothing but them is a bomb as well.
    let stream = flate2::read::MultiGzDecoder::new(bytes).take(UNPACKED_MAX + (ENTRIES_MAX as u64) * 2048);
    let mut archive = tar::Archive::new(stream);
    for entry in archive.entries()? {
        let entry = entry.context("the archive did not unpack")?;
        room.entry()?;
        let raw = entry.path_bytes().into_owned();
        let name = String::from_utf8(raw).context("a name in the archive is not text")?;
        let kind = entry.header().entry_type();
        if kind.is_pax_global_extensions() {
            continue;
        }
        let Some(path) = entry_name(&name)? else { continue };
        if kind.is_dir() {
            continue;
        }
        if kind.is_symlink() || kind.is_hard_link() {
            bail!("the package has a link \"{name}\"; we do not install those");
        }
        if !kind.is_file() {
            bail!("\"{name}\" in the package is neither a file nor a directory");
        }
        let size = entry.size();
        let body = room.read(entry).context("the archive did not unpack")?;
        if body.len() as u64 != size {
            bail!("the archive ends before \"{name}\" does");
        }
        put(path, body)?;
    }
    // To the end: the checksum of the whole stands there.
    std::io::copy(&mut archive.into_inner(), &mut std::io::sink()).context("the archive did not unpack")?;
    Ok(())
}

/// The part of the zip format that archivers write: stored and deflated
/// entries, read by the directory at the end. Encrypted, split and 64-bit ones
/// are refused; none of them is under our limits or made for a package.
fn unzip(bytes: &[u8], put: &mut dyn FnMut(String, Vec<u8>) -> anyhow::Result<()>) -> anyhow::Result<()> {
    const END: &[u8] = b"PK\x05\x06";
    const ENTRY: &[u8] = b"PK\x01\x02";
    const LOCAL: &[u8] = b"PK\x03\x04";
    let bad = || anyhow::anyhow!("the archive did not unpack: it is not a zip file, or a damaged one");
    let part = |at: usize, len: usize| at.checked_add(len).and_then(|end| bytes.get(at..end)).ok_or_else(bad);
    let u16_at = |at: usize| part(at, 2).map(|b| usize::from(u16::from_le_bytes([b[0], b[1]])));
    let u32_at = |at: usize| part(at, 4).map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]]));

    // The end record is last, but for a comment of up to 64 KiB.
    let from = bytes.len().saturating_sub(22 + 0xffff);
    let end = (from..bytes.len().saturating_sub(21))
        .rev()
        .find(|&at| bytes[at..].starts_with(END) && u16_at(at + 20).is_ok_and(|n| at + 22 + n == bytes.len()))
        .ok_or_else(bad)?;
    let count = u16_at(end + 10)?;
    let mut at = u32_at(end + 16)? as usize;
    let mut room = Room::new();
    for _ in 0..count {
        room.entry()?;
        if part(at, 4)? != ENTRY {
            return Err(bad());
        }
        let (made_by, flags, method) = (u16_at(at + 4)? >> 8, u16_at(at + 8)?, u16_at(at + 10)?);
        let (crc, packed, size) = (u32_at(at + 16)?, u32_at(at + 20)? as usize, u32_at(at + 24)? as usize);
        let (name_len, extra, comment) = (u16_at(at + 28)?, u16_at(at + 30)?, u16_at(at + 32)?);
        let (attributes, local) = (u32_at(at + 38)?, u32_at(at + 42)? as usize);
        let name = std::str::from_utf8(part(at + 46, name_len)?).context("a name in the archive is not text")?;
        at += 46 + name_len + extra + comment;
        let Some(path) = entry_name(name)? else { continue };
        // Made on Unix: the mode is in the upper half.
        let mode = if made_by == 3 { attributes >> 16 & 0o170_000 } else { 0 };
        if name.ends_with('/') || mode == 0o040_000 {
            continue;
        }
        if mode == 0o120_000 {
            bail!("the package has a link \"{name}\"; we do not install those");
        }
        if !matches!(mode, 0 | 0o100_000) {
            bail!("\"{name}\" in the package is neither a file nor a directory");
        }
        if flags & 1 != 0 {
            bail!("\"{name}\" in the archive is encrypted");
        }
        if part(local, 4)? != LOCAL {
            return Err(bad());
        }
        let data = part(local + 30 + u16_at(local + 26)? + u16_at(local + 28)?, packed)?;
        let body = match method {
            0 => room.read(data),
            8 => room.read(flate2::read::DeflateDecoder::new(data)),
            other => bail!("\"{name}\" is packed in a way we do not read ({other})"),
        }
        .context("the archive did not unpack")?;
        let mut sum = flate2::Crc::new();
        sum.update(&body);
        if body.len() != size || sum.sum() != crc {
            return Err(bad());
        }
        put(path, body)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("kw-par-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("hello/bin")).unwrap();
        std::fs::write(dir.join("hello").join(MANIFEST), "{}").unwrap();
        std::fs::write(dir.join("hello/bin/run"), "#!/bin/sh\n".repeat(200)).unwrap();
        dir
    }

    fn pack(dir: &Path, what: &str, kind: &str) -> Vec<u8> {
        let file = dir.join(format!("p.{kind}"));
        let out = if kind == "zip" {
            // `-y` keeps a link a link.
            std::process::Command::new("/usr/bin/zip").current_dir(dir).args(["-q", "-r", "-y", "p.zip", what]).output()
        } else {
            std::process::Command::new("/usr/bin/tar").current_dir(dir).args(["-czf", "p.tar.gz", what]).output()
        };
        assert!(out.unwrap().status.success());
        std::fs::read(file).unwrap()
    }

    fn both(dir: &Path) -> [anyhow::Result<Parcel>; 2] {
        [Parcel::open(Kind::Zip, &pack(dir, "hello", "zip")), Parcel::open(Kind::TarGz, &pack(dir, "hello", "tar.gz"))]
    }

    #[test]
    fn a_folder_and_both_archives_of_it_are_one_package() {
        let dir = temp("same");
        std::fs::write(dir.join("hello/.DS_Store"), "").unwrap();
        let [zip, tar] = both(&dir).map(Result::unwrap);
        std::fs::remove_file(dir.join("hello/.DS_Store")).unwrap();
        let folder = Parcel::read(&dir.join("hello")).unwrap();
        assert_eq!((&zip, &tar), (&folder, &folder));
        assert_eq!(zip.tree(), folder.tree());
        assert_eq!(folder.file("./bin/run").map(<[u8]>::len), Some(2000));
        assert!(folder.file("../hello/bin/run").is_none() && folder.file("/bin/sh").is_none());
        // Open in the archive, with no directory around it.
        let bare = Parcel::open(Kind::TarGz, &pack(&dir.join("hello"), ".", "tar.gz"));
        assert!(bare.is_ok(), "{bare:?}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn what_is_written_is_the_package_with_modes_of_ours() {
        use std::os::unix::fs::PermissionsExt as _;
        let dir = temp("write");
        std::fs::set_permissions(dir.join("hello").join(MANIFEST), std::fs::Permissions::from_mode(0o777)).unwrap();
        let parcel = Parcel::read(&dir.join("hello")).unwrap();
        let dest = dir.join("out");
        parcel.write(&dest, "./bin/run").unwrap();
        assert_eq!(Parcel::read(&dest).unwrap(), parcel);
        let mode = |name: &str| std::fs::metadata(dest.join(name)).unwrap().permissions().mode() & 0o7777;
        assert_eq!((mode(""), mode("bin"), mode("bin/run"), mode(MANIFEST)), (0o700, 0o700, 0o755, 0o644));
        assert!(parcel.write(&dest, "bin/run").is_err(), "not over something");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_archive_with_a_link_is_refused_and_a_link_in_a_folder_is_left_behind() {
        let dir = temp("link");
        std::os::unix::fs::symlink("/etc/passwd", dir.join("hello/secrets")).unwrap();
        for got in both(&dir) {
            let e = got.unwrap_err().to_string();
            assert!(e.contains("link"), "got: {e}");
        }
        assert!(Parcel::read(&dir.join("hello")).unwrap().file("secrets").is_none());
        std::fs::remove_file(dir.join("hello/secrets")).unwrap();
        std::fs::hard_link(dir.join("hello/bin/run"), dir.join("hello/again")).unwrap();
        assert!(Parcel::open(Kind::TarGz, &pack(&dir, "hello", "tar.gz")).unwrap_err().to_string().contains("link"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn names_that_leave_the_package_are_refused() {
        for bad in ["/etc/passwd", "hello/../../etc/passwd", "~/evil", "a\\b"] {
            assert!(entry_name(bad).is_err(), "{bad}");
        }
        assert_eq!(entry_name("./hello/run").unwrap().as_deref(), Some("hello/run"));
        for litter in ["__MACOSX/hello/._run", "hello/._run", "./", "hello/.DS_Store"] {
            assert_eq!(entry_name(litter).unwrap(), None, "{litter}");
        }
    }

    fn of(files: &[&str]) -> anyhow::Result<Parcel> {
        Parcel(files.iter().map(|n| ((*n).to_string(), Vec::new())).collect()).rooted()
    }

    #[test]
    fn an_archive_is_one_package() {
        assert_eq!(of(&["hello/plugin.json", "hello/run"]).unwrap().0.into_keys().collect::<Vec<_>>(), ["plugin.json", "run"]);
        assert!(of(&["hello/plugin.json", "evil/plugin.json"]).unwrap_err().to_string().contains("err.archiveManyPackages"));
        assert!(of(&["hello/plugin.json", "evil/run"]).is_err());
        assert!(of(&["hello/run"]).unwrap_err().to_string().contains("err.archiveNoManifest"));
        assert!(of(&[]).is_err());
    }

    /// No disk holds both, but an archive does.
    #[test]
    fn an_archive_with_a_file_where_its_directory_is_is_refused() {
        let dir = temp("both");
        for (kind, name, add) in [(Kind::Zip, "zip", ["/usr/bin/zip", "-q", "p.zip"]), (Kind::TarGz, "tar", ["/usr/bin/tar", "-rf", "p.tar"])] {
            if kind == Kind::Zip {
                pack(&dir, "hello", name);
            } else {
                let out = std::process::Command::new("/usr/bin/tar").current_dir(&dir).args(["-cf", "p.tar", "hello"]).status();
                assert!(out.unwrap().success());
            }
            std::fs::create_dir_all(dir.join("flat")).unwrap();
            std::fs::write(dir.join("flat/hello"), "a file").unwrap();
            std::fs::rename(dir.join(format!("p.{name}")), dir.join(format!("flat/p.{name}"))).unwrap();
            let out = std::process::Command::new(add[0]).current_dir(dir.join("flat")).args(&add[1..]).arg("hello").status();
            assert!(out.unwrap().success());
            let mut bytes = std::fs::read(dir.join(format!("flat/p.{name}"))).unwrap();
            if kind == Kind::TarGz {
                use std::io::Write as _;
                let mut gz = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
                gz.write_all(&bytes).unwrap();
                bytes = gz.finish().unwrap();
            }
            let e = Parcel::open(kind, &bytes).unwrap_err().to_string();
            assert!(e.starts_with("err.archiveFileAndFolder"), "{name}: {e}");
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A program of this person that gets in between: the package has no
    /// links, so one that lies there is not of it.
    #[test]
    fn a_link_in_what_was_written_is_not_the_package() {
        let dir = temp("planted");
        let parcel = Parcel::read(&dir.join("hello")).unwrap();
        let out = dir.join("out");
        let refused = |what: &str| {
            let e = parcel.check_at(&out).expect_err(what).to_string();
            assert!(e.starts_with("err.packageNotAsShown"), "{what}: {e}");
        };
        parcel.write(&out, "bin/run").unwrap();
        std::os::unix::fs::symlink("/etc/hosts", out.join("json.py")).unwrap();
        refused("a link beside the files");
        std::fs::remove_file(out.join("json.py")).unwrap();
        parcel.check_at(&out).unwrap();
        // A link in place of a directory, to one with the very same files.
        std::fs::rename(out.join("bin"), dir.join("aside")).unwrap();
        std::os::unix::fs::symlink(dir.join("aside"), out.join("bin")).unwrap();
        refused("a directory led away");
        std::fs::remove_file(out.join("bin")).unwrap();
        refused("a file missing");
        std::fs::rename(dir.join("aside"), out.join("bin")).unwrap();
        std::fs::write(out.join("more"), "").unwrap();
        refused("a file more");
        std::fs::remove_file(out.join("more")).unwrap();
        std::fs::rename(&out, dir.join("away")).unwrap();
        std::os::unix::fs::symlink(dir.join("away"), &out).unwrap();
        refused("the whole of it led away");
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A device a link leads to never ends, and a pipe never begins.
    #[test]
    fn what_is_no_ordinary_file_is_not_read() {
        let dir = temp("device");
        let link = dir.join("zero.tar.gz");
        std::os::unix::fs::symlink("/dev/zero", &link).unwrap();
        assert!(Parcel::read(&link).unwrap_err().to_string().contains("err.notAPluginPackage"));
        let pipe = dir.join("hello/pipe");
        let name = std::ffi::CString::new(pipe.to_str().unwrap()).unwrap();
        // SAFETY: the string is alive and ends in a zero.
        assert_eq!(unsafe { libc::mkfifo(name.as_ptr(), 0o600) }, 0);
        assert!(Parcel::read(&dir.join("hello")).unwrap_err().to_string().contains("err.notAPluginPackage"));
        let e = Parcel::read(&dir.join("hello/bin/run")).unwrap_err().to_string();
        assert!(e.contains("neither a directory nor a"), "got: {e}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_limits_hold_whatever_the_headers_say() {
        let mut room = Room { bytes: 10, entries: 1 };
        assert_eq!(room.read(&b"1234567890"[..]).unwrap().len(), 10);
        assert!(room.read(std::io::repeat(0)).is_err());
        room.entry().unwrap();
        assert!(room.entry().is_err());
        let dir = temp("limits");
        assert!(read_file(&dir.join("hello/bin/run"), 1999, true).is_err());
        assert!(read_file(&dir.join("hello/bin/run"), 2000, true).is_ok());
        // Sparse: it takes no place on the disk.
        std::fs::File::create(dir.join("big.zip")).unwrap().set_len(PACKED_MAX + 1).unwrap();
        assert!(Parcel::read(&dir.join("big.zip")).unwrap_err().to_string().contains("err.packageTooBig"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_damaged_archive_is_refused_at_every_length() {
        let dir = temp("damaged");
        for (kind, name) in [(Kind::Zip, "zip"), (Kind::TarGz, "tar.gz")] {
            let whole = pack(&dir, "hello", name);
            for len in 0..whole.len() - 8 {
                assert!(Parcel::open(kind, &whole[..len]).is_err(), "{name} {len}");
            }
            // Never a panic, and never another package under a good checksum.
            let good = Parcel::open(kind, &whole).unwrap();
            for at in 0..whole.len() {
                let mut one = whole.clone();
                one[at] ^= 0x41;
                if let Ok(got) = Parcel::open(kind, &one) {
                    assert!(got.file("bin/run").is_none_or(|b| Some(b) == good.file("bin/run")), "{name} {at}");
                }
            }
        }
        let _ = std::fs::remove_dir_all(&dir);
    }
}

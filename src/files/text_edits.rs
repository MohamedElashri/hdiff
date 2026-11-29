use std::{
    fs::{self, Metadata, OpenOptions},
    io::{self, Read, Write},
    os::{
        fd::AsRawFd,
        unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt},
    },
    path::{Path, PathBuf},
};

use super::source::{decode_text, rename_with_flags};
use super::{Source, display_name};

pub(crate) fn save(sources: &[Source; 2], outputs: [Option<String>; 2]) -> Result<usize, String> {
    let mut staged = Vec::new();
    for (source, output) in sources.iter().zip(outputs) {
        let Some(output) = output else { continue };
        let path = source
            .path
            .as_deref()
            .ok_or("A staged change targets a read-only comparison input.")?;
        let write = StagedText::prepare(path, source.as_text().unwrap_or_default(), &output)
            .map_err(|error| format!("Couldn't prepare {}. {error}", path.display()))?;
        if let Some(write) = write {
            if staged
                .iter()
                .any(|item: &StagedText| same_file(&item.original, &write.original))
            {
                return Err("Both edits target the same file.".into());
            }
            staged.push(write);
        }
    }
    let exchange = |a: &Path, b: &Path| rename_with_flags(a, b, libc::RENAME_EXCHANGE);
    commit(staged, exchange)
}

fn commit(
    mut staged: Vec<StagedText>,
    exchange: impl Fn(&Path, &Path) -> io::Result<()>,
) -> Result<usize, String> {
    let mut completed = 0;
    let result = (|| {
        for item in &staged {
            item.check_original(&item.path)?;
            exchange(&item.replacement, &item.path)
                .map_err(|error| format!("Couldn't save {}. {error}", item.path.display()))?;
            completed += 1;
            // Check the actual file we displaced in case it changed during the exchange.
            item.check_original(&item.replacement)?;
        }
        Ok(staged.len())
    })();
    if result.is_ok() {
        return result;
    }

    let mut backups = Vec::new();
    staged.truncate(completed);
    for item in staged.into_iter().rev() {
        let can_restore = fs::symlink_metadata(&item.path)
            .is_ok_and(|current| same_version(&current, &item.revised));
        if !can_restore || exchange(&item.replacement, &item.path).is_err() {
            let _ = item.directory.keep();
            backups.push(item.replacement.display().to_string());
        }
    }
    if backups.is_empty() {
        return result;
    }
    Err(format!(
        "Saving did not complete. The previous contents are in {}.",
        backups.join(", ")
    ))
}

struct StagedText {
    path: PathBuf,
    directory: tempfile::TempDir,
    replacement: PathBuf,
    original: Metadata,
    revised: Metadata,
    before: Vec<u8>,
}

impl StagedText {
    fn prepare(path: &Path, expected: &str, output: &str) -> io::Result<Option<Self>> {
        let path = path.canonicalize()?;
        // Opening the original for writing enforces its permissions even if its directory is writable.
        let mut file = OpenOptions::new()
            .read(true)
            .write(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(&path)?;
        let original = file.metadata()?;
        if !original.is_file() {
            return Err(io::Error::other("The input is not a regular file."));
        }
        let mut before = Vec::new();
        file.read_to_end(&mut before)?;
        if decode_text(&before).as_deref() != Some(expected) {
            return Err(io::Error::other(
                "The input changed on disk. Reset the staged changes and reopen the current version.",
            ));
        }
        let after = encode_like(&before, output);
        if before == after {
            return Ok(None);
        }
        let parent = path.parent().unwrap_or_else(|| Path::new("."));
        let directory = tempfile::Builder::new()
            .prefix(".hdiff-")
            .permissions(fs::Permissions::from_mode(0o700))
            .tempdir_in(parent)?;
        let replacement = directory.path().join("file");
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&replacement)?;
        let created = file.metadata()?;
        if created.uid() != original.uid() || created.gid() != original.gid() {
            // The descriptor stays open through the ownership update.
            let status = unsafe { libc::fchown(file.as_raw_fd(), original.uid(), original.gid()) };
            if status != 0 {
                return Err(io::Error::last_os_error());
            }
        }
        file.write_all(&after)?;
        file.set_permissions(fs::Permissions::from_mode(original.mode() & 0o7777))?;
        file.sync_all()?;
        let revised = file.metadata()?;
        Ok(Some(Self {
            path,
            directory,
            replacement,
            original,
            revised,
            before,
        }))
    }

    fn check_original(&self, path: &Path) -> Result<(), String> {
        let matches = fs::symlink_metadata(path)
            .is_ok_and(|current| same_version(&current, &self.original))
            && fs::read(path).is_ok_and(|data| data == self.before);
        if matches {
            return Ok(());
        }
        Err(format!(
            "{} changed on disk. Reset the staged changes and reopen the current version.",
            display_name(&self.path)
        ))
    }
}

fn same_file(a: &Metadata, b: &Metadata) -> bool {
    a.dev() == b.dev() && a.ino() == b.ino()
}

fn same_version(a: &Metadata, b: &Metadata) -> bool {
    same_file(a, b)
        && a.len() == b.len()
        && (a.mtime(), a.mtime_nsec()) == (b.mtime(), b.mtime_nsec())
        && (a.mode(), a.uid(), a.gid()) == (b.mode(), b.uid(), b.gid())
}

fn encode_like(before: &[u8], text: &str) -> Vec<u8> {
    if before.starts_with(&[0xff, 0xfe]) || before.starts_with(&[0xfe, 0xff]) {
        let mut bytes = before[..2].to_vec();
        let little = before[0] == 0xff;
        for unit in text.encode_utf16() {
            bytes.extend(if little {
                unit.to_le_bytes()
            } else {
                unit.to_be_bytes()
            });
        }
        bytes
    } else {
        let mut bytes = if before.starts_with(&[0xef, 0xbb, 0xbf]) {
            before[..3].to_vec()
        } else {
            Vec::new()
        };
        bytes.extend_from_slice(text.as_bytes());
        bytes
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    #[test]
    fn a_second_exchange_failure_restores_the_first_original() {
        let dir = tempfile::tempdir().unwrap();
        let files = [dir.path().join("a"), dir.path().join("b")];
        let staged = files
            .iter()
            .map(|path| {
                fs::write(path, b"\xff\xfea\x00\n\x00").unwrap();
                StagedText::prepare(path, "a\n", "b\n").unwrap().unwrap()
            })
            .collect::<Vec<_>>();
        let first = files[0].metadata().unwrap();
        let exchanges = Cell::new(0);
        let result = commit(staged, |a, b| {
            let count = exchanges.replace(exchanges.get() + 1);
            if count == 1 {
                return Err(io::Error::other("injected second exchange failure"));
            }
            rename_with_flags(a, b, libc::RENAME_EXCHANGE)
        });
        assert!(
            result
                .unwrap_err()
                .contains("injected second exchange failure")
        );
        assert_eq!(exchanges.get(), 3);
        assert!(same_file(&first, &files[0].metadata().unwrap()));
        for file in files {
            assert_eq!(fs::read(file).unwrap(), b"\xff\xfea\x00\n\x00");
        }
    }
}

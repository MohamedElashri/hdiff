use std::{
    collections::{BTreeMap, BTreeSet},
    fs, io,
    path::{Path, PathBuf},
};

use walkdir::WalkDir;

use super::{
    FolderOptions, Folders, apply_folder_operations, check_folder_paths, is_relative_item_path,
};

pub(crate) fn paths(root: &Path) -> Result<BTreeSet<PathBuf>, String> {
    super::index(root, &FolderOptions::default()).map(|entries| entries.into_keys().collect())
}

pub(crate) enum Operation {
    Copy,
    Clone(BTreeSet<PathBuf>),
}

pub(crate) fn apply(
    folders: &Folders,
    items: BTreeMap<PathBuf, (usize, Operation)>,
) -> Vec<(PathBuf, Result<(), String>)> {
    apply_folder_operations(items, |path, (side, operation)| match operation {
        Operation::Copy => folders.copy(path, side),
        Operation::Clone(deletions) => clone_folder(&folders.roots, path, side, &deletions),
    })
}

fn locations(roots: &[PathBuf; 2], key: &Path, from: usize) -> Result<[PathBuf; 2], String> {
    if from > 1 || !is_relative_item_path(key) {
        return Err("Invalid folder clone.".into());
    }
    let roots = roots.each_ref().map(|root| {
        root.canonicalize()
            .map_err(|error| format!("{}: {error}", root.display()))
    });
    let [a, b] = roots;
    let roots = [a?, b?];
    check_folder_paths(&roots, key.ancestors()).map_err(|error| error.to_string())?;
    let source = roots[from].join(key);
    let target = roots[1 - from].join(key);
    if source.starts_with(&target) || target.starts_with(&source) {
        return Err("Source and destination folders overlap.".into());
    }
    if !source.is_dir() {
        return Err("The clone source must be a folder.".into());
    }
    Ok([source, target])
}

pub(crate) fn clone_preview(
    roots: &[PathBuf; 2],
    key: &Path,
    from: usize,
) -> Result<BTreeSet<PathBuf>, String> {
    let [source, target] = locations(roots, key, from)?;
    removals(&source, &target)
}

fn removals(source: &Path, target: &Path) -> Result<BTreeSet<PathBuf>, String> {
    if !target.is_dir() {
        return Ok(BTreeSet::new());
    }
    let source_entries = super::index(source, &FolderOptions::default())?;
    let target_entries = super::index(target, &FolderOptions::default())?;
    Ok(target_entries
        .into_iter()
        .filter_map(|(path, entry)| {
            let survives = source_entries
                .get(&path)
                .is_some_and(|source| source.kind == entry.kind);
            (!survives).then_some(path)
        })
        .collect())
}

fn clone_folder(
    roots: &[PathBuf; 2],
    key: &Path,
    from: usize,
    expected_deletions: &BTreeSet<PathBuf>,
) -> Result<(), String> {
    let [source, target] = locations(roots, key, from)?;
    if !removals(&source, &target)?.is_subset(expected_deletions) {
        return Err("The destination changed. Review the clone again.".into());
    }
    let parent = target.parent().ok_or("Invalid clone destination.")?;
    fs::create_dir_all(parent).map_err(|error| error.to_string())?;
    let temporary = tempfile::Builder::new()
        .prefix(".hdiff-clone-")
        .tempdir_in(parent)
        .map_err(|error| error.to_string())?;
    let replacement = temporary.path().join("replacement");
    copy_tree(&source, &replacement)?;
    let [_, current_target] = locations(roots, key, from)?;
    if target != current_target || !removals(&replacement, &target)?.is_subset(expected_deletions) {
        return Err("The destination changed. Review the clone again.".into());
    }
    replace_directory(&replacement, &target).map_err(|error| format!("{}: {error}", key.display()))
}

fn copy_tree(source: &Path, destination: &Path) -> Result<(), String> {
    for item in WalkDir::new(source).follow_links(false) {
        let item = item.map_err(|error| error.to_string())?;
        let kind = item.file_type();
        if !kind.is_dir() && !kind.is_file() && !kind.is_symlink() {
            return Err(format!("Can't clone {}.", item.path().display()));
        }
    }
    #[cfg(target_os = "macos")]
    {
        let result = std::process::Command::new("/usr/bin/ditto")
            .args([source, destination])
            .output()
            .map_err(|error| error.to_string())?;
        if !result.status.success() {
            return Err(String::from_utf8_lossy(&result.stderr).trim().to_owned());
        }
        Ok(())
    }
    #[cfg(target_os = "linux")]
    {
        let result = std::process::Command::new("cp")
            .args(["-a", "--"])
            .args([source, destination])
            .output()
            .map_err(|error| format!("Can't start cp. {error}"))?;
        if !result.status.success() {
            return Err(String::from_utf8_lossy(&result.stderr).trim().to_owned());
        }
        Ok(())
    }
    #[cfg(not(any(target_os = "macos", target_os = "linux")))]
    {
        let _ = destination;
        Err("Folder cloning is unavailable on this platform.".into())
    }
}

#[cfg(target_os = "macos")]
fn replace_directory(source: &Path, target: &Path) -> io::Result<()> {
    use std::{ffi::CString, os::unix::ffi::OsStrExt};

    const RENAME_SWAP: std::ffi::c_uint = 2;
    const RENAME_EXCL: std::ffi::c_uint = 4;
    unsafe extern "C" {
        fn renamex_np(
            from: *const std::ffi::c_char,
            to: *const std::ffi::c_char,
            flags: std::ffi::c_uint,
        ) -> std::ffi::c_int;
    }

    let flags = if target.is_dir() {
        RENAME_SWAP
    } else {
        RENAME_EXCL
    };
    let source = CString::new(source.as_os_str().as_bytes())?;
    let target = CString::new(target.as_os_str().as_bytes())?;
    // SAFETY: Both arguments are owned, nul-terminated paths valid for the call.
    if unsafe { renamex_np(source.as_ptr(), target.as_ptr(), flags) } == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

#[cfg(target_os = "linux")]
fn replace_directory(source: &Path, target: &Path) -> io::Result<()> {
    let flags = if target.is_dir() {
        libc::RENAME_EXCHANGE
    } else {
        libc::RENAME_NOREPLACE
    };
    super::rename_with_flags(source, target, flags)
}

#[cfg(not(any(target_os = "macos", target_os = "linux")))]
fn replace_directory(_source: &Path, _target: &Path) -> io::Result<()> {
    Err(io::Error::new(
        io::ErrorKind::Unsupported,
        "Atomic directory replacement is unavailable.",
    ))
}

#[cfg(all(test, any(target_os = "macos", target_os = "linux")))]
mod tests {
    use super::*;

    #[test]
    fn clone_checks_deletions_and_includes_hidden_files() {
        let root = tempfile::tempdir().unwrap();
        let roots = ["a", "b"].map(|name| root.path().join(name));
        for directory in &roots {
            fs::create_dir_all(directory.join("sub")).unwrap();
        }
        fs::write(roots[0].join("sub/.hidden"), b"source").unwrap();
        fs::write(roots[1].join("sub/extra"), b"destination").unwrap();
        let key = Path::new("sub");
        let expected = clone_preview(&roots, key, 0).unwrap();
        assert_eq!(expected, BTreeSet::from([PathBuf::from("extra")]));
        fs::write(roots[1].join("sub/later"), b"keep until confirmed").unwrap();
        assert!(clone_folder(&roots, key, 0, &expected).is_err());
        assert!(roots[1].join("sub/later").exists());
        let expected = clone_preview(&roots, key, 0).unwrap();
        clone_folder(&roots, key, 0, &expected).unwrap();
        assert_eq!(fs::read(roots[1].join("sub/.hidden")).unwrap(), b"source");
        assert!(!roots[1].join("sub/extra").exists());
        assert!(!roots[1].join("sub/later").exists());
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn folder_copy_detects_and_preserves_resource_forks_and_metadata() {
        use std::{
            fs::FileTimes,
            process::Command,
            time::{Duration, UNIX_EPOCH},
        };
        let root = tempfile::tempdir().unwrap();
        let roots = ["a", "b"].map(|name| root.path().join(name));
        for directory in &roots {
            fs::create_dir(directory).unwrap();
        }
        let key = Path::new("sample");
        let [left, right] = roots.each_ref().map(|root| root.join(key));
        fs::write(&left, b"same data fork").unwrap();
        fs::write(&right, b"same data fork").unwrap();
        fs::write(left.join("..namedfork/rsrc"), b"original resource data").unwrap();
        assert!(
            Command::new("/usr/bin/xattr")
                .args(["-w", "org.hdiff.fixture", "fixture"])
                .arg(&left)
                .status()
                .unwrap()
                .success()
        );
        let date = UNIX_EPOCH + Duration::from_secs(1_700_000_000);
        fs::File::open(&left)
            .unwrap()
            .set_times(FileTimes::new().set_modified(date))
            .unwrap();

        let folders = Folders::compare(roots.clone()).unwrap();
        assert_eq!(folders.rows[0].kind, crate::text_diff::Kind::Modified);
        folders.copy(key, 0).unwrap();
        assert_eq!(
            fs::read(right.join("..namedfork/rsrc")).unwrap(),
            b"original resource data"
        );
        assert_eq!(fs::metadata(&right).unwrap().modified().unwrap(), date);
        let copied_attribute = Command::new("/usr/bin/xattr")
            .args(["-p", "org.hdiff.fixture"])
            .arg(&right)
            .output()
            .unwrap();
        assert!(copied_attribute.status.success());
        assert_eq!(copied_attribute.stdout.trim_ascii_end(), b"fixture");
        assert_eq!(
            Folders::compare(roots).unwrap().rows[0].kind,
            crate::text_diff::Kind::Same
        );
    }
}

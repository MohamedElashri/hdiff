use std::{
    collections::{BTreeMap, BTreeSet},
    fs::{self, File},
    io,
    path::{Path, PathBuf},
    sync::Mutex,
};

use walkdir::WalkDir;

#[cfg(target_os = "macos")]
use super::source::equal_file_streams;
use super::source::equal_files;
#[cfg(all(target_os = "linux", feature = "bridge"))]
use super::source::rename_with_flags;
use super::{Source, display_name, is_relative_item_path, missing_image_peers};
use crate::text_diff::Kind;

fn check_folder_paths<'a>(
    roots: &[PathBuf; 2],
    paths: impl Iterator<Item = &'a Path>,
) -> io::Result<()> {
    for path in paths.filter(|path| !path.as_os_str().is_empty()) {
        for root in roots {
            let location = root.join(path);
            match fs::symlink_metadata(&location) {
                Ok(info) if !info.is_dir() => {
                    return Err(io::Error::other(format!(
                        "{} is not a directory",
                        location.display()
                    )));
                }
                Ok(_) => {}
                Err(error) if error.kind() == io::ErrorKind::NotFound => {}
                Err(error) => return Err(error),
            }
        }
    }
    Ok(())
}

#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(feature = "bridge", derive(serde::Serialize, serde::Deserialize))]
pub enum EntryType {
    File,
    Directory,
    Link,
    Other,
}

#[derive(Clone)]
struct Entry {
    kind: EntryType,
    size: u64,
    modified: Option<u64>,
}

#[derive(Clone)]
#[cfg_attr(feature = "bridge", derive(serde::Serialize, serde::Deserialize))]
pub struct FolderRow {
    pub path: PathBuf,
    pub left: Option<EntryType>,
    pub right: Option<EntryType>,
    pub sizes: [Option<u64>; 2],
    #[cfg_attr(feature = "bridge", serde(default))]
    pub modified: [Option<u64>; 2],
    pub kind: Kind,
    pub error: Option<String>,
}

pub struct Folders {
    pub roots: [PathBuf; 2],
    pub rows: Vec<FolderRow>,
}

static FOLDER_COPY_LOCK: Mutex<()> = Mutex::new(());

fn apply_folder_operations<T>(
    items: impl IntoIterator<Item = (PathBuf, T)>,
    mut apply: impl FnMut(&Path, T) -> Result<(), String>,
) -> Vec<(PathBuf, Result<(), String>)> {
    let _guard = FOLDER_COPY_LOCK
        .lock()
        .unwrap_or_else(|error| error.into_inner());
    items
        .into_iter()
        .map(|(path, operation)| {
            let result = apply(&path, operation);
            (path, result)
        })
        .collect()
}

#[cfg(feature = "bridge")]
pub(crate) mod workflows;

#[derive(Default)]
pub struct FolderOptions {
    pub exclude: BTreeSet<PathBuf>,
    pub hide_hidden: bool,
    pub skip_above: Option<u64>,
}

fn index(root: &Path, options: &FolderOptions) -> Result<BTreeMap<PathBuf, Entry>, String> {
    let mut result = BTreeMap::new();
    let walker = WalkDir::new(root).min_depth(1).follow_links(false);
    for item in walker.into_iter().filter_entry(|entry| {
        if entry.depth() == 0 {
            return true;
        }
        let hidden = options.hide_hidden && entry.file_name().as_encoded_bytes().starts_with(b".");
        !hidden
            && !options
                .exclude
                .contains(entry.path().strip_prefix(root).unwrap_or(entry.path()))
    }) {
        let item = item.map_err(|e| e.to_string())?;
        let key = item
            .path()
            .strip_prefix(root)
            .map_err(|e| e.to_string())?
            .to_path_buf();
        let ty = item.file_type();
        let kind = if ty.is_dir() {
            EntryType::Directory
        } else if ty.is_symlink() {
            EntryType::Link
        } else if ty.is_file() {
            EntryType::File
        } else {
            EntryType::Other
        };
        let metadata = item.metadata().map_err(|e| e.to_string())?;
        let modified = metadata.modified().ok().and_then(|time| {
            time.duration_since(std::time::UNIX_EPOCH)
                .ok()
                .map(|elapsed| elapsed.as_secs())
        });
        let size = if kind == EntryType::File {
            metadata.len()
        } else {
            0
        };
        result.insert(
            key,
            Entry {
                kind,
                size,
                modified,
            },
        );
    }
    Ok(result)
}

fn equal_folder_files(a: &Path, b: &Path) -> io::Result<bool> {
    if !equal_files(a, b)? {
        return Ok(false);
    }
    #[cfg(target_os = "macos")]
    {
        fn resource_fork(path: &Path) -> io::Result<Option<File>> {
            match File::open(path.join("..namedfork/rsrc")) {
                Ok(fork) if fork.metadata()?.len() > 0 => Ok(Some(fork)),
                Ok(_) => Ok(None),
                Err(error)
                    if matches!(
                        error.kind(),
                        io::ErrorKind::NotFound | io::ErrorKind::Unsupported
                    ) =>
                {
                    Ok(None)
                }
                Err(error) => Err(error),
            }
        }
        match (resource_fork(a)?, resource_fork(b)?) {
            (None, None) => Ok(true),
            (Some(a), Some(b)) => equal_file_streams(a, b),
            _ => Ok(false),
        }
    }
    #[cfg(not(target_os = "macos"))]
    Ok(true)
}

#[cfg(target_os = "macos")]
fn copy_regular_file(source: &Path, destination: &Path) -> io::Result<()> {
    use std::{
        ffi::{CString, c_char, c_void},
        os::unix::ffi::OsStrExt,
        ptr,
    };

    unsafe extern "C" {
        fn copyfile(
            source: *const c_char,
            destination: *const c_char,
            state: *mut c_void,
            flags: u32,
        ) -> i32;
    }
    const COPYFILE_ALL: u32 = 0xf;
    const COPYFILE_EXCL: u32 = 1 << 17;
    const COPYFILE_NOFOLLOW: u32 = (1 << 18) | (1 << 19);
    let temporary = tempfile::tempdir_in(destination.parent().unwrap_or(Path::new(".")))?;
    let copy = temporary.path().join("copy");
    let from = CString::new(source.as_os_str().as_bytes())?;
    let to = CString::new(copy.as_os_str().as_bytes())?;
    // SAFETY: Both paths are live nul-terminated buffers and null requests default state.
    if unsafe {
        copyfile(
            from.as_ptr(),
            to.as_ptr(),
            ptr::null_mut(),
            COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW,
        )
    } != 0
    {
        return Err(io::Error::last_os_error());
    }
    if !fs::symlink_metadata(&copy)?.is_file() {
        return Err(io::Error::other("Source changed type while copying"));
    }
    fs::rename(&copy, destination)
}

#[cfg(not(target_os = "macos"))]
fn copy_regular_file(source: &Path, destination: &Path) -> io::Result<()> {
    let mut input = File::open(source)?;
    let mut temporary =
        tempfile::NamedTempFile::new_in(destination.parent().unwrap_or(Path::new(".")))?;
    io::copy(&mut input, &mut temporary)?;
    temporary
        .as_file()
        .set_permissions(input.metadata()?.permissions())?;
    temporary
        .persist(destination)
        .map(|_| ())
        .map_err(|e| e.error)
}

impl Folders {
    pub fn compare(roots: [PathBuf; 2]) -> Result<Self, String> {
        Self::compare_with(roots, &FolderOptions::default())
    }

    pub fn compare_with(roots: [PathBuf; 2], options: &FolderOptions) -> Result<Self, String> {
        if roots.iter().any(|root| !root.is_dir()) {
            return Err("Choose a folder for both sides.".into());
        }
        let [left, right] = [index(&roots[0], options)?, index(&roots[1], options)?];
        let mut rows: Vec<_> = left
            .keys()
            .chain(right.keys())
            .collect::<BTreeSet<_>>()
            .into_iter()
            .map(|path| {
                let a = left.get(path);
                let b = right.get(path);
                let mut error = None;
                let kind = match (a, b) {
                    (Some(a), Some(b)) => {
                        let equal = match (a.kind, b.kind) {
                            (EntryType::Directory, EntryType::Directory) => Ok(true),
                            (EntryType::File, EntryType::File) if a.size == b.size => {
                                if options.skip_above.is_some_and(|limit| a.size > limit) {
                                    Ok(true)
                                } else {
                                    equal_folder_files(&roots[0].join(path), &roots[1].join(path))
                                }
                            }
                            (EntryType::Link, EntryType::Link) => {
                                fs::read_link(roots[0].join(path)).and_then(|a| {
                                    fs::read_link(roots[1].join(path)).map(|b| a == b)
                                })
                            }
                            _ => Ok(false),
                        };
                        match equal {
                            Ok(true) => Kind::Same,
                            Ok(false) => Kind::Modified,
                            Err(e) => {
                                error = Some(e.to_string());
                                Kind::Modified
                            }
                        }
                    }
                    (Some(_), None) => Kind::Removed,
                    _ => Kind::Added,
                };
                FolderRow {
                    path: path.clone(),
                    left: a.map(|x| x.kind),
                    right: b.map(|x| x.kind),
                    sizes: [a, b]
                        .map(|entry| entry.filter(|e| e.kind == EntryType::File).map(|e| e.size)),
                    modified: [a, b].map(|entry| entry.and_then(|entry| entry.modified)),
                    kind,
                    error,
                }
            })
            .collect();
        let mut dirty_dirs = BTreeSet::new();
        for row in rows.iter().rev() {
            if row.kind != Kind::Same {
                dirty_dirs.extend(
                    row.path
                        .ancestors()
                        .skip(1)
                        .filter(|p| !p.as_os_str().is_empty())
                        .map(Path::to_path_buf),
                );
            }
        }
        for row in &mut rows {
            if row.kind == Kind::Same && dirty_dirs.contains(&row.path) {
                row.kind = Kind::Modified;
            }
        }
        Ok(Self { roots, rows })
    }

    pub fn copy(&self, key: &Path, from: usize) -> Result<(), String> {
        if from > 1 || key.as_os_str().is_empty() {
            return Err("Invalid folder copy.".into());
        }
        let to = 1 - from;
        let source = self.roots[from].join(key);
        let destination = self.roots[to].join(key);
        let run = || -> io::Result<()> {
            if !is_relative_item_path(key) {
                return Err(io::Error::other("Invalid relative path"));
            }
            check_folder_paths(&self.roots, key.ancestors().skip(1))?;
            let source_type = fs::symlink_metadata(&source)?.file_type();
            let existing = match fs::symlink_metadata(&destination) {
                Ok(info) => Some(info.file_type()),
                Err(e) if e.kind() == io::ErrorKind::NotFound => None,
                Err(e) => return Err(e),
            };
            if source_type.is_dir() && existing.is_none_or(|t| t.is_dir()) {
                return fs::create_dir_all(&destination);
            }
            #[cfg(unix)]
            if source_type.is_symlink() && existing.is_none_or(|t| t.is_symlink()) {
                let parent = destination.parent().unwrap_or(Path::new("."));
                fs::create_dir_all(parent)?;
                let temporary = tempfile::tempdir_in(parent)?;
                let link = temporary.path().join("link");
                std::os::unix::fs::symlink(fs::read_link(&source)?, &link)?;
                return fs::rename(link, &destination);
            }
            if !source_type.is_file() || existing.is_some_and(|t| !t.is_file()) {
                return Err(io::Error::other(
                    "Source or destination type cannot be copied safely",
                ));
            }
            if let Some(parent) = destination.parent() {
                fs::create_dir_all(parent)?;
            }
            copy_regular_file(&source, &destination)
        };
        run().map_err(|e| format!("{}: {e}", key.display()))
    }

    pub fn apply_copies(
        &self,
        staged: BTreeMap<PathBuf, usize>,
    ) -> Vec<(PathBuf, Result<(), String>)> {
        apply_folder_operations(staged, |path, side| self.copy(path, side))
    }

    pub fn previews(&self, row: &FolderRow) -> Result<[Source; 2], String> {
        let [left, right] = [row.left, row.right];
        let is_file = |entry| matches!(entry, None | Some(EntryType::File));
        if !is_file(left) || !is_file(right) {
            return Err("Choose a file inside the folder to compare its contents.".into());
        }
        let empty = || Source::text(format!("{} (missing)", display_name(&row.path)), "");
        let a = left
            .map(|_| Source::read(&self.roots[0].join(&row.path)))
            .transpose()?;
        let b = right
            .map(|_| Source::read(&self.roots[1].join(&row.path)))
            .transpose()?;
        Ok(missing_image_peers(a, b, empty))
    }
}

#[cfg(test)]
mod tests {
    use super::super::sandbox;
    use super::*;

    #[test]
    fn folder_compare_detects_same_size_changes_and_preserves_destination_files() {
        let temp = sandbox();
        let a = temp.path().join("a");
        let b = temp.path().join("b");
        for root in [&a, &b] {
            fs::create_dir_all(root.join("nested")).unwrap();
            fs::write(root.join("same.txt"), "hello").unwrap();
        }
        fs::write(a.join("nested/edit.txt"), "left").unwrap();
        fs::write(b.join("nested/edit.txt"), "rite").unwrap();
        fs::write(b.join("nested/extra.txt"), "keep").unwrap();
        let diff = Folders::compare([a, b.clone()]).unwrap();
        assert_eq!(
            diff.rows
                .iter()
                .find(|r| r.path == Path::new("nested"))
                .unwrap()
                .kind,
            Kind::Modified
        );
        let edited = diff
            .rows
            .iter()
            .find(|r| r.path == Path::new("nested/edit.txt"))
            .unwrap();
        assert_eq!(edited.kind, Kind::Modified);
        let [l, r] = diff.previews(edited).unwrap();
        assert_eq!((l.as_text(), r.as_text()), (Some("left"), Some("rite")));
        diff.copy(Path::new("nested/edit.txt"), 0).unwrap();
        assert_eq!(
            fs::read_to_string(b.join("nested/edit.txt")).unwrap(),
            "left"
        );
        assert_eq!(
            fs::read_to_string(b.join("nested/extra.txt")).unwrap(),
            "keep"
        );
    }

    #[cfg(unix)]
    #[test]
    fn folder_copy_refuses_to_write_through_directory_links() {
        use std::os::unix::fs::symlink;
        let temp = sandbox();
        let a = temp.path().join("a");
        let b = temp.path().join("b");
        let outside = temp.path().join("outside");
        for dir in [a.join("nested"), b.clone(), outside.clone()] {
            fs::create_dir_all(dir).unwrap();
        }
        fs::write(a.join("nested/test.txt"), "hello").unwrap();
        symlink(&outside, b.join("nested")).unwrap();
        let diff = Folders::compare([a, b]).unwrap();
        assert!(diff.copy(Path::new("nested/test.txt"), 0).is_err());
        assert!(!outside.join("test.txt").exists());
    }
}

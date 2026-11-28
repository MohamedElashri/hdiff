use std::{
    collections::{BTreeMap, BTreeSet},
    ffi::OsStr,
    fs::{self, File},
    io::{self, BufReader, Write},
    path::{Component, Path, PathBuf},
    process::{Command, Output},
    sync::{Arc, Mutex},
};

use image::{ImageFormat, RgbaImage};
use walkdir::WalkDir;

use crate::images::ImageAsset;
use crate::text_diff::Kind;

#[derive(Clone)]
pub enum Content {
    Text(Arc<str>),
    Image(Arc<ImageAsset>),
    Binary(Arc<[u8]>),
}

#[derive(Clone)]
pub struct Source {
    pub name: String,
    pub path: Option<PathBuf>,
    pub content: Content,
}

impl Source {
    pub fn text(name: impl Into<String>, body: impl Into<String>) -> Self {
        Self {
            name: name.into(),
            path: None,
            content: Content::Text(Arc::from(body.into())),
        }
    }

    pub fn read(path: &Path) -> Result<Self, String> {
        let bytes = fs::read(path).map_err(|e| format!("Can't read {}. {e}", path.display()))?;
        let mut source = Self::from_bytes(display_name(path), bytes)?;
        source.path = Some(path.to_path_buf());
        Ok(source)
    }

    pub fn from_bytes(name: String, bytes: Vec<u8>) -> Result<Self, String> {
        let format = image::guess_format(&bytes).ok().or_else(|| {
            Path::new(&name)
                .extension()
                .and_then(OsStr::to_str)
                .and_then(ImageFormat::from_extension)
        });

        let content = match ImageAsset::decode(&bytes, format)
            .map_err(|error| format!("Can't open {name}. {error}"))?
        {
            Some(image) => Content::Image(Arc::new(image)),
            None => match decode_text(&bytes) {
                Some(text) => Content::Text(text.into()),
                None => Content::Binary(bytes.into()),
            },
        };

        Ok(Self {
            name,
            path: None,
            content,
        })
    }

    pub fn same_item(&self, other: &Self) -> bool {
        match (&self.content, &other.content) {
            (Content::Text(a), Content::Text(b)) => Arc::ptr_eq(a, b),
            (Content::Image(a), Content::Image(b)) => Arc::ptr_eq(a, b),
            (Content::Binary(a), Content::Binary(b)) => Arc::ptr_eq(a, b),
            _ => false,
        }
    }

    pub fn as_text(&self) -> Option<&str> {
        match &self.content {
            Content::Text(text) => Some(text),
            _ => None,
        }
    }
}

fn decode_text(bytes: &[u8]) -> Option<String> {
    if let Some(data) = bytes
        .strip_prefix(&[0xff, 0xfe])
        .or_else(|| bytes.strip_prefix(&[0xfe, 0xff]))
    {
        if data.len() % 2 != 0 {
            return None;
        }
        let little = bytes[0] == 0xff;
        let units: Vec<_> = data
            .chunks_exact(2)
            .map(|b| {
                if little {
                    u16::from_le_bytes([b[0], b[1]])
                } else {
                    u16::from_be_bytes([b[0], b[1]])
                }
            })
            .collect();
        return String::from_utf16(&units).ok();
    }
    let bytes = bytes.strip_prefix(&[0xef, 0xbb, 0xbf]).unwrap_or(bytes);
    let text = std::str::from_utf8(bytes).ok()?;
    (!text
        .chars()
        .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t' | '\u{c}')))
    .then(|| text.to_owned())
}

pub fn display_name(path: &Path) -> String {
    path.file_name()
        .unwrap_or(path.as_os_str())
        .to_string_lossy()
        .into_owned()
}

pub fn save_atomic(path: &Path, contents: &[u8]) -> io::Result<()> {
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let mut temp = tempfile::NamedTempFile::new_in(parent)?;
    temp.write_all(contents)?;
    temp.persist(path).map_err(|e| e.error)?;
    Ok(())
}

pub(crate) fn is_relative_item_path(path: &Path) -> bool {
    !path.as_os_str().is_empty()
        && path
            .components()
            .all(|part| matches!(part, Component::Normal(_)))
}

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
#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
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
#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
pub struct FolderRow {
    pub path: PathBuf,
    pub left: Option<EntryType>,
    pub right: Option<EntryType>,
    pub sizes: [Option<u64>; 2],
    #[cfg_attr(feature = "macos-bridge", serde(default))]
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

#[cfg(feature = "macos-bridge")]
pub(crate) mod folder_workflows;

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

fn equal_files(a: &Path, b: &Path) -> io::Result<bool> {
    equal_file_streams(File::open(a)?, File::open(b)?)
}

fn equal_file_streams(a: File, b: File) -> io::Result<bool> {
    use io::BufRead;
    let mut a = BufReader::with_capacity(64 * 1024, a);
    let mut b = BufReader::with_capacity(64 * 1024, b);
    loop {
        let a_buf = a.fill_buf()?;
        let b_buf = b.fill_buf()?;
        let n = a_buf.len().min(b_buf.len());
        if n == 0 {
            return Ok(a_buf.len() == b_buf.len());
        }
        if a_buf[..n] != b_buf[..n] {
            return Ok(false);
        }
        a.consume(n);
        b.consume(n);
    }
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

pub(crate) fn missing_image_peers(
    a: Option<Source>,
    b: Option<Source>,
    empty: impl Fn() -> Source,
) -> [Source; 2] {
    fn peer(other: Option<&Source>, mut source: Source) -> Source {
        match other.map(|s| &s.content) {
            Some(Content::Image(img)) => {
                source.content =
                    Content::Image(Arc::new(RgbaImage::new(img.width(), img.height()).into()))
            }
            Some(Content::Binary(_)) => source.content = Content::Binary(Arc::from([])),
            _ => {}
        }
        source
    }
    let [missing_a, missing_b] = [peer(b.as_ref(), empty()), peer(a.as_ref(), empty())];
    [a.unwrap_or(missing_a), b.unwrap_or(missing_b)]
}

#[derive(Clone)]
#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
pub struct GitRow {
    pub a: Option<PathBuf>,
    pub b: Option<PathBuf>,
    pub kind: Kind,
    #[cfg_attr(
        feature = "macos-bridge",
        serde(default, skip_serializing_if = "Option::is_none")
    )]
    pub submodule: Option<submodules::SubmoduleChange>,
}

impl GitRow {
    pub fn path(&self) -> &Path {
        self.b
            .as_deref()
            .or(self.a.as_deref())
            .unwrap_or(Path::new(""))
    }
}

#[derive(Clone)]
#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
pub struct Commit {
    pub id: String,
    pub date: String,
    pub subject: String,
    pub path: Option<PathBuf>,
    #[cfg_attr(feature = "macos-bridge", serde(default))]
    pub author: String,
    #[cfg_attr(feature = "macos-bridge", serde(default))]
    pub email: String,
    #[cfg_attr(feature = "macos-bridge", serde(default))]
    pub body: String,
}

pub struct Repository {
    pub root: PathBuf,
    pub rows: Vec<GitRow>,
    pub resolved_a: String,
    pub resolved_b: Option<String>,
    working_tree_head: Option<String>,
}

#[cfg(feature = "macos-bridge")]
mod git_hosting;
#[cfg(feature = "macos-bridge")]
pub(crate) mod repository_browser;
mod submodules;
mod worktrees;

mod git_lfs;

const GIT_INDEX: &str = "Git Index";
const EMPTY_TREE: &str = "Empty Tree";
const COMMIT_PARENT: &str = "Parent of ";
const WORKING_COPY: &str = "Working Copy";

fn git_command(root: &Path) -> Command {
    let mut command = Command::new("git");
    command
        .arg("--no-pager")
        .arg("--literal-pathspecs")
        .current_dir(root)
        .env("GIT_OPTIONAL_LOCKS", "0");
    command
}

fn git(root: &Path, args: &[&OsStr]) -> Result<Output, String> {
    let output = git_command(root)
        .args(args)
        .output()
        .map_err(|e| format!("Can't start Git. {e}"))?;
    if output.status.success() {
        Ok(output)
    } else {
        Err(String::from_utf8_lossy(&output.stderr).trim().to_owned())
    }
}

fn g(root: &Path, args: &[&str]) -> Result<Output, String> {
    git(
        root,
        &args.iter().copied().map(OsStr::new).collect::<Vec<_>>(),
    )
}

#[cfg(unix)]
fn git_path(bytes: &[u8]) -> PathBuf {
    use std::os::unix::ffi::OsStrExt;
    PathBuf::from(OsStr::from_bytes(bytes))
}

#[cfg(not(unix))]
fn git_path(bytes: &[u8]) -> PathBuf {
    PathBuf::from(String::from_utf8_lossy(bytes).into_owned())
}

impl Repository {
    pub(crate) fn root_at(folder: &Path) -> Result<PathBuf, String> {
        let raw_root = g(folder, &["rev-parse", "--show-toplevel"])?;
        Ok(git_path(
            raw_root
                .stdout
                .strip_suffix(b"\n")
                .unwrap_or(&raw_root.stdout),
        ))
    }

    #[cfg(feature = "macos-bridge")]
    pub(crate) fn metadata_roots(&self) -> Vec<PathBuf> {
        let mut checkouts = BTreeSet::from([self.root.as_path()]);
        checkouts.extend(worktrees::path_at(&self.resolved_a));
        checkouts.extend(self.resolved_b.as_deref().and_then(worktrees::path_at));
        let directories = checkouts
            .into_iter()
            .flat_map(|root| {
                ["--git-dir", "--git-common-dir"]
                    .into_iter()
                    .filter_map(move |flag| {
                        let output =
                            g(root, &["rev-parse", "--path-format=absolute", flag]).ok()?;
                        Some(git_path(
                            output.stdout.strip_suffix(b"\n").unwrap_or(&output.stdout),
                        ))
                    })
            })
            .collect::<BTreeSet<_>>();
        directories.into_iter().collect()
    }

    fn resolve(root: &Path, name: &str) -> Result<String, String> {
        let revision = format!("{}^{{commit}}", name.trim());
        let data = g(
            root,
            &["rev-parse", "--verify", "--end-of-options", &revision],
        )?;
        Ok(String::from_utf8_lossy(&data.stdout).trim().into())
    }

    fn empty_tree(root: &Path) -> Result<String, String> {
        let data = g(root, &["hash-object", "-t", "tree", "--stdin"])?;
        Ok(String::from_utf8_lossy(&data.stdout).trim().into())
    }

    fn endpoint(root: &Path, name: &str) -> Result<String, String> {
        let name = name.trim();
        if let Some(revision) = name.strip_prefix(COMMIT_PARENT) {
            let oid = Self::resolve(root, revision)?;
            let data = g(root, &["cat-file", "commit", &oid])?;
            let parent = data
                .stdout
                .split(|byte| *byte == b'\n')
                .take_while(|line| !line.is_empty())
                .find_map(|line| line.strip_prefix(b"parent "));
            return match parent {
                Some(parent) => Self::resolve(root, &String::from_utf8_lossy(parent)),
                None => Self::empty_tree(root),
            };
        }
        match name {
            GIT_INDEX | WORKING_COPY => Ok(name.into()),
            EMPTY_TREE => Self::empty_tree(root),
            name => Self::resolve(root, name).or_else(|error| {
                if Self::empty_tree(root).is_ok_and(|tree| name == tree) {
                    Ok(name.into())
                } else {
                    Err(error)
                }
            }),
        }
    }

    fn left_endpoint(root: &Path, a: &str) -> Result<String, String> {
        Self::endpoint(root, a).or_else(|error| {
            if a.trim() == "HEAD" && g(root, &["symbolic-ref", "--quiet", "HEAD"]).is_ok() {
                Self::empty_tree(root)
            } else {
                Err(error)
            }
        })
    }

    fn is_working_copy(name: &str) -> bool {
        name.is_empty()
            || name.eq_ignore_ascii_case("working tree")
            || name.eq_ignore_ascii_case(WORKING_COPY)
    }

    pub fn compare(folder: &Path, a: &str, b: &str) -> Result<Self, String> {
        let root = Self::root_at(folder)?;
        if worktrees::path_at(a).is_some() || worktrees::path_at(b).is_some() {
            return worktrees::compare(root, a, b);
        }
        let resolved_a = Self::left_endpoint(&root, a)?;
        let b = b.trim();
        let resolved_b = if Self::is_working_copy(b) {
            None
        } else {
            Some(Self::endpoint(&root, b)?)
        };
        let left_is_working_copy = resolved_a == WORKING_COPY;
        let working_tree_head = if left_is_working_copy
            || resolved_a == GIT_INDEX
            || matches!(resolved_b.as_deref(), None | Some(GIT_INDEX))
        {
            Self::resolve(&root, "HEAD").ok()
        } else {
            None
        };
        let mut args = vec![
            "diff",
            "--no-ext-diff",
            "--no-textconv",
            "--raw",
            "--no-abbrev",
            "--ignore-submodules=none",
            "-z",
            "-M",
        ];
        match (resolved_a.as_str(), resolved_b.as_deref()) {
            (GIT_INDEX, Some(GIT_INDEX)) | (WORKING_COPY, None) => {
                return Ok(Self {
                    root,
                    rows: Vec::new(),
                    resolved_a,
                    resolved_b,
                    working_tree_head,
                });
            }
            (WORKING_COPY, Some(GIT_INDEX)) => args.push("-R"),
            (WORKING_COPY, Some(b)) => args.extend(["-R", b]),
            (GIT_INDEX, Some(b)) => args.extend(["--cached", "-R", b]),
            (GIT_INDEX, None) => {}
            (a, Some(GIT_INDEX)) => args.extend(["--cached", a]),
            (a, Some(b)) => args.extend([a, b]),
            (a, None) => args.push(a),
        }
        args.push("--");
        let data = g(&root, &args)?;
        let mut fields = data.stdout.split(|byte| *byte == 0);
        let mut rows = Vec::new();
        while let Some(header) = fields.next().filter(|x| !x.is_empty()) {
            let mut columns = header
                .strip_prefix(b":")
                .unwrap_or(header)
                .split(|byte| *byte == b' ');
            let (Some(mode_a), Some(mode_b), Some(oid_a), Some(oid_b), Some(status)) = (
                columns.next(),
                columns.next(),
                columns.next(),
                columns.next(),
                columns.next(),
            ) else {
                return Err("Git returned an incomplete change entry.".into());
            };
            let Some(name) = fields.next() else { break };
            let name = git_path(name);
            let (a, b, kind) = match status[0] {
                b'A' => (None, Some(name), Kind::Added),
                b'D' => (Some(name), None, Kind::Removed),
                b'R' | b'C' => {
                    let Some(dest) = fields.next() else { break };
                    (Some(name), Some(git_path(dest)), Kind::Modified)
                }
                _ => (Some(name.clone()), Some(name), Kind::Modified),
            };
            let submodule = if mode_a == b"160000" || mode_b == b"160000" {
                let side = |path: Option<&Path>, mode: &[u8], oid: &[u8], live| {
                    path.filter(|_| mode == b"160000")
                        .map(|path| submodules::revision(&root, path, oid, live))
                };
                submodules::change(
                    side(a.as_deref(), mode_a, oid_a, left_is_working_copy),
                    side(b.as_deref(), mode_b, oid_b, resolved_b.is_none()),
                )
            } else {
                None
            };
            rows.push(GitRow {
                a,
                b,
                kind,
                submodule,
            });
        }
        if left_is_working_copy || resolved_b.is_none() {
            let untracked = g(&root, &["ls-files", "--others", "--exclude-standard", "-z"])?;
            for item in untracked
                .stdout
                .split(|x| *x == 0)
                .filter(|x| !x.is_empty())
            {
                let path = git_path(item);
                let (a, b, kind) = if left_is_working_copy {
                    (Some(path), None, Kind::Removed)
                } else {
                    (None, Some(path), Kind::Added)
                };
                rows.push(GitRow {
                    a,
                    b,
                    kind,
                    submodule: None,
                });
            }
        }
        rows.sort_by(|a, b| a.path().cmp(b.path()));
        Ok(Self {
            root,
            rows,
            resolved_a,
            resolved_b,
            working_tree_head,
        })
    }

    #[cfg(feature = "macos-bridge")]
    pub(crate) fn compare_file(
        folder: &Path,
        a: &str,
        b: &str,
        path: &Path,
    ) -> Result<Self, String> {
        let mut repo = Self::compare(folder, a, b)?;
        repo.rows
            .retain(|row| row.a.as_deref() == Some(path) || row.b.as_deref() == Some(path));
        if !repo.rows.is_empty() {
            return Ok(repo);
        }

        let left = &repo.resolved_a;
        let right = repo.resolved_b.as_deref().unwrap_or(WORKING_COPY);
        let mut a = repo.contains_blob(left, path);
        let mut b = repo.contains_blob(right, path);
        let lookup = |revision| {
            let live = repo.checkout_path(revision);
            submodules::at_revision(live.unwrap_or(&repo.root), revision, path, live.is_some())
        };
        let submodule_a = (!a).then(|| lookup(left)).flatten();
        let submodule_b = (!b).then(|| lookup(right)).flatten();
        a |= submodule_a.is_some();
        b |= submodule_b.is_some();
        let kind = match (a, b) {
            (true, true) => Kind::Same,
            (true, false) => Kind::Removed,
            (false, true) => Kind::Added,
            (false, false) => return Err("The file is absent from both revisions.".into()),
        };
        repo.rows.push(GitRow {
            a: a.then(|| path.to_owned()),
            b: b.then(|| path.to_owned()),
            kind,
            submodule: submodules::change(submodule_a, submodule_b),
        });
        Ok(repo)
    }

    #[cfg(feature = "macos-bridge")]
    fn contains_blob(&self, oid: &str, path: &Path) -> bool {
        if let Some(checkout) = self.checkout_path(oid) {
            return worktrees::working_path(checkout, path).is_ok_and(|entry| entry.is_some());
        }
        git(
            &self.root,
            &[
                OsStr::new("cat-file"),
                OsStr::new("-t"),
                &Self::blob_name(oid, path),
            ],
        )
        .is_ok_and(|output| output.stdout == b"blob\n")
    }

    fn blob_name(oid: &str, path: &Path) -> std::ffi::OsString {
        let mut name = if oid == GIT_INDEX {
            std::ffi::OsString::from(":0:")
        } else {
            std::ffi::OsString::from(format!("{oid}:"))
        };
        name.push(path);
        name
    }

    fn blob(&self, oid: &str, path: &Path) -> Result<Source, String> {
        let name = Self::blob_name(oid, path);
        let data = match git(
            &self.root,
            &[OsStr::new("cat-file"), OsStr::new("blob"), &name],
        ) {
            Ok(data) => data,
            Err(error) => {
                return submodules::at_revision(&self.root, oid, path, false)
                    .map(|(revision, _)| revision.source(path))
                    .ok_or(error);
            }
        };
        let mut value = Source::from_bytes(
            display_name(path),
            git_lfs::hydrate(&self.root, data.stdout),
        )?;
        let label = if oid == GIT_INDEX {
            oid
        } else {
            &oid[..oid.len().min(8)]
        };
        value.name = format!("{} @ {label}", value.name);
        Ok(value)
    }

    pub fn pair(&self, row: &GitRow) -> Result<[Source; 2], String> {
        let gitlink_source = |side: Option<&submodules::SubmoduleRevision>,
                              path: &Path,
                              endpoint: &str| {
            match side {
                Some(revision) => Ok(revision.source(path)),
                None => self.git_source(endpoint, path),
            }
        };
        let a = row
            .a
            .as_deref()
            .map(|p| {
                gitlink_source(
                    row.submodule.as_ref().and_then(|link| link.a.as_ref()),
                    p,
                    &self.resolved_a,
                )
            })
            .transpose()?;
        let b = row
            .b
            .as_deref()
            .map(|p| {
                gitlink_source(
                    row.submodule.as_ref().and_then(|link| link.b.as_ref()),
                    p,
                    self.resolved_b.as_deref().unwrap_or(WORKING_COPY),
                )
            })
            .transpose()?;
        Ok(missing_image_peers(a, b, || {
            Source::text(format!("{} (missing)", display_name(row.path())), "")
        }))
    }

    fn git_source(&self, oid: &str, path: &Path) -> Result<Source, String> {
        let Some(checkout) = self.checkout_path(oid) else {
            return self.blob(oid, path);
        };
        let (local, symlink) = worktrees::working_path(checkout, path)?
            .ok_or_else(|| format!("Can't find {} in this working copy.", path.display()))?;
        let mut source = if symlink {
            let target = fs::read_link(&local).map_err(|e| e.to_string())?;
            Source::text(display_name(path), target.to_string_lossy())
        } else {
            let bytes = fs::read(&local)
                .map_err(|error| format!("Can't read {}. {error}", local.display()))?;
            let mut value =
                Source::from_bytes(display_name(path), git_lfs::hydrate(checkout, bytes))?;
            value.path = Some(local);
            value
        };
        if checkout != self.root || self.has_linked_endpoint() {
            source.name = format!("{} @ {}", source.name, display_name(checkout));
        }
        Ok(source)
    }

    fn checkout_path<'a>(&'a self, endpoint: &'a str) -> Option<&'a Path> {
        if endpoint == WORKING_COPY {
            Some(&self.root)
        } else {
            worktrees::path_at(endpoint)
        }
    }

    fn has_linked_endpoint(&self) -> bool {
        worktrees::path_at(&self.resolved_a).is_some()
            || self
                .resolved_b
                .as_deref()
                .and_then(worktrees::path_at)
                .is_some()
    }

    pub fn history(&self, row: &GitRow, limit: usize) -> Result<Vec<Commit>, String> {
        self.search_history(row, limit, None)
    }

    pub fn search_history(
        &self,
        row: &GitRow,
        limit: usize,
        query: Option<&str>,
    ) -> Result<Vec<Commit>, String> {
        if limit == 0 {
            return Ok(Vec::new());
        }
        let query = query
            .map(str::trim)
            .filter(|query| !query.is_empty())
            .map(str::to_lowercase);
        let end = match self.resolved_b.as_ref() {
            Some(commit) if commit != GIT_INDEX && worktrees::path_at(commit).is_none() => {
                Some(commit).zip(row.b.as_ref().or(row.a.as_ref()))
            }
            _ => self.working_tree_head.as_ref().zip(row.b.as_ref()),
        };
        if let Some((endpoint, path)) = end {
            let (history, has_history) =
                self.history_at(path, endpoint, limit, query.as_deref())?;
            if has_history || row.a.is_none() {
                return Ok(history);
            }
        }
        let a_head;
        let a = if self.has_linked_endpoint()
            && (self.resolved_a == GIT_INDEX || self.checkout_path(&self.resolved_a).is_some())
        {
            let checkout = self.checkout_path(&self.resolved_a).unwrap_or(&self.root);
            a_head = Self::resolve(checkout, "HEAD").ok();
            a_head.as_deref()
        } else if matches!(self.resolved_a.as_str(), GIT_INDEX | WORKING_COPY) {
            self.working_tree_head.as_deref()
        } else {
            Some(self.resolved_a.as_str())
        };
        match a.zip(row.a.as_deref()) {
            Some((commit, path)) => self
                .history_at(path, commit, limit, query.as_deref())
                .map(|(history, _)| history),
            None => Ok(Vec::new()),
        }
    }

    fn history_at(
        &self,
        start: &Path,
        endpoint: &str,
        limit: usize,
        query: Option<&str>,
    ) -> Result<(Vec<Commit>, bool), String> {
        let count = format!("-{limit}");
        let mut path = start.to_path_buf();
        let mut args = vec![OsStr::new("log")];
        if query.is_none() {
            args.push(OsStr::new(&count));
        }
        args.extend([
            OsStr::new("--follow"),
            OsStr::new("--name-status"),
            OsStr::new("--encoding=UTF-8"),
            OsStr::new("-z"),
            OsStr::new("-M"),
            OsStr::new("--format=%x00hdiff-commit%x00%H%x00%as%x00%s%x00%aN%x00%aE%x00%b%x00"),
            OsStr::new(endpoint),
            OsStr::new("--"),
            path.as_os_str(),
        ]);
        let result = git(&self.root, &args)?;
        let mut fields = result.stdout.split(|x| *x == 0).peekable();
        let mut commits = Vec::new();
        let mut has_history = false;
        while let Some(field) = fields.next() {
            if field != b"hdiff-commit" {
                continue;
            }
            let (Some(id), Some(date), Some(subject), Some(author), Some(email), Some(body)) = (
                fields.next(),
                fields.next(),
                fields.next(),
                fields.next(),
                fields.next(),
                fields.next(),
            ) else {
                return Err("Git returned an incomplete history entry.".into());
            };
            has_history = true;
            let mut commit_path = Some(path.clone());
            while let Some(status) = fields.peek() {
                if status.is_empty() {
                    fields.next();
                    continue;
                }
                if *status == b"hdiff-commit" {
                    break;
                }
                let status = fields.next().unwrap().trim_ascii_start();
                let Some(name) = fields.next() else {
                    return Err("Git returned an incomplete history change.".into());
                };
                let name = git_path(name);
                match status.first() {
                    Some(b'R' | b'C') => {
                        let Some(destination) = fields.next() else {
                            return Err("Git returned an incomplete rename.".into());
                        };
                        let destination = git_path(destination);
                        if path == destination {
                            commit_path = Some(destination);
                            path = name;
                        }
                    }
                    Some(b'D') if name == path => commit_path = None,
                    _ => {}
                }
            }
            let commit = Commit {
                id: String::from_utf8_lossy(id).into_owned(),
                date: String::from_utf8_lossy(date).into_owned(),
                subject: String::from_utf8_lossy(subject).into_owned(),
                author: String::from_utf8_lossy(author).into_owned(),
                email: String::from_utf8_lossy(email).into_owned(),
                body: String::from_utf8_lossy(body).trim_end().to_owned(),
                path: commit_path,
            };
            if query.is_none_or(|query| {
                [
                    &commit.id,
                    &commit.date,
                    &commit.subject,
                    &commit.author,
                    &commit.email,
                    &commit.body,
                ]
                .iter()
                .any(|value| value.to_lowercase().contains(query))
                    || commit
                        .path
                        .as_deref()
                        .unwrap_or(&path)
                        .to_string_lossy()
                        .to_lowercase()
                        .contains(query)
                    || path.to_string_lossy().to_lowercase().contains(query)
            }) {
                commits.push(commit);
                if commits.len() >= limit {
                    break;
                }
            }
        }
        Ok((commits, has_history))
    }

    pub fn historical_pair(&self, a: &Commit, b: &Commit) -> Result<[Source; 2], String> {
        let read = |commit: &Commit| {
            commit
                .path
                .as_deref()
                .map(|path| self.blob(&commit.id, path))
                .transpose()
        };
        let empty = || {
            Source::text(
                format!(
                    "{} (missing)",
                    a.path
                        .as_deref()
                        .or(b.path.as_deref())
                        .map(display_name)
                        .unwrap_or_default()
                ),
                "",
            )
        };
        Ok(missing_image_peers(read(a)?, read(b)?, empty))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sandbox() -> tempfile::TempDir {
        let target = Path::new(env!("CARGO_MANIFEST_DIR")).join("target");
        fs::create_dir_all(&target).unwrap();
        tempfile::tempdir_in(target).unwrap()
    }

    #[test]
    fn git_working_copy_and_index_compare_their_own_file_contents() {
        let temp = sandbox();
        let root = temp.path();
        let path = root.join("sample.txt");
        g(root, &["init", "-q"]).unwrap();
        fs::write(&path, "initial\n").unwrap();
        g(root, &["add", "sample.txt"]).unwrap();
        let unborn = Repository::compare(root, "HEAD", GIT_INDEX).unwrap();
        assert_eq!(unborn.rows[0].kind, Kind::Added);
        assert_eq!(
            unborn.pair(&unborn.rows[0]).unwrap()[1].as_text(),
            Some("initial\n")
        );
        g(
            root,
            &[
                "-c",
                "user.name=Test",
                "-c",
                "user.email=test@example.invalid",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-qm",
                "initial",
            ],
        )
        .unwrap();
        let initial = Repository::compare(root, "Parent of HEAD", "HEAD").unwrap();
        assert_eq!(initial.rows[0].kind, Kind::Added);
        assert_eq!(
            initial.pair(&initial.rows[0]).unwrap()[0].as_text(),
            Some("")
        );

        fs::write(&path, "staged\n").unwrap();
        g(root, &["add", "sample.txt"]).unwrap();
        fs::write(&path, "working copy\n").unwrap();
        fs::write(root.join("untracked.txt"), "untracked\n").unwrap();
        let staged = Repository::compare(root, "HEAD", GIT_INDEX).unwrap();
        assert_eq!(staged.rows.len(), 1);
        let [a, b] = staged.pair(&staged.rows[0]).unwrap();
        assert_eq!(
            (a.as_text(), b.as_text()),
            (Some("initial\n"), Some("staged\n"))
        );
        assert_eq!(
            staged.history(&staged.rows[0], 10).unwrap()[0].subject,
            "initial"
        );
        let worktree = Repository::compare(root, GIT_INDEX, "").unwrap();
        assert_eq!(worktree.rows.len(), 2);
        let [a, b] = worktree.pair(&worktree.rows[0]).unwrap();
        assert_eq!(
            (a.as_text(), b.as_text()),
            (Some("staged\n"), Some("working copy\n"))
        );
        let inverse = Repository::compare(root, WORKING_COPY, GIT_INDEX).unwrap();
        assert_eq!(inverse.rows.len(), 2);
        assert_eq!(inverse.rows[1].kind, Kind::Removed);
        let [a, b] = inverse.pair(&inverse.rows[0]).unwrap();
        assert_eq!(
            (a.as_text(), b.as_text()),
            (Some("working copy\n"), Some("staged\n"))
        );
        let undo_initial = Repository::compare(root, "HEAD", &initial.resolved_a).unwrap();
        assert_eq!(undo_initial.rows[0].kind, Kind::Removed);

        #[cfg(feature = "macos-bridge")]
        {
            let repo =
                Repository::compare_file(root, "HEAD", "HEAD", Path::new("sample.txt")).unwrap();
            assert_eq!(repo.rows[0].kind, Kind::Same);
            assert_eq!(
                repo.history(&repo.rows[0], 10).unwrap()[0].subject,
                "initial"
            );
        }
    }

    #[test]
    fn git_history_reads_the_path_at_each_revision_across_rename_and_deletion() {
        let t = sandbox();
        let p = t.path();
        g(p, &["init", "-q"]).unwrap();
        let commit = |name| {
            g(
                p,
                &[
                    "-c",
                    "commit.gpgsign=false",
                    "-c",
                    "user.name=Test",
                    "-c",
                    "user.email=test@example.invalid",
                    "commit",
                    "-qm",
                    name,
                ],
            )
            .unwrap()
        };
        fs::write(p.join("before rename.txt"), "alpha\nbeta\ngamma\n").unwrap();
        g(p, &["add", "before rename.txt"]).unwrap();
        commit("create");
        g(p, &["mv", "before rename.txt", "after rename.txt"]).unwrap();
        commit("rename");
        g(p, &["rm", "after rename.txt"]).unwrap();
        commit("delete");

        let repo = Repository::compare(p, "HEAD~1", "HEAD").unwrap();
        let history = repo.history(&repo.rows[0], 50).unwrap();
        assert_eq!(
            history
                .iter()
                .map(|c| (c.subject.as_str(), c.path.as_deref()))
                .collect::<Vec<_>>(),
            [
                ("delete", None),
                ("rename", Some(Path::new("after rename.txt"))),
                ("create", Some(Path::new("before rename.txt"))),
            ]
        );
        let [old, renamed] = repo.historical_pair(&history[2], &history[1]).unwrap();
        assert!(old.name.starts_with("before rename.txt @"));
        assert!(renamed.name.starts_with("after rename.txt @"));
        assert_eq!(old.as_text(), renamed.as_text());
        let [_, removed] = repo.historical_pair(&history[1], &history[0]).unwrap();
        assert_eq!(removed.as_text(), Some(""));
    }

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

    #[test]
    fn git_compares_commits_and_history_with_a_nonempty_worktree() {
        let t = sandbox();
        let p = t.path();
        g(p, &["init", "-q"]).unwrap();
        g(p, &["config", "user.name", "hdiff test"]).unwrap();
        g(p, &["config", "user.email", "test@example.invalid"]).unwrap();
        fs::write(p.join("a spaced file.txt"), "first\n").unwrap();
        g(p, &["add", "--", "a spaced file.txt"]).unwrap();
        g(p, &["-c", "commit.gpgsign=false", "commit", "-qm", "first"]).unwrap();
        fs::write(p.join("a spaced file.txt"), "second\n").unwrap();
        g(
            p,
            &["-c", "commit.gpgsign=false", "commit", "-qam", "second"],
        )
        .unwrap();
        fs::write(p.join("a spaced file.txt"), "third\n").unwrap();
        fs::write(p.join("untracked.txt"), "new\n").unwrap();
        let worktree = Repository::compare(p, "HEAD", "").unwrap();
        assert_eq!(worktree.rows.len(), 2);
        let [a, b] = worktree.pair(&worktree.rows[0]).unwrap();
        assert_eq!(
            (a.as_text(), b.as_text()),
            (Some("second\n"), Some("third\n"))
        );
        let commits = worktree.history(&worktree.rows[0], 50).unwrap();
        assert_eq!(
            commits
                .iter()
                .map(|c| c.subject.as_str())
                .collect::<Vec<_>>(),
            ["second", "first"]
        );
        let [a, b] = worktree.historical_pair(&commits[1], &commits[0]).unwrap();
        assert_eq!(
            (a.as_text(), b.as_text()),
            (Some("first\n"), Some("second\n"))
        );
        let refs = Repository::compare(p, "HEAD~1", "HEAD").unwrap();
        assert_eq!(refs.rows.len(), 1);
        assert_eq!(refs.rows[0].kind, Kind::Modified);
    }
}

#[cfg(feature = "macos-bridge")]
impl Repository {
    pub(crate) fn from_snapshot(
        root: PathBuf,
        resolved_a: String,
        resolved_b: Option<String>,
        working_tree_head: Option<String>,
    ) -> Self {
        Self {
            root,
            rows: Vec::new(),
            resolved_a,
            resolved_b,
            working_tree_head,
        }
    }

    pub(crate) fn working_tree_head(&self) -> Option<&str> {
        self.working_tree_head.as_deref()
    }
}

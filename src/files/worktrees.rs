use std::{
    collections::{BTreeMap, BTreeSet},
    ffi::OsStr,
    fs,
    io::ErrorKind,
    path::{Component, Path, PathBuf},
};

use super::{
    GIT_INDEX, GitRow, Kind, Repository, WORKING_COPY, equal_files, g, git, git_command, git_path,
    submodules,
};

const ENDPOINT_PREFIX: &str = "Working Copy at [";

#[cfg(feature = "macos-bridge")]
#[derive(serde::Serialize)]
pub(super) struct LinkedWorktree {
    pub(super) root: PathBuf,
    pub(super) head: Option<String>,
    pub(super) branch: Option<String>,
    pub(super) available: bool,
}

pub(super) fn path_at(endpoint: &str) -> Option<&Path> {
    endpoint
        .trim()
        .strip_prefix(ENDPOINT_PREFIX)?
        .strip_suffix(']')
        .map(Path::new)
}

pub(super) fn available_worktree(root: &Path, path: &Path) -> Result<(), String> {
    let error = || {
        format!(
            "The worktree at {} is unavailable in this repository.",
            path.display()
        )
    };
    let shared_directory = |checkout| {
        let output = g(
            checkout,
            &["rev-parse", "--path-format=absolute", "--git-common-dir"],
        )?;
        let directory = git_path(output.stdout.strip_suffix(b"\n").unwrap_or(&output.stdout));
        fs::canonicalize(directory).map_err(|error| error.to_string())
    };
    if !path.is_absolute()
        || !path.is_dir()
        || Repository::root_at(path).ok().as_deref() != Some(path)
    {
        return Err(error());
    }
    if shared_directory(root)? != shared_directory(path)? {
        return Err(error());
    }
    Ok(())
}

#[cfg(feature = "macos-bridge")]
pub(super) fn list(root: &Path) -> Result<Vec<LinkedWorktree>, String> {
    let output = g(root, &["worktree", "list", "--porcelain", "-z"])?;
    let mut fields = output.stdout.split(|byte| *byte == 0);
    let mut worktrees = Vec::new();
    while let Some(path) = fields
        .next()
        .and_then(|field| field.strip_prefix(b"worktree "))
    {
        let root = git_path(path);
        let mut head = None;
        let mut branch = None;
        let mut bare = false;
        let mut prunable = false;
        for field in fields.by_ref().take_while(|field| !field.is_empty()) {
            let (name, value) = field.split_at(
                field
                    .iter()
                    .position(|byte| *byte == b' ')
                    .unwrap_or(field.len()),
            );
            let value = value.strip_prefix(b" ").unwrap_or_default();
            match name {
                b"HEAD" if value.iter().any(|byte| *byte != b'0') => {
                    head = Some(String::from_utf8_lossy(value).into_owned())
                }
                b"branch" => {
                    branch = Some(
                        String::from_utf8_lossy(
                            value.strip_prefix(b"refs/heads/").unwrap_or(value),
                        )
                        .into_owned(),
                    )
                }
                b"bare" => bare = true,
                b"prunable" => prunable = true,
                _ => {}
            }
        }
        if !bare && root.to_str().is_some() {
            let available = !prunable && root.is_dir();
            worktrees.push(LinkedWorktree {
                root,
                head,
                branch,
                available,
            });
        }
    }
    Ok(worktrees)
}

fn worktree_revision(checkout: &Path) -> Option<String> {
    Repository::resolve(checkout, "HEAD").ok()
}

pub(super) fn compare(root: PathBuf, a: &str, b: &str) -> Result<Repository, String> {
    let a = a.trim();
    let b = b.trim();
    let linked_a = path_at(a);
    let linked_b = path_at(b);
    for checkout in [linked_a, linked_b].into_iter().flatten() {
        available_worktree(&root, checkout)?;
    }
    let left = linked_a.map(Checkout::Working).or(match a {
        WORKING_COPY => Some(Checkout::Working(&root)),
        GIT_INDEX => Some(Checkout::Index(&root)),
        _ => None,
    });
    let right = linked_b
        .map(Checkout::Working)
        .or(if Repository::is_working_copy(b) {
            Some(Checkout::Working(&root))
        } else if b == GIT_INDEX {
            Some(Checkout::Index(&root))
        } else {
            None
        });

    if let (Some(left), Some(right)) = (left, right) {
        let rows = compare_checkouts(left, right)?;
        let working_tree_head = worktree_revision(right.root());
        return Ok(Repository {
            root,
            rows,
            resolved_a: a.into(),
            resolved_b: (!Repository::is_working_copy(b)).then(|| b.into()),
            working_tree_head,
        });
    }

    // Resolve a ref such as HEAD in the requesting checkout before moving Git's
    // working directory to the checkout whose live files are being reviewed.
    if let Some(checkout) = linked_a {
        let revision = Repository::endpoint(&root, b)?;
        let comparison = Repository::compare(checkout, WORKING_COPY, &revision)?;
        return Ok(Repository {
            root,
            resolved_a: a.into(),
            ..comparison
        });
    }
    let checkout = linked_b.ok_or("Choose a linked worktree to compare.")?;
    let revision = Repository::left_endpoint(&root, a)?;
    let comparison = Repository::compare(checkout, &revision, "")?;
    Ok(Repository {
        root,
        resolved_b: Some(b.into()),
        ..comparison
    })
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Checkout<'a> {
    Working(&'a Path),
    Index(&'a Path),
}

impl<'a> Checkout<'a> {
    fn root(self) -> &'a Path {
        match self {
            Self::Working(root) | Self::Index(root) => root,
        }
    }
}

fn named_paths(root: &Path, args: &[&str]) -> Result<BTreeSet<PathBuf>, String> {
    let output = g(root, args)?;
    Ok(output
        .stdout
        .split(|byte| *byte == 0)
        .filter(|field| !field.is_empty())
        .map(git_path)
        .collect())
}

enum Entry {
    File { path: PathBuf, mode: u32, len: u64 },
    Index { oid: String, mode: u32 },
    Gitlink(submodules::LocatedRevision),
}

impl Entry {
    fn mode(&self) -> u32 {
        match self {
            Self::File { mode, .. } | Self::Index { mode, .. } => *mode,
            Self::Gitlink(_) => 0o160000,
        }
    }

    fn gitlink(&self) -> Option<submodules::LocatedRevision> {
        match self {
            Self::Gitlink(revision) => Some(revision.clone()),
            _ => None,
        }
    }

    fn same_contents(&self, other: &Self, root: &Path) -> Result<bool, String> {
        if self.mode() != other.mode() {
            return Ok(false);
        }
        match (self, other) {
            (
                Self::File {
                    path: a,
                    mode: 0o120000,
                    ..
                },
                Self::File { path: b, .. },
            ) => Ok(fs::read_link(a).map_err(|e| e.to_string())?
                == fs::read_link(b).map_err(|e| e.to_string())?),
            (
                Self::File {
                    path: a,
                    len: len_a,
                    ..
                },
                Self::File {
                    path: b,
                    len: len_b,
                    ..
                },
            ) => {
                if len_a != len_b {
                    return Ok(false);
                }
                equal_files(a, b).map_err(|error| error.to_string())
            }
            (
                Self::Index {
                    oid,
                    mode: 0o120000,
                },
                Self::File { path, .. },
            )
            | (
                Self::File { path, .. },
                Self::Index {
                    oid,
                    mode: 0o120000,
                },
            ) => {
                let blob = g(root, &["cat-file", "blob", oid])?;
                let target = fs::read_link(path).map_err(|error| error.to_string())?;
                Ok(blob.stdout == target.as_os_str().as_encoded_bytes())
            }
            (Self::Index { oid, .. }, Self::File { path, .. })
            | (Self::File { path, .. }, Self::Index { oid, .. }) => {
                Ok(hash_file(root, path)? == oid.as_bytes())
            }
            (Self::Index { oid: a, .. }, Self::Index { oid: b, .. }) => Ok(a == b),
            (Self::Gitlink((a, _)), Self::Gitlink((b, _))) => {
                Ok(a.commit == b.commit && !a.dirty && !b.dirty)
            }
            (Self::Gitlink(_), _) | (_, Self::Gitlink(_)) => Ok(false),
        }
    }
}

fn hash_file(root: &Path, path: &Path) -> Result<Vec<u8>, String> {
    let output = git(
        root,
        &[
            OsStr::new("hash-object"),
            OsStr::new("--no-filters"),
            OsStr::new("--"),
            path.as_os_str(),
        ],
    )?;
    Ok(output.stdout.trim_ascii_end().to_vec())
}

fn working_file(root: &Path, path: &Path) -> Result<Option<Entry>, String> {
    let Some(parent) = path.parent() else {
        return Ok(None);
    };
    let mut local = root.to_path_buf();
    for component in parent.components() {
        let Component::Normal(component) = component else {
            return Ok(None);
        };
        local.push(component);
        match fs::symlink_metadata(&local) {
            Ok(metadata) if metadata.is_dir() => {}
            Ok(_) => return Ok(None),
            Err(error) if error.kind() == ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(format!("Can't read {}. {error}", local.display())),
        }
    }
    let Some(filename) = path.file_name() else {
        return Ok(None);
    };
    local.push(filename);
    match fs::symlink_metadata(&local) {
        Ok(metadata) if metadata.is_symlink() => Ok(Some(Entry::File {
            path: local,
            mode: 0o120000,
            len: metadata.len(),
        })),
        Ok(metadata) if metadata.is_file() => Ok(Some(Entry::File {
            path: local,
            mode: file_mode(&metadata),
            len: metadata.len(),
        })),
        Ok(_) => Ok(None),
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(None),
        Err(error) => Err(format!("Can't read {}. {error}", local.display())),
    }
}

pub(super) fn working_path(root: &Path, path: &Path) -> Result<Option<(PathBuf, bool)>, String> {
    Ok(match working_file(root, path)? {
        Some(Entry::File { path, mode, .. }) => Some((path, mode == 0o120000)),
        _ => None,
    })
}

fn file_mode(_metadata: &fs::Metadata) -> u32 {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if _metadata.permissions().mode() & 0o100 != 0 {
            return 0o100755;
        }
    }
    0o100644
}

fn index_entries(root: &Path) -> Result<BTreeMap<PathBuf, Entry>, String> {
    let output = g(root, &["ls-files", "--stage", "-z"])?;
    let mut index = BTreeMap::new();
    for entry in output
        .stdout
        .split(|byte| *byte == 0)
        .filter(|entry| !entry.is_empty())
    {
        let split = entry
            .iter()
            .position(|byte| *byte == b'\t')
            .ok_or("Git returned an invalid index entry.")?;
        let mut header = entry[..split].split(|byte| *byte == b' ');
        let (Some(mode), Some(oid), Some(b"0")) = (header.next(), header.next(), header.next())
        else {
            continue;
        };
        let mode = match mode {
            b"100644" => 0o100644,
            b"100755" => 0o100755,
            b"120000" => 0o120000,
            b"160000" => 0o160000,
            _ => continue,
        };
        index.insert(
            git_path(&entry[split + 1..]),
            Entry::Index {
                oid: String::from_utf8_lossy(oid).into_owned(),
                mode,
            },
        );
    }
    Ok(index)
}

struct CheckoutSnapshot<'a> {
    checkout: Checkout<'a>,
    head: String,
    changed_paths: BTreeSet<PathBuf>,
    indexed: BTreeMap<PathBuf, Entry>,
    untracked: BTreeSet<PathBuf>,
}

impl<'a> CheckoutSnapshot<'a> {
    fn read(checkout: Checkout<'a>) -> Result<Self, String> {
        let root = checkout.root();
        let head = worktree_revision(root).map_or_else(|| Repository::empty_tree(root), Ok)?;
        let mut args = vec![
            "diff",
            "--no-ext-diff",
            "--no-textconv",
            "--ignore-submodules=none",
            "--name-only",
            "--no-renames",
            "-z",
        ];
        if matches!(checkout, Checkout::Index(_)) {
            args.push("--cached");
        }
        args.extend([head.as_str(), "--"]);
        let changed_paths = named_paths(root, &args)?;
        let untracked = match checkout {
            Checkout::Working(_) => {
                named_paths(root, &["ls-files", "--others", "--exclude-standard", "-z"])?
            }
            Checkout::Index(_) => BTreeSet::new(),
        };
        Ok(Self {
            checkout,
            head,
            changed_paths,
            indexed: index_entries(root)?,
            untracked,
        })
    }

    fn entry(&mut self, path: &Path) -> Result<Option<Entry>, String> {
        let indexed = self.indexed.remove(path);
        if let Some(Entry::Index {
            oid,
            mode: 0o160000,
        }) = &indexed
        {
            let live = matches!(self.checkout, Checkout::Working(_));
            return Ok(Some(Entry::Gitlink(submodules::revision(
                self.checkout.root(),
                path,
                oid.as_bytes(),
                live,
            ))));
        }
        match self.checkout {
            Checkout::Index(_) => Ok(indexed),
            Checkout::Working(root) if indexed.is_some() || self.untracked.contains(path) => {
                working_file(root, path)
            }
            Checkout::Working(_) => Ok(None),
        }
    }
}

fn compare_checkouts(left: Checkout<'_>, right: Checkout<'_>) -> Result<Vec<GitRow>, String> {
    if left == right {
        return Ok(Vec::new());
    }
    let mut left = CheckoutSnapshot::read(left)?;
    let mut right = CheckoutSnapshot::read(right)?;
    let root = left.checkout.root();
    let committed = Repository::compare(root, &left.head, &right.head)?;
    let mut paths: BTreeSet<_> = committed
        .rows
        .iter()
        .flat_map(|row| [&row.a, &row.b])
        .flatten()
        .cloned()
        .collect();
    paths.append(&mut left.changed_paths);
    paths.append(&mut right.changed_paths);
    paths.extend(left.untracked.iter().chain(right.untracked.iter()).cloned());
    let mut rows = Vec::new();
    let mut removed = BTreeMap::new();
    let mut added = BTreeMap::new();
    for path in paths {
        let a = left.entry(&path)?;
        let b = right.entry(&path)?;
        let kind = match (&a, &b) {
            (Some(a), Some(b)) if a.same_contents(b, root)? => continue,
            (Some(_), Some(_)) => Kind::Modified,
            (Some(_), None) => Kind::Removed,
            (None, Some(_)) => Kind::Added,
            (None, None) => continue,
        };
        let submodule = submodules::change(
            a.as_ref().and_then(Entry::gitlink),
            b.as_ref().and_then(Entry::gitlink),
        );
        rows.push(GitRow {
            a: a.is_some().then(|| path.clone()),
            b: b.is_some().then(|| path.clone()),
            kind,
            submodule,
        });
        match (a, b) {
            (Some(a @ Entry::File { .. }), None) => {
                removed.insert(path, (rows.len() - 1, a));
            }
            (None, Some(b @ Entry::File { .. })) => {
                added.insert(path, (rows.len() - 1, b));
            }
            _ => {}
        }
    }
    let mut drop_rows = BTreeSet::new();
    for row in committed.rows {
        if let (Some(a), Some(b)) = (row.a, row.b)
            && a != b
            && removed.contains_key(&a)
            && added.contains_key(&b)
        {
            let old = removed.remove(&a).unwrap().0;
            let new = added.remove(&b).unwrap().0;
            rows[new].a = Some(a);
            rows[new].kind = Kind::Modified;
            drop_rows.insert(old);
        }
    }
    let exact = exact_renames(root, &removed, &added)?;
    let exact_targets: BTreeSet<_> = exact.iter().map(|&(_, b)| b).collect();
    for (old, new) in exact {
        rows[new].a = rows[old].a.take();
        rows[new].kind = Kind::Modified;
        drop_rows.insert(old);
    }
    removed.retain(|_, (position, _)| !drop_rows.contains(position));
    added.retain(|_, (position, _)| !exact_targets.contains(position));
    // Similarity is a best-effort hint. An unavailable snapshot still gives a usable add/remove pair.
    for (old, new) in edited_renames(&removed, &added).unwrap_or_default() {
        rows[new].a = rows[old].a.take();
        rows[new].kind = Kind::Modified;
        drop_rows.insert(old);
    }
    Ok(rows
        .into_iter()
        .enumerate()
        .filter_map(|(index, row)| (!drop_rows.contains(&index)).then_some(row))
        .collect())
}

fn edited_renames(
    removed: &BTreeMap<PathBuf, (usize, Entry)>,
    added: &BTreeMap<PathBuf, (usize, Entry)>,
) -> std::io::Result<Vec<(usize, usize)>> {
    // Keep the quadratic similarity pass off large generated or wholesale reorganizations.
    const LIMIT: usize = 400;
    const SNAPSHOT_BYTES: u64 = 128 * 1024 * 1024;
    if removed.is_empty() || added.is_empty() || removed.len().max(added.len()) > LIMIT {
        return Ok(Vec::new());
    }
    let bytes =
        removed
            .values()
            .chain(added.values())
            .fold(0_u64, |total, (_, entry)| match entry {
                Entry::File {
                    mode: 0o100644 | 0o100755,
                    len,
                    ..
                } => total.saturating_add(*len),
                _ => total,
            });
    if bytes > SNAPSHOT_BYTES {
        return Ok(Vec::new());
    }
    let temporary = tempfile::tempdir()?;
    let root = temporary.path();
    let snapshot = |side: &str, entries: &BTreeMap<PathBuf, (usize, Entry)>| {
        let mut by_path = BTreeMap::new();
        fs::create_dir(root.join(side))?;
        for (name, (position, entry)) in entries {
            let Entry::File {
                path,
                mode: 0o100644 | 0o100755,
                ..
            } = entry
            else {
                continue;
            };
            let Some(basename) = name.file_name() else {
                continue;
            };
            let folder = Path::new(side).join(position.to_string());
            fs::create_dir(root.join(&folder))?;
            let target = folder.join(basename);
            fs::copy(path, root.join(&target))?;
            by_path.insert(target, *position);
        }
        Ok::<_, std::io::Error>(by_path)
    };
    let left = snapshot("left", removed)?;
    let right = snapshot("right", added)?;
    let result = git_command(root)
        .args([
            "diff",
            "--no-index",
            "--no-ext-diff",
            "--no-textconv",
            "--find-renames=65%",
            "--diff-filter=R",
            "--name-status",
            "-z",
            "--",
            "left",
            "right",
        ])
        .output()?;
    if !matches!(result.status.code(), Some(0 | 1)) {
        return Ok(Vec::new());
    }
    let output = result.stdout.strip_suffix(b"\0").unwrap_or(&result.stdout);
    let fields: Vec<_> = output.split(|byte| *byte == 0).collect();
    Ok(fields
        .chunks_exact(3)
        .filter(|fields| fields[0].starts_with(b"R"))
        .filter_map(|fields| {
            Some((
                *left.get(&git_path(fields[1]))?,
                *right.get(&git_path(fields[2]))?,
            ))
        })
        .collect())
}

fn exact_renames(
    root: &Path,
    removed: &BTreeMap<PathBuf, (usize, Entry)>,
    added: &BTreeMap<PathBuf, (usize, Entry)>,
) -> Result<Vec<(usize, usize)>, String> {
    let sizes = |entries: &BTreeMap<_, (_, Entry)>| {
        entries
            .values()
            .filter_map(|(_, entry)| match entry {
                Entry::File { mode, len, .. } => Some((*mode, *len)),
                _ => None,
            })
            .collect::<BTreeSet<_>>()
    };
    let candidates: BTreeSet<_> = sizes(removed)
        .intersection(&sizes(added))
        .copied()
        .collect();
    let index = |entries: &BTreeMap<_, (_, Entry)>| {
        let mut by_content = BTreeMap::new();
        for (position, entry) in entries.values() {
            let Entry::File { path, mode, len } = entry else {
                continue;
            };
            if !candidates.contains(&(*mode, *len)) {
                continue;
            }
            let hash = if *mode == 0o120000 {
                fs::read_link(path)
                    .map_err(|error| error.to_string())?
                    .as_os_str()
                    .as_encoded_bytes()
                    .to_vec()
            } else {
                hash_file(root, path)?
            };
            by_content
                .entry((*mode, hash))
                .and_modify(|position| *position = None)
                .or_insert(Some(*position));
        }
        Ok::<_, String>(by_content)
    };
    let old = index(removed)?;
    let new = index(added)?;
    Ok(old
        .into_iter()
        .filter_map(|(content, position)| Some((position?, new.get(&content).copied().flatten()?)))
        .collect())
}

#[cfg(all(test, feature = "macos-bridge"))]
mod tests {
    use super::*;

    #[test]
    fn linked_comparisons_use_each_checkout_head_index_and_working_files() {
        let target = Path::new(env!("CARGO_MANIFEST_DIR")).join("target");
        fs::create_dir_all(&target).unwrap();
        let temp = tempfile::tempdir_in(target).unwrap();
        let folder = temp.path().canonicalize().unwrap();
        let root = folder.join("primary");
        let linked = folder.join("linked checkout ]\ncopy");
        let relatives = [Path::new("changed.txt"), Path::new("topic.txt")];
        fs::create_dir(&root).unwrap();
        g(&root, &["init", "--initial-branch=main", "-q"]).unwrap();
        g(&root, &["config", "user.name", "Test"]).unwrap();
        g(&root, &["config", "user.email", "test@example.invalid"]).unwrap();
        let commit = |checkout, subject| {
            g(checkout, &["add", "--all"]).unwrap();
            g(
                checkout,
                &["-c", "commit.gpgsign=false", "commit", "-qm", subject],
            )
            .unwrap();
        };
        fs::write(root.join(".gitignore"), "ignored.txt\n").unwrap();
        fs::write(root.join(relatives[0]), "initial\n").unwrap();
        fs::write(root.join("source.txt"), "contents of a renamed document\n").unwrap();
        let older: String = (1..=30)
            .map(|line| format!("Shared paragraph {line} in the edited move.\n"))
            .collect();
        let newer = older.replace("paragraph 12", "section twelve");
        fs::write(root.join("edited-old.md"), &older).unwrap();
        commit(&root, "initial");
        g(
            &root,
            &["worktree", "add", "-b", "topic", linked.to_str().unwrap()],
        )
        .unwrap();
        fs::write(linked.join(relatives[0]), "linked commit\n").unwrap();
        fs::write(linked.join(relatives[1]), "topic only\n").unwrap();
        commit(&linked, "linked commit");
        fs::write(root.join(relatives[0]), "primary commit\n").unwrap();
        commit(&root, "primary commit");

        let main_head = Repository::resolve(&root, "HEAD").unwrap();
        let linked_head = Repository::resolve(&linked, "HEAD").unwrap();
        fs::write(root.join(relatives[0]), "primary index\n").unwrap();
        g(&root, &["add", "changed.txt"]).unwrap();
        fs::write(root.join(relatives[0]), "primary worktree\n").unwrap();
        fs::write(linked.join(relatives[0]), "linked index\n").unwrap();
        g(&linked, &["add", "changed.txt"]).unwrap();
        fs::write(linked.join(relatives[0]), "linked worktree\n").unwrap();
        fs::write(linked.join("scratch.txt"), "untracked\n").unwrap();
        fs::rename(linked.join("source.txt"), linked.join("destination.txt")).unwrap();
        fs::remove_file(linked.join("edited-old.md")).unwrap();
        fs::write(linked.join("moved [and edited].md"), &newer).unwrap();
        fs::write(linked.join("ignored.txt"), "ignored\n").unwrap();
        for checkout in [&root, &linked] {
            fs::write(checkout.join("same.txt"), "identical untracked\n").unwrap();
        }

        let linked_endpoint = format!("{ENDPOINT_PREFIX}{}]", linked.display());
        let primary_endpoint = format!("{ENDPOINT_PREFIX}{}]", root.display());
        let worktrees = list(&root).unwrap();
        let checkout = worktrees
            .iter()
            .find(|worktree| worktree.root == linked)
            .unwrap();
        assert!(checkout.available);
        assert_eq!(checkout.branch.as_deref(), Some("topic"));
        assert_eq!(checkout.head.as_deref(), Some(linked_head.as_str()));

        let staged = Repository::compare(&linked, "HEAD", GIT_INDEX).unwrap();
        let [a, b] = staged.pair(&staged.rows[0]).unwrap();
        assert_eq!(
            (a.as_text(), b.as_text()),
            (Some("linked commit\n"), Some("linked index\n"))
        );

        let compared = Repository::compare(&root, "HEAD", &linked_endpoint).unwrap();
        assert_eq!(compared.resolved_a, main_head);
        assert_eq!(
            compared.working_tree_head.as_deref(),
            Some(linked_head.as_str())
        );
        let [a, b] = compared.pair(&compared.rows[0]).unwrap();
        assert_eq!(
            (a.as_text(), b.as_text()),
            (Some("primary commit\n"), Some("linked worktree\n"))
        );

        let compared = Repository::compare(&root, GIT_INDEX, &linked_endpoint).unwrap();
        let [a, b] = compared.pair(&compared.rows[0]).unwrap();
        assert_eq!(
            (a.as_text(), b.as_text()),
            (Some("primary index\n"), Some("linked worktree\n"))
        );

        let compared = Repository::compare(&root, &primary_endpoint, &linked_endpoint).unwrap();
        assert_eq!(
            compared.rows.iter().map(GitRow::path).collect::<Vec<_>>(),
            [
                relatives[0],
                Path::new("destination.txt"),
                Path::new("moved [and edited].md"),
                Path::new("scratch.txt"),
                relatives[1]
            ]
        );
        let rename = &compared.rows[1];
        assert_eq!(rename.a.as_deref(), Some(Path::new("source.txt")));
        assert_eq!(rename.b.as_deref(), Some(Path::new("destination.txt")));
        assert_eq!(rename.kind, Kind::Modified);
        let edited = &compared.rows[2];
        assert_eq!(edited.a.as_deref(), Some(Path::new("edited-old.md")));
        assert_eq!(
            edited.b.as_deref(),
            Some(Path::new("moved [and edited].md"))
        );
        let [a, b] = compared.pair(edited).unwrap();
        assert_eq!(
            (a.as_text(), b.as_text()),
            (Some(older.as_str()), Some(newer.as_str()))
        );
        let [a, b] = compared.pair(&compared.rows[0]).unwrap();
        assert_eq!(
            (a.as_text(), b.as_text()),
            (Some("primary worktree\n"), Some("linked worktree\n"))
        );
        let management = root.join(".git/worktrees");
        assert!(
            compared
                .metadata_roots()
                .iter()
                .any(|path| path.parent() == Some(&management))
        );
        assert_eq!(
            compared.history(&compared.rows[0], 10).unwrap()[0].id,
            linked_head
        );
        let inverse = Repository::compare(&root, &linked_endpoint, WORKING_COPY).unwrap();
        let [a, b] = inverse.pair(&inverse.rows[0]).unwrap();
        assert_eq!(
            (a.as_text(), b.as_text()),
            (Some("linked worktree\n"), Some("primary worktree\n"))
        );

        let range = super::super::repository_browser::browse(
            &root,
            &linked_endpoint,
            None,
            Some(&primary_endpoint),
            0,
            None,
            false,
        )
        .unwrap();
        let range = serde_json::to_value(range).unwrap();
        assert_eq!(range["commits"][0]["subject"], "linked commit");
        assert_eq!(range["commits"].as_array().unwrap().len(), 1);

        let unrelated = folder.join("unrelated");
        fs::create_dir(&unrelated).unwrap();
        g(&unrelated, &["init", "-q"]).unwrap();
        let unrelated_endpoint = format!("{ENDPOINT_PREFIX}{}]", unrelated.display());
        assert!(Repository::compare(&root, "HEAD", &unrelated_endpoint).is_err());
    }
}

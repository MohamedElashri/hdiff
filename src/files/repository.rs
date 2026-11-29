#[cfg(feature = "bridge")]
use std::collections::BTreeSet;
use std::{
    ffi::OsStr,
    fs,
    path::{Path, PathBuf},
    process::{Command, Output},
};

#[cfg(all(target_os = "linux", feature = "bridge"))]
use super::is_relative_item_path;
use super::source::equal_files;
use super::{Source, display_name, missing_image_peers};
use crate::text_diff::Kind;

#[derive(Clone)]
#[cfg_attr(feature = "bridge", derive(serde::Serialize, serde::Deserialize))]
pub struct GitRow {
    pub a: Option<PathBuf>,
    pub b: Option<PathBuf>,
    pub kind: Kind,
    #[cfg_attr(
        feature = "bridge",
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
#[cfg_attr(feature = "bridge", derive(serde::Serialize, serde::Deserialize))]
pub struct Commit {
    pub id: String,
    pub date: String,
    pub subject: String,
    pub path: Option<PathBuf>,
    #[cfg_attr(feature = "bridge", serde(default))]
    pub author: String,
    #[cfg_attr(feature = "bridge", serde(default))]
    pub email: String,
    #[cfg_attr(feature = "bridge", serde(default))]
    pub body: String,
}

pub struct Repository {
    pub root: PathBuf,
    pub rows: Vec<GitRow>,
    pub resolved_a: String,
    pub resolved_b: Option<String>,
    working_tree_head: Option<String>,
}

#[cfg(feature = "bridge")]
mod git_hosting;
#[cfg(feature = "bridge")]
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

    #[cfg(feature = "bridge")]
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

    #[cfg(all(target_os = "linux", feature = "bridge"))]
    pub(crate) fn update_index(root: &Path, row: &GitRow, stage: bool) -> Result<(), String> {
        let (a, b) = if stage {
            (GIT_INDEX, WORKING_COPY)
        } else {
            ("HEAD", GIT_INDEX)
        };
        let snapshot = Self::compare(root, a, b)?;
        let current = snapshot
            .rows
            .iter()
            .find(|current| current.a == row.a && current.b == row.b && current.kind == row.kind)
            .ok_or("This change no longer matches the Git index. Refresh the comparison.")?;
        let paths: BTreeSet<_> = current.a.iter().chain(current.b.iter()).collect();
        for path in &paths {
            if !is_relative_item_path(path) {
                return Err("Invalid path for an index update.".into());
            }
            if stage
                && current.submodule.is_none()
                && fs::symlink_metadata(snapshot.root.join(path))
                    .is_ok_and(|metadata| metadata.is_dir())
            {
                return Err("A selected file is now a directory. Refresh the comparison.".into());
            }
        }
        let mut args = if stage {
            vec![OsStr::new("add"), OsStr::new("-A")]
        } else {
            vec![
                OsStr::new("reset"),
                OsStr::new("--quiet"),
                OsStr::new(&snapshot.resolved_a),
            ]
        };
        args.push(OsStr::new("--"));
        args.extend(paths.into_iter().map(|path| path.as_os_str()));
        git(&snapshot.root, &args)?;
        Ok(())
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

    #[cfg(feature = "bridge")]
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

    #[cfg(feature = "bridge")]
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

#[cfg(feature = "bridge")]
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

#[cfg(test)]
mod tests {
    use super::*;

    use super::super::sandbox;

    #[cfg(all(target_os = "linux", feature = "bridge"))]
    #[test]
    fn git_index_writes_are_literal_and_preserve_other_paths() {
        let temp = sandbox();
        let root = temp.path();
        let selected = Path::new("notes[1].txt");
        g(root, &["init", "-q"]).unwrap();
        fs::write(root.join(selected), "selected\n").unwrap();
        fs::write(root.join("notes1.txt"), "other\n").unwrap();
        g(root, &["add", "notes1.txt"]).unwrap();

        let unstaged = Repository::compare(root, GIT_INDEX, WORKING_COPY).unwrap();
        let row = &unstaged.rows[0];
        assert_eq!(row.path(), selected);
        Repository::update_index(root, row, true).unwrap();
        assert!(Repository::update_index(root, row, true).is_err());
        let staged = Repository::compare(root, "HEAD", GIT_INDEX).unwrap();
        assert_eq!(staged.rows.len(), 2);

        // Unstage on an unborn branch without dropping other staged changes.
        let row = staged
            .rows
            .iter()
            .find(|row| row.path() == selected)
            .unwrap();
        Repository::update_index(root, row, false).unwrap();
        let staged = Repository::compare(root, "HEAD", GIT_INDEX).unwrap();
        assert_eq!(staged.rows.len(), 1);
        assert_eq!(staged.rows[0].path(), Path::new("notes1.txt"));
        assert_eq!(fs::read(root.join(selected)).unwrap(), b"selected\n");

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
        g(root, &["mv", "notes1.txt", "renamed.txt"]).unwrap();
        let staged = Repository::compare(root, "HEAD", GIT_INDEX).unwrap();
        assert_eq!(staged.rows.len(), 1);
        assert_eq!(staged.rows[0].a.as_deref(), Some(Path::new("notes1.txt")));
        assert_eq!(staged.rows[0].b.as_deref(), Some(Path::new("renamed.txt")));
        Repository::update_index(root, &staged.rows[0], false).unwrap();
        assert!(
            Repository::compare(root, "HEAD", GIT_INDEX)
                .unwrap()
                .rows
                .is_empty()
        );
        assert_eq!(fs::read(root.join("renamed.txt")).unwrap(), b"other\n");
        assert!(!root.join("notes1.txt").exists());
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

        #[cfg(feature = "bridge")]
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

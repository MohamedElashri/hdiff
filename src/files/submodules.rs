use std::{
    ffi::OsStr,
    path::{Path, PathBuf},
};

use super::{GIT_INDEX, Repository, Source, display_name, g, git};

#[derive(Clone)]
#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
pub struct SubmoduleChange {
    pub a: Option<SubmoduleRevision>,
    pub b: Option<SubmoduleRevision>,
    pub checkout: Option<PathBuf>,
}

#[derive(Clone, PartialEq, Eq)]
#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
pub struct SubmoduleRevision {
    pub commit: String,
    pub dirty: bool,
}

impl SubmoduleRevision {
    pub(super) fn source(&self, path: &Path) -> Source {
        let dirty = if self.dirty { "-dirty" } else { "" };
        Source::text(
            display_name(path),
            format!("Subproject commit {}{dirty}\n", self.commit),
        )
    }
}

pub(super) type LocatedRevision = (SubmoduleRevision, Option<PathBuf>);

pub(super) fn change(
    a: Option<LocatedRevision>,
    b: Option<LocatedRevision>,
) -> Option<SubmoduleChange> {
    if a.is_none() && b.is_none() {
        return None;
    }
    let revisions: Vec<_> = [b.as_ref(), a.as_ref()].into_iter().flatten().collect();
    let checkout = revisions
        .iter()
        .filter_map(|(_, path)| path.as_ref())
        .find(|candidate| {
            revisions.iter().all(|(revision, path)| {
                if revision.dirty {
                    path.as_ref() == Some(*candidate)
                } else {
                    Repository::resolve(candidate, &revision.commit).is_ok()
                }
            })
        })
        .cloned();
    Some(SubmoduleChange {
        a: a.map(|(a, _)| a),
        b: b.map(|(b, _)| b),
        checkout,
    })
}

pub(super) fn revision(root: &Path, path: &Path, recorded: &[u8], live: bool) -> LocatedRevision {
    let candidate = root.join(path);
    let checkout = Repository::root_at(&candidate)
        .ok()
        .filter(|root| root == &candidate);
    let checked_out = live
        .then(|| Repository::resolve(checkout.as_deref()?, "HEAD").ok())
        .flatten();
    let dirty = live
        && checkout.as_ref().is_some_and(|checkout| {
            g(
                checkout,
                &["status", "--porcelain=v1", "-z", "--untracked-files=normal"],
            )
            .is_ok_and(|status| !status.stdout.is_empty())
        });
    let commit = checked_out
        .or_else(|| {
            if !recorded.is_empty() && recorded.iter().any(|byte| *byte != b'0') {
                Some(String::from_utf8_lossy(recorded).into_owned())
            } else {
                indexed_commit(root, path)
            }
        })
        .unwrap_or_else(|| "Unavailable".into());
    (SubmoduleRevision { commit, dirty }, checkout)
}

fn indexed_commit(root: &Path, path: &Path) -> Option<String> {
    let output = git(
        root,
        &[
            OsStr::new("ls-files"),
            OsStr::new("--stage"),
            OsStr::new("-z"),
            OsStr::new("--"),
            path.as_os_str(),
        ],
    )
    .ok()?;
    output.stdout.split(|byte| *byte == 0).find_map(|record| {
        let split = record.iter().position(|byte| *byte == b'\t')?;
        if record[split + 1..] != *path.as_os_str().as_encoded_bytes() {
            return None;
        }
        let mut header = record[..split].split(|byte| *byte == b' ');
        match (header.next(), header.next(), header.next()) {
            (Some(b"160000"), Some(oid), Some(b"0")) => {
                Some(String::from_utf8_lossy(oid).into_owned())
            }
            _ => None,
        }
    })
}

pub(super) fn at_revision(
    root: &Path,
    endpoint: &str,
    path: &Path,
    live: bool,
) -> Option<LocatedRevision> {
    if live || endpoint == GIT_INDEX {
        let oid = indexed_commit(root, path)?;
        return Some(revision(root, path, oid.as_bytes(), live));
    }
    let output = git(
        root,
        &[
            OsStr::new("ls-tree"),
            OsStr::new("-z"),
            OsStr::new(endpoint),
            OsStr::new("--"),
            path.as_os_str(),
        ],
    )
    .ok()?;
    let oid = output.stdout.split(|byte| *byte == 0).find_map(|record| {
        let split = record.iter().position(|byte| *byte == b'\t')?;
        if record[split + 1..] != *path.as_os_str().as_encoded_bytes() {
            return None;
        }
        record[..split].strip_prefix(b"160000 commit ")
    })?;
    Some(revision(root, path, oid, false))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn gitlink_previews_and_nested_changes_follow_committed_index_and_dirty_versions() {
        let temp = tempfile::tempdir().unwrap();
        let folder = temp.path().canonicalize().unwrap();
        let origin = folder.join("dependency");
        let root = folder.join("superproject");
        let configure = |repo| {
            g(repo, &["config", "user.name", "Fixture"]).unwrap();
            g(repo, &["config", "user.email", "fixture@example.invalid"]).unwrap();
        };
        let commit = |repo, subject| {
            g(repo, &["add", "--all"]).unwrap();
            g(
                repo,
                &["-c", "commit.gpgsign=false", "commit", "-qm", subject],
            )
            .unwrap();
            Repository::resolve(repo, "HEAD").unwrap()
        };
        for checkout in [&origin, &root] {
            fs::create_dir(checkout).unwrap();
            g(checkout, &["init", "-q"]).unwrap();
            configure(checkout);
        }
        fs::write(origin.join("file.txt"), "first version\n").unwrap();
        let first = commit(&origin, "First dependency revision");
        let module_path = "modules/nested dependency";
        g(
            &root,
            &[
                "-c",
                "protocol.file.allow=always",
                "submodule",
                "add",
                "--",
                origin.to_str().unwrap(),
                module_path,
            ],
        )
        .unwrap();
        let initial = commit(&root, "Add dependency");
        let nested = root.join(module_path);
        configure(&nested);
        fs::write(nested.join("file.txt"), "second version\n").unwrap();
        let second = commit(&nested, "Second dependency revision");
        fs::write(nested.join("file.txt"), "dirty version\n").unwrap();

        let live = Repository::compare(&root, "HEAD", "").unwrap();
        let row = &live.rows[0];
        let module = row.submodule.as_ref().unwrap();
        assert_eq!(module.checkout, Some(nested.clone()));
        assert_eq!(module.a.as_ref().unwrap().commit, first);
        assert_eq!(module.b.as_ref().unwrap().commit, second);
        assert!(module.b.as_ref().unwrap().dirty);
        let [a, b] = live.pair(row).unwrap();
        assert_eq!(
            a.as_text(),
            Some(format!("Subproject commit {first}\n").as_str())
        );
        assert_eq!(
            b.as_text(),
            Some(format!("Subproject commit {second}-dirty\n").as_str())
        );
        let nested_diff = Repository::compare(&nested, &first, "").unwrap();
        assert_eq!(
            nested_diff.pair(&nested_diff.rows[0]).unwrap()[1].as_text(),
            Some("dirty version\n")
        );

        g(&root, &["add", "--", module_path]).unwrap();
        let staged = Repository::compare(&root, "HEAD", GIT_INDEX).unwrap();
        assert!(
            !staged.rows[0]
                .submodule
                .as_ref()
                .unwrap()
                .b
                .as_ref()
                .unwrap()
                .dirty
        );
        let newest = commit(&root, "Update dependency");
        let closed = folder.join("without submodules");
        g(
            &folder,
            &[
                "clone",
                "--no-recurse-submodules",
                "-q",
                root.to_str().unwrap(),
                closed.to_str().unwrap(),
            ],
        )
        .unwrap();
        let historical = Repository::compare(&closed, &initial, &newest).unwrap();
        assert!(
            historical.rows[0]
                .submodule
                .as_ref()
                .unwrap()
                .checkout
                .is_none()
        );
        let [_, b] = historical.pair(&historical.rows[0]).unwrap();
        assert_eq!(
            b.as_text(),
            Some(format!("Subproject commit {second}\n").as_str())
        );
    }
}

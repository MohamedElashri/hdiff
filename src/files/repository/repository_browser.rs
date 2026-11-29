use std::{
    collections::VecDeque,
    io::{BufRead, BufReader},
    path::{Path, PathBuf},
    process::Stdio,
};

use serde::Serialize;

pub(crate) use super::git_hosting::hosted_remotes;
use super::{EMPTY_TREE, GIT_INDEX, Repository, WORKING_COPY, g, git_command, worktrees};

const PAGE_SIZE: usize = 60;

#[derive(Serialize)]
pub(crate) struct RepositoryBrowser {
    root: PathBuf,
    branch: Option<String>,
    head: Option<String>,
    status: WorkingCopyStatus,
    references: Vec<Reference>,
    hosted_remotes: Vec<super::git_hosting::HostedRemote>,
    worktrees: Vec<worktrees::LinkedWorktree>,
    commits: Vec<Revision>,
    cursor: Option<String>,
    has_more: bool,
    next_skip: usize,
    matching_commit_ids: Vec<String>,
}

#[derive(Default, Serialize)]
struct WorkingCopyStatus {
    all: usize,
    staged: usize,
    unstaged: usize,
}

#[derive(Serialize)]
struct Reference {
    id: String,
    target: String,
}

#[derive(Serialize)]
struct Revision {
    id: String,
    parents: Vec<String>,
    author: String,
    email: String,
    date: String,
    subject: String,
    body: String,
}

impl Revision {
    fn matches(&self, query: &str) -> bool {
        [
            &self.id,
            &self.author,
            &self.email,
            &self.date,
            &self.subject,
            &self.body,
        ]
        .iter()
        .any(|field| field.to_lowercase().contains(query))
    }
}

#[derive(Default)]
struct HistoryPage {
    commits: Vec<Revision>,
    has_more: bool,
    next_skip: usize,
    matching_commit_ids: Vec<String>,
}

pub(crate) fn browse(
    folder: &Path,
    reference: &str,
    after: Option<&str>,
    exclude: Option<&str>,
    skip: usize,
    query: Option<&str>,
    surrounding: bool,
) -> Result<RepositoryBrowser, String> {
    let root = Repository::root_at(folder)?;
    let worktrees = worktrees::list(&root).unwrap_or_default();
    let head = Repository::resolve(&root, "HEAD").ok();
    let branch = g(&root, &["symbolic-ref", "--quiet", "--short", "HEAD"])
        .ok()
        .map(|output| utf8(&output.stdout).trim_end().to_owned());
    let cursor = match after.unwrap_or(reference).trim() {
        "HEAD" | GIT_INDEX | WORKING_COPY => head.clone(),
        EMPTY_TREE => None,
        revision => resolve_log_commit(&root, revision, &worktrees)?,
    };
    let exclude = match exclude.map(str::trim) {
        None | Some(EMPTY_TREE) => None,
        Some("HEAD" | GIT_INDEX | WORKING_COPY) => head.clone(),
        Some(revision) => resolve_log_commit(&root, revision, &worktrees)?,
    };
    let query = query
        .map(str::trim)
        .filter(|query| !query.is_empty())
        .map(str::to_lowercase);
    let page = match cursor.as_deref() {
        Some(tip) => history(
            &root,
            tip,
            exclude.as_deref(),
            skip,
            query.as_deref(),
            surrounding,
        )?,
        None => HistoryPage::default(),
    };

    Ok(RepositoryBrowser {
        status: working_copy_status(&root)?,
        references: references(&root)?,
        hosted_remotes: hosted_remotes(&root),
        worktrees,
        root,
        branch,
        head,
        commits: page.commits,
        cursor,
        has_more: page.has_more,
        next_skip: page.next_skip,
        matching_commit_ids: page.matching_commit_ids,
    })
}

fn resolve_log_commit(
    root: &Path,
    revision: &str,
    worktrees: &[worktrees::LinkedWorktree],
) -> Result<Option<String>, String> {
    if let Some(path) = worktrees::path_at(revision) {
        return worktrees
            .iter()
            .find(|worktree| worktree.root == path && worktree.available)
            .map(|worktree| worktree.head.clone())
            .ok_or_else(|| format!("The worktree at {} is unavailable.", path.display()));
    }
    match Repository::resolve(root, revision) {
        Ok(commit) => Ok(Some(commit)),
        Err(_) if Repository::empty_tree(root).is_ok_and(|empty| revision == empty) => Ok(None),
        Err(error) => Err(error),
    }
}

fn utf8(bytes: &[u8]) -> std::borrow::Cow<'_, str> {
    String::from_utf8_lossy(bytes)
}

fn working_copy_status(root: &Path) -> Result<WorkingCopyStatus, String> {
    let output = g(
        root,
        &[
            "status",
            "--porcelain=v1",
            "-z",
            "--untracked-files=all",
            "--ignore-submodules=none",
        ],
    )?;
    let mut fields = output.stdout.split(|byte| *byte == 0);
    let mut status = WorkingCopyStatus::default();
    while let Some(field) = fields.next().filter(|field| !field.is_empty()) {
        let [left, right, b' ', ..] = field else {
            return Err("Git returned an invalid working copy status.".into());
        };
        if *left == b'!' {
            continue;
        }
        status.all += 1;
        status.staged += usize::from(!matches!(left, b' ' | b'?'));
        status.unstaged += usize::from(*right != b' ');
        if matches!(left, b'R' | b'C') || matches!(right, b'R' | b'C') {
            fields.next();
        }
    }
    Ok(status)
}

fn references(root: &Path) -> Result<Vec<Reference>, String> {
    let output = g(
        root,
        &[
            "for-each-ref",
            "--sort=refname",
            "--format=%(refname)%00%(objecttype)%00%(objectname)%00%(*objecttype)%00%(*objectname)%00%(symref)",
            "refs/heads",
            "refs/remotes",
            "refs/tags",
        ],
    )?;
    let mut references = Vec::new();
    for line in output
        .stdout
        .split(|byte| *byte == b'\n')
        .filter(|line| !line.is_empty())
    {
        let fields = line.split(|byte| *byte == 0).collect::<Vec<_>>();
        let [name, kind, oid, peeled_kind, peeled_oid, symbolic] = fields.as_slice() else {
            return Err("Git returned an invalid revision reference.".into());
        };
        if !symbolic.is_empty() {
            continue;
        }
        let target = match (*kind, *peeled_kind) {
            (b"commit", _) => utf8(oid).into_owned(),
            (b"tag", b"commit") => utf8(peeled_oid).into_owned(),
            _ => continue,
        };
        references.push(Reference {
            id: utf8(name).into_owned(),
            target,
        });
    }
    Ok(references)
}

fn history(
    root: &Path,
    tip: &str,
    exclude: Option<&str>,
    skip: usize,
    query: Option<&str>,
    surrounding: bool,
) -> Result<HistoryPage, String> {
    let limit = format!("--max-count={}", PAGE_SIZE + 1);
    let git_skip = format!("--skip={skip}");
    let excluded = exclude.map(|oid| format!("^{oid}"));
    let mut args = vec![
        "log",
        "--date-order",
        "--encoding=UTF-8",
        "--format=%H%x00%P%x00%aN%x00%aE%x00%aI%x00%s%x00%b",
        "-z",
    ];
    if query.is_none() {
        args.extend([limit.as_str(), git_skip.as_str()]);
    }
    if query.is_some() && surrounding {
        args.push(&git_skip);
    }
    args.push(tip);
    args.extend(excluded.as_deref());
    args.push("--");
    let Some(query) = query else {
        let output = g(root, &args)?;
        let mut input = std::io::Cursor::new(output.stdout);
        let mut commits = Vec::new();
        while let Some(commit) = read_commit(&mut input)? {
            commits.push(commit);
        }
        let has_more = commits.len() > PAGE_SIZE;
        commits.truncate(PAGE_SIZE);
        return Ok(HistoryPage {
            next_skip: skip + commits.len(),
            commits,
            has_more,
            ..HistoryPage::default()
        });
    };

    let mut process = git_command(root)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|error| format!("Can't start Git. {error}"))?;
    let mut stream = BufReader::new(process.stdout.take().expect("Git standard output is piped"));
    let result = search_commits(&mut stream, query, skip, surrounding);
    if result.as_ref().is_ok_and(|page| page.has_more) || result.is_err() {
        let _ = process.kill();
    }
    let status = process.wait().map_err(|error| error.to_string())?;
    let page = result?;
    if status.success() || page.has_more {
        Ok(page)
    } else {
        Err("Git could not search this revision history.".into())
    }
}

fn read_commit(input: &mut impl BufRead) -> Result<Option<Revision>, String> {
    let mut fields = [const { Vec::new() }; 7];
    for (index, field) in fields.iter_mut().enumerate() {
        let read = input
            .read_until(0, field)
            .map_err(|error| error.to_string())?;
        if read == 0 && index == 0 {
            return Ok(None);
        }
        if field.pop() != Some(0) {
            return Err("Git returned an incomplete commit entry.".into());
        }
    }
    Ok(Some(Revision {
        id: utf8(&fields[0]).into_owned(),
        parents: utf8(&fields[1])
            .split_whitespace()
            .map(str::to_owned)
            .collect(),
        author: utf8(&fields[2]).into_owned(),
        email: utf8(&fields[3]).into_owned(),
        date: utf8(&fields[4]).into_owned(),
        subject: utf8(&fields[5]).into_owned(),
        body: utf8(&fields[6]).trim_end().to_owned(),
    }))
}

fn search_commits(
    input: &mut impl BufRead,
    query: &str,
    skip: usize,
    surrounding: bool,
) -> Result<HistoryPage, String> {
    let mut page = HistoryPage {
        next_skip: skip,
        ..HistoryPage::default()
    };
    let mut before = VecDeque::new();
    let mut skipped_matches = 0;
    while let Some(commit) = read_commit(input)? {
        if page.commits.len() == PAGE_SIZE {
            if surrounding || commit.matches(query) {
                page.has_more = true;
                break;
            }
            continue;
        }
        let matches = commit.matches(query);
        if surrounding {
            page.next_skip += 1;
            if matches || !page.commits.is_empty() {
                page.commits.extend(before.drain(..));
                if matches {
                    page.matching_commit_ids.push(commit.id.clone());
                }
                page.commits.push(commit);
            } else {
                if before.len() == 5 {
                    before.pop_front();
                }
                before.push_back(commit);
            }
        } else if matches {
            if skipped_matches < skip {
                skipped_matches += 1;
            } else {
                page.next_skip += 1;
                page.commits.push(commit);
            }
        }
    }
    Ok(page)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn browser_reads_named_refs_and_commit_ranges_with_working_copy_status() {
        let repo =
            tempfile::tempdir_in(Path::new(env!("CARGO_MANIFEST_DIR")).join("target")).unwrap();
        let root = repo.path();
        g(root, &["init", "--initial-branch=main", "-q"]).unwrap();
        g(root, &["config", "user.name", "Git Test"]).unwrap();
        g(root, &["config", "user.email", "test@example.invalid"]).unwrap();
        let commit = |subject, body| {
            g(
                root,
                &[
                    "-c",
                    "commit.gpgsign=false",
                    "commit",
                    "-qm",
                    subject,
                    "-m",
                    body,
                ],
            )
            .unwrap();
        };
        let initial = browse(root, "HEAD", None, None, 0, None, false).unwrap();
        assert_eq!(initial.branch.as_deref(), Some("main"));
        assert!(initial.head.is_none());
        assert!(initial.commits.is_empty());

        fs::write(root.join("original.txt"), "first").unwrap();
        g(root, &["add", "original.txt"]).unwrap();
        commit("initial", "initial body");
        g(
            root,
            &["-c", "tag.gpgsign=false", "tag", "-am", "version one", "v1"],
        )
        .unwrap();
        fs::write(root.join("changed.txt"), "second").unwrap();
        g(root, &["add", "changed.txt"]).unwrap();
        commit("follow-up", "first line\n\nsecond paragraph");
        fs::write(root.join("changed.txt"), "staged").unwrap();
        g(root, &["add", "changed.txt"]).unwrap();
        fs::write(root.join("changed.txt"), "working copy").unwrap();
        g(root, &["mv", "original.txt", "renamed file.txt"]).unwrap();
        fs::write(root.join("untracked.txt"), "untracked").unwrap();

        let browser = browse(root, "HEAD", None, None, 0, None, false).unwrap();
        assert_eq!(
            (
                browser.status.all,
                browser.status.staged,
                browser.status.unstaged
            ),
            (3, 2, 2)
        );
        assert_eq!(browser.commits.len(), 2);
        let commit = &browser.commits[0];
        assert_eq!(commit.subject, "follow-up");
        assert_eq!(commit.body, "first line\n\nsecond paragraph");
        assert_eq!(commit.author, "Git Test");
        assert_eq!(commit.parents, [browser.commits[1].id.clone()]);
        assert!(
            browser
                .references
                .iter()
                .any(|r| r.id == "refs/tags/v1" && r.target == commit.parents[0])
        );
        let range = browse(root, "HEAD", None, Some("refs/tags/v1"), 0, None, false).unwrap();
        assert_eq!(range.commits.len(), 1);
        let later = browse(
            root,
            "HEAD",
            browser.cursor.as_deref(),
            None,
            1,
            None,
            false,
        )
        .unwrap();
        assert_eq!(later.commits[0].subject, "initial");
    }

    #[test]
    fn commit_search_reaches_older_history_and_keeps_context_in_select_mode() {
        let target = Path::new(env!("CARGO_MANIFEST_DIR")).join("target");
        fs::create_dir_all(&target).unwrap();
        let repo = tempfile::tempdir_in(target).unwrap();
        let root = repo.path();
        g(root, &["init", "-q"]).unwrap();
        g(root, &["config", "user.name", "Git Test"]).unwrap();
        g(root, &["config", "user.email", "test@example.invalid"]).unwrap();
        for revision in 0..(PAGE_SIZE + 4) {
            fs::write(root.join("file.txt"), revision.to_string()).unwrap();
            g(root, &["add", "file.txt"]).unwrap();
            let body = if revision == 0 {
                "Fixes the Needle Incident"
            } else {
                ""
            };
            g(
                root,
                &[
                    "-c",
                    "commit.gpgsign=false",
                    "commit",
                    "-qm",
                    &format!("Revision {revision}"),
                    "-m",
                    body,
                ],
            )
            .unwrap();
        }
        let page = browse(root, "HEAD", None, None, 0, None, false).unwrap();
        assert!(page.has_more);
        assert!(
            !page
                .commits
                .iter()
                .any(|commit| commit.subject == "Revision 0")
        );
        let matches = browse(
            root,
            "HEAD",
            page.cursor.as_deref(),
            None,
            0,
            Some("NEEDLE"),
            false,
        )
        .unwrap();
        assert_eq!(matches.commits.len(), 1);
        assert_eq!(matches.commits[0].subject, "Revision 0");
        assert!(!matches.has_more);
        let context = browse(root, "HEAD", None, None, 0, Some("Needle"), true).unwrap();
        assert_eq!(context.matching_commit_ids, [matches.commits[0].id.clone()]);
        assert_eq!(context.commits.len(), 6);
        assert_eq!(context.commits[0].subject, "Revision 5");
        let compared =
            Repository::compare_file(root, "HEAD", "HEAD", Path::new("file.txt")).unwrap();
        let revisions = compared
            .search_history(&compared.rows[0], 1, Some("Needle"))
            .unwrap();
        assert_eq!(revisions[0].id, matches.commits[0].id);
        assert_eq!(revisions[0].author, "Git Test");
    }
}

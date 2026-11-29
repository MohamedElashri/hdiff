use std::{
    collections::BTreeSet,
    path::{Path, PathBuf},
};

use base64::{Engine, engine::general_purpose::STANDARD};
use serde::Deserialize;

use crate::files::{
    Commit, FolderRow, Folders, GitRow, Repository, Source, is_relative_item_path,
    missing_image_peers,
};
use crate::text_diff::Choice;

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub(super) enum Input {
    File { path: PathBuf, name: Option<String> },
    Text { name: String, text: String },
    Bytes { name: String, data: String },
    Missing { name: String },
}

impl Input {
    pub(super) fn read(self) -> Result<Source, String> {
        match self {
            Self::File { path, name } => {
                let mut source = Source::read(&path)?;
                if let Some(name) = name {
                    source.name = name;
                }
                Ok(source)
            }
            Self::Text { name, text } => Ok(Source::text(name, text)),
            Self::Bytes { name, data } => Source::from_bytes(
                name,
                STANDARD.decode(data).map_err(|error| error.to_string())?,
            ),
            Self::Missing { name } => Ok(Source::text(name, "")),
        }
    }

    pub(super) fn raw(self) -> Result<Vec<u8>, String> {
        match self {
            Self::File { path, .. } => std::fs::read(&path)
                .map_err(|error| format!("Can't read {}. {error}", path.display())),
            Self::Text { text, .. } => Ok(text.into_bytes()),
            Self::Bytes { data, .. } => STANDARD.decode(data).map_err(|error| error.to_string()),
            Self::Missing { .. } => Ok(Vec::new()),
        }
    }
}

#[derive(Deserialize)]
pub(super) struct RepoRef {
    root: PathBuf,
    resolved_a: String,
    resolved_b: Option<String>,
    working_tree_head: Option<String>,
}

impl RepoRef {
    pub(super) fn into_repo(self) -> Repository {
        Repository::from_snapshot(
            self.root,
            self.resolved_a,
            self.resolved_b,
            self.working_tree_head,
        )
    }
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub(super) enum Pair {
    Inputs { a: Input, b: Input },
    Folder { roots: [PathBuf; 2], row: FolderRow },
    Git { repo: RepoRef, row: GitRow },
    History { repo: RepoRef, a: Commit, b: Commit },
}

impl Pair {
    pub(super) fn read(self) -> Result<[Source; 2], String> {
        match self {
            Self::Inputs { a, b } => match (a, b) {
                (Input::Missing { name }, b) => {
                    Ok(missing_image_peers(None, Some(b.read()?), || {
                        Source::text(&name, "")
                    }))
                }
                (a, Input::Missing { name }) => {
                    Ok(missing_image_peers(Some(a.read()?), None, || {
                        Source::text(&name, "")
                    }))
                }
                (a, b) => Ok([a.read()?, b.read()?]),
            },
            Self::Folder { roots, row } => {
                checked_relative(&row.path)?;
                Folders {
                    roots,
                    rows: Vec::new(),
                }
                .previews(&row)
            }
            Self::Git { repo, row } => {
                for path in [&row.a, &row.b].into_iter().flatten() {
                    checked_relative(path)?;
                }
                repo.into_repo().pair(&row)
            }
            Self::History { repo, a, b } => repo.into_repo().historical_pair(&a, &b),
        }
    }
}

pub(super) fn checked_relative(path: &Path) -> Result<(), String> {
    if !is_relative_item_path(path) {
        return Err("Invalid relative path.".into());
    }
    Ok(())
}

#[derive(Deserialize)]
pub(super) struct MergePick {
    pub(super) index: usize,
    pub(super) choice: Choice,
}

#[derive(Deserialize)]
pub(super) struct CopyItem {
    pub(super) path: PathBuf,
    pub(super) from: usize,
    pub(super) deletions: Option<BTreeSet<PathBuf>>,
}

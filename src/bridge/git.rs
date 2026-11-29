use std::path::PathBuf;

use serde_json::{Value, json};

use super::inputs::{RepoRef, checked_relative};
use crate::files::{GitRow, Repository};

pub(super) fn compare(
    root: PathBuf,
    a: String,
    b: String,
    path: Option<PathBuf>,
) -> Result<Value, String> {
    let repo = if let Some(path) = path {
        checked_relative(&path)?;
        Repository::compare_file(&root, &a, &b, &path)?
    } else {
        Repository::compare(&root, &a, &b)?
    };
    Ok(
        json!({"root":repo.root,"resolved_a":repo.resolved_a,"resolved_b":repo.resolved_b,
        "working_tree_head":repo.working_tree_head(),"rows":repo.rows,
        "metadata_roots":repo.metadata_roots(),
        "hosted_remotes":crate::files::repository_browser::hosted_remotes(&repo.root)}),
    )
}

#[cfg(target_os = "linux")]
pub(super) fn update_index(root: PathBuf, row: GitRow, stage: bool) -> Result<Value, String> {
    Repository::update_index(&root, &row, stage)?;
    Ok(json!({}))
}

pub(super) fn root(root: PathBuf) -> Result<Value, String> {
    Ok(json!({"root": Repository::root_at(&root)?}))
}

pub(super) fn browse(
    root: PathBuf,
    reference: String,
    after: Option<String>,
    exclude: Option<String>,
    skip: usize,
    query: Option<String>,
    surrounding: bool,
) -> Result<Value, String> {
    serde_json::to_value(crate::files::repository_browser::browse(
        &root,
        &reference,
        after.as_deref(),
        exclude.as_deref(),
        skip,
        query.as_deref(),
        surrounding,
    )?)
    .map_err(|error| error.to_string())
}

pub(super) fn history(
    repo: RepoRef,
    row: GitRow,
    limit: usize,
    query: Option<String>,
) -> Result<Value, String> {
    serde_json::to_value(repo.into_repo().search_history(
        &row,
        limit.clamp(1, 10_000),
        query.as_deref(),
    )?)
    .map_err(|e| e.to_string())
}

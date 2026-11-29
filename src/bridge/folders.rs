use std::{
    collections::{BTreeMap, BTreeSet},
    path::PathBuf,
};

use serde_json::{Value, json};

use super::inputs::{CopyItem, checked_relative};
use crate::files::{FolderOptions, Folders, folder_workflows};

pub(super) fn compare(
    roots: [PathBuf; 2],
    exclude: BTreeSet<PathBuf>,
    hide_hidden: bool,
    skip_above: Option<u64>,
) -> Result<Value, String> {
    let folders = Folders::compare_with(
        roots,
        &FolderOptions {
            exclude,
            hide_hidden,
            skip_above,
        },
    )?;
    Ok(json!({"roots":folders.roots,"rows":folders.rows}))
}

pub(super) fn paths(roots: [PathBuf; 2]) -> Result<Value, String> {
    Ok(json!([
        folder_workflows::paths(&roots[0])?,
        folder_workflows::paths(&roots[1])?,
    ]))
}

pub(super) fn clone_preview(
    roots: [PathBuf; 2],
    path: PathBuf,
    from: usize,
) -> Result<Value, String> {
    Ok(json!(folder_workflows::clone_preview(&roots, &path, from)?))
}

pub(super) fn copy(roots: [PathBuf; 2], items: Vec<CopyItem>) -> Result<Value, String> {
    let mut staged = BTreeMap::new();
    for item in items {
        checked_relative(&item.path)?;
        if item.from > 1 {
            return Err("Invalid copy direction.".into());
        }
        let operation = item.deletions.map_or(
            folder_workflows::Operation::Copy,
            folder_workflows::Operation::Clone,
        );
        staged.insert(item.path, (item.from, operation));
    }
    let folders = Folders {
        roots,
        rows: Vec::new(),
    };
    Ok(Value::Array(
        folder_workflows::apply(&folders, staged)
            .into_iter()
            .map(|(path, result)| json!({"path":path,"error":result.err()}))
            .collect(),
    ))
}

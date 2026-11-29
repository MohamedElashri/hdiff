//! The C ABI and JSON dispatch used by both desktop frontends.

use std::{
    collections::BTreeSet,
    ffi::{CStr, CString, c_char},
    path::PathBuf,
};

use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    files::{GitRow, save_atomic},
    images::ImageAlignment,
    text_diff::MergeDraft,
};
use inputs::{CopyItem, Input, MergePick, Pair, RepoRef};

mod comparison;
mod folders;
mod git;
mod image;
mod inputs;
mod merge;

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum Request {
    SyntaxCatalog,
    SyntaxTheme {
        theme: String,
    },
    HighlightSyntax {
        inputs: [crate::syntax::Input; 2],
        language: Option<String>,
        theme: String,
    },
    Compare {
        pair: Pair,
        #[serde(default)]
        ignore: bool,
        #[serde(default)]
        ignore_line_edges: bool,
        #[serde(default)]
        alignment: ImageAlignment,
        #[serde(default)]
        image_metadata: bool,
    },
    Image(image::Query),
    Patch {
        pair: Pair,
    },
    TextSources {
        pair: Pair,
        #[serde(default)]
        normalize_json: bool,
    },
    TextEdits {
        pair: Pair,
        stamps: [String; 2],
        choices: Vec<MergePick>,
        ignore_line_edges: bool,
        #[cfg(target_os = "linux")]
        #[serde(default)]
        save: bool,
    },
    Folders {
        roots: [PathBuf; 2],
        #[serde(default)]
        exclude: BTreeSet<PathBuf>,
        #[serde(default)]
        hide_hidden: bool,
        skip_above: Option<u64>,
    },
    FolderPaths {
        roots: [PathBuf; 2],
    },
    ClonePreview {
        roots: [PathBuf; 2],
        path: PathBuf,
        from: usize,
    },
    Copy {
        roots: [PathBuf; 2],
        items: Vec<CopyItem>,
    },
    Git {
        root: PathBuf,
        a: String,
        b: String,
        path: Option<PathBuf>,
    },
    #[cfg(target_os = "linux")]
    GitUpdateIndex {
        root: PathBuf,
        row: GitRow,
        stage: bool,
    },
    RepositoryRoot {
        root: PathBuf,
    },
    RepositoryBrowser {
        root: PathBuf,
        #[serde(default = "head_revision")]
        reference: String,
        after: Option<String>,
        exclude: Option<String>,
        #[serde(default)]
        skip: usize,
        query: Option<String>,
        #[serde(default)]
        surrounding: bool,
    },
    History {
        repo: RepoRef,
        row: GitRow,
        limit: usize,
        query: Option<String>,
    },
    Merge {
        a: Input,
        base: Option<Input>,
        b: Input,
        #[serde(default)]
        choices: Vec<MergePick>,
        #[serde(default)]
        draft: Option<MergeDraft>,
    },
    ConfirmDraft {
        draft: MergeDraft,
    },
    Save {
        path: PathBuf,
        text: String,
    },
    SaveInput {
        path: PathBuf,
        input: Input,
    },
}

fn head_revision() -> String {
    "HEAD".into()
}

fn run(request: Request) -> Result<Value, String> {
    match request {
        Request::SyntaxCatalog => Ok(json!({"languages": crate::syntax::catalog()})),
        Request::SyntaxTheme { theme } => Ok(json!(crate::syntax::theme_colors(&theme)?)),
        Request::HighlightSyntax {
            inputs,
            language,
            theme,
        } => {
            let coloring = crate::syntax::highlight(inputs, language.as_deref(), &theme)?;
            Ok(json!(coloring))
        }
        Request::Compare {
            pair,
            ignore,
            ignore_line_edges,
            alignment,
            image_metadata,
        } => comparison::compare(pair, ignore, ignore_line_edges, alignment, image_metadata),
        Request::Image(query) => image::analyze(query),
        Request::TextEdits {
            pair,
            stamps,
            choices,
            ignore_line_edges,
            #[cfg(target_os = "linux")]
            save,
        } => comparison::edits(
            pair,
            stamps,
            choices,
            ignore_line_edges,
            #[cfg(target_os = "linux")]
            save,
        ),
        Request::TextSources {
            pair,
            normalize_json,
        } => comparison::sources(pair, normalize_json),
        Request::Patch { pair } => comparison::patch(pair),
        Request::Folders {
            roots,
            exclude,
            hide_hidden,
            skip_above,
        } => folders::compare(roots, exclude, hide_hidden, skip_above),
        Request::FolderPaths { roots } => folders::paths(roots),
        Request::ClonePreview { roots, path, from } => folders::clone_preview(roots, path, from),
        Request::Copy { roots, items } => folders::copy(roots, items),
        Request::Git { root, a, b, path } => git::compare(root, a, b, path),
        #[cfg(target_os = "linux")]
        Request::GitUpdateIndex { root, row, stage } => git::update_index(root, row, stage),
        Request::RepositoryRoot { root } => git::root(root),
        Request::RepositoryBrowser {
            root,
            reference,
            after,
            exclude,
            skip,
            query,
            surrounding,
        } => git::browse(root, reference, after, exclude, skip, query, surrounding),
        Request::History {
            repo,
            row,
            limit,
            query,
        } => git::history(repo, row, limit, query),
        Request::Merge {
            a,
            base,
            b,
            choices,
            draft,
        } => merge::resolve(a, base, b, choices, draft),
        Request::ConfirmDraft { draft } => merge::confirm(draft),
        Request::Save { path, text } => {
            save_atomic(&path, text.as_bytes())
                .map_err(|e| format!("Couldn't save {}. {e}", path.display()))?;
            Ok(json!({}))
        }
        Request::SaveInput { path, input } => {
            save_atomic(&path, &input.raw()?)
                .map_err(|e| format!("Couldn't save {}. {e}", path.display()))?;
            Ok(json!({}))
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn hdiff_request(request: *const c_char) -> *mut c_char {
    if request.is_null() {
        return std::ptr::null_mut();
    }
    let result = std::panic::catch_unwind(|| {
        // SAFETY: The caller passes a readable nul-terminated string for the duration of the call.
        let bytes = unsafe { CStr::from_ptr(request) }.to_bytes();
        serde_json::from_slice(bytes)
            .map_err(|e| e.to_string())
            .and_then(run)
    })
    .unwrap_or_else(|_| Err("The comparison engine stopped unexpectedly.".into()));
    let envelope = match result {
        Ok(value) => json!({"value":value}),
        Err(error) => json!({"error":error}),
    };
    CString::new(envelope.to_string()).map_or(std::ptr::null_mut(), CString::into_raw)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn hdiff_release(response: *mut c_char) {
    if !response.is_null() {
        // SAFETY: The caller returns each pointer allocated by hdiff_request exactly once.
        drop(unsafe { CString::from_raw(response) });
    }
}

#[cfg(test)]
mod tests;

use std::{
    collections::{BTreeMap, BTreeSet},
    ffi::{CStr, CString, c_char},
    hash::{DefaultHasher, Hash, Hasher},
    io::Cursor,
    path::{Path, PathBuf},
};

use base64::{Engine, engine::general_purpose::STANDARD};
use image::{DynamicImage, ImageFormat, RgbaImage};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    files::{
        Commit, Content, FolderOptions, FolderRow, Folders, GitRow, Repository, Source,
        folder_workflows, is_relative_item_path, missing_image_peers, save_atomic,
    },
    images::{ImageAlignment, ImageAsset, ImageCanvas, ImageWarp},
    text_diff::{Choice, Diff, Merge, MergeDraft, Part},
};

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
enum Input {
    File { path: PathBuf, name: Option<String> },
    Text { name: String, text: String },
    Bytes { name: String, data: String },
    Missing { name: String },
}

impl Input {
    fn read(self) -> Result<Source, String> {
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

    fn raw(self) -> Result<Vec<u8>, String> {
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
struct RepoRef {
    root: PathBuf,
    resolved_a: String,
    resolved_b: Option<String>,
    working_tree_head: Option<String>,
}

impl RepoRef {
    fn into_repo(self) -> Repository {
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
enum Pair {
    Inputs { a: Input, b: Input },
    Folder { roots: [PathBuf; 2], row: FolderRow },
    Git { repo: RepoRef, row: GitRow },
    History { repo: RepoRef, a: Commit, b: Commit },
}

impl Pair {
    fn read(self) -> Result<[Source; 2], String> {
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

fn checked_relative(path: &Path) -> Result<(), String> {
    if !is_relative_item_path(path) {
        return Err("Invalid relative path.".into());
    }
    Ok(())
}

#[derive(Deserialize)]
struct MergePick {
    index: usize,
    choice: Choice,
}

#[derive(Deserialize)]
struct CopyItem {
    path: PathBuf,
    from: usize,
    deletions: Option<BTreeSet<PathBuf>>,
}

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
    },
    Image {
        pair: Pair,
        alignment: ImageAlignment,
        #[serde(default)]
        mask: Option<bool>,
        #[serde(default)]
        color: Option<[u8; 3]>,
        #[serde(default)]
        shift: Option<[i32; 2]>,
        #[serde(default)]
        warp: Option<[f64; 9]>,
        #[serde(default)]
        point: Option<[u32; 2]>,
    },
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

fn image_pair(sources: &[Source; 2]) -> Result<[&ImageAsset; 2], String> {
    match (&sources[0].content, &sources[1].content) {
        (Content::Image(a), Content::Image(b)) => Ok([a, b]),
        _ => Err("Choose two images.".into()),
    }
}

fn png(image: &RgbaImage) -> Result<String, String> {
    let mut data = Cursor::new(Vec::new());
    DynamicImage::ImageRgba8(image.clone())
        .write_to(&mut data, ImageFormat::Png)
        .map_err(|e| e.to_string())?;
    Ok(STANDARD.encode(data.into_inner()))
}

fn image_payload(image: &ImageAsset) -> Result<String, String> {
    match image.original() {
        Some(bytes) => Ok(STANDARD.encode(bytes)),
        None => png(image),
    }
}

fn text_stamp(source: &str) -> String {
    let mut hasher = DefaultHasher::new();
    source.hash(&mut hasher);
    format!("{:016x}", hasher.finish())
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
        } => {
            let sources = pair.read()?;
            let names = sources.each_ref().map(|s| s.name.as_str());
            match (&sources[0].content, &sources[1].content) {
                (Content::Text(a), Content::Text(b)) => {
                    let diff = if ignore_line_edges {
                        Diff::new_ignoring_line_edges(a, b)
                    } else {
                        Diff::new(a, b, ignore)
                    };
                    Ok(json!({"kind":"text", "names":names, "rows":diff.rows,
                        "changes":diff.changes, "inserted":diff.inserted, "deleted":diff.deleted,
                        "text_stamps":[text_stamp(a), text_stamp(b)], "text_sizes":[a.len(), b.len()]}))
                }
                (Content::Image(a), Content::Image(b)) => {
                    let canvas = ImageCanvas::new([a, b], alignment);
                    Ok(
                        json!({"kind":"image", "names":names, "images":[image_payload(a)?, image_payload(b)?],
                        "size":canvas.size, "offsets":canvas.offsets,
                        "dimensions":[[a.width(), a.height()], [b.width(), b.height()]]}),
                    )
                }
                (Content::Binary(a), Content::Binary(b)) => {
                    let first = a
                        .iter()
                        .zip(b.iter())
                        .position(|(a, b)| a != b)
                        .unwrap_or(a.len().min(b.len()));
                    let sample = |bytes: &[u8]| {
                        bytes
                            .iter()
                            .skip(first.saturating_sub(4))
                            .take(16)
                            .map(|byte| format!("{byte:02X}"))
                            .collect::<Vec<_>>()
                            .join(" ")
                    };
                    Ok(json!({"kind":"binary", "names":names, "equal":a == b,
                        "first_difference":first, "sizes":[a.len(),b.len()], "samples":[sample(a),sample(b)]}))
                }
                _ => Err("Choose two inputs of the same type.".into()),
            }
        }
        Request::Image {
            pair,
            alignment,
            mask,
            color,
            shift,
            warp,
            point,
        } => {
            let sources = pair.read()?;
            let images = image_pair(&sources)?;
            let previews = images.map(|image| &**image);
            let warp = warp.map(ImageWarp::new).transpose()?;
            let canvas = if warp.is_some() {
                ImageCanvas {
                    size: [images[0].width(), images[0].height()],
                    offsets: [[0, 0]; 2],
                }
            } else {
                let canvas = ImageCanvas::new(previews, alignment);
                shift.map_or(canvas, |shift| canvas.moved(previews, shift))
            };
            let pixels = point.map(|[x, y]| {
                [
                    canvas.pixel(images[0], 0, x, y),
                    canvas.pixel(images[1], 1, x, y),
                ]
            });
            let mask = mask
                .map(|absolute| {
                    canvas.difference_precise(
                        images,
                        absolute,
                        color.unwrap_or([230, 67, 142]),
                        warp,
                    )
                })
                .transpose()?;
            let encoded = mask.as_ref().map(|mask| png(&mask.pixels)).transpose()?;
            Ok(
                json!({"size":canvas.size,"offsets":canvas.offsets,"pixels":pixels,"mask":encoded,
                "changed":mask.as_ref().map(|m|m.changed),"compared":mask.as_ref().map(|m|m.compared)}),
            )
        }
        Request::TextEdits {
            pair,
            stamps,
            choices,
            ignore_line_edges,
        } => {
            let [a, b] = pair.read()?;
            let (Some(a), Some(b)) = (a.as_text(), b.as_text()) else {
                return Err("The comparison inputs are no longer both text.".into());
            };
            if [text_stamp(a), text_stamp(b)] != stamps {
                return Err("A comparison input changed. Reset the staged changes and reopen the current versions.".into());
            }
            let diff = if ignore_line_edges {
                Diff::new_ignoring_line_edges(a, b)
            } else {
                Diff::new(a, b, false)
            };
            let picks = choices
                .into_iter()
                .map(|pick| (pick.index, pick.choice))
                .collect();
            let outputs = diff.plan_edits(&picks)?;
            Ok(json!({"originals": [a, b], "outputs": outputs}))
        }
        Request::TextSources {
            pair,
            normalize_json,
        } => {
            let [a, b] = pair.read()?;
            let names = [&a.name, &b.name];
            let texts = a.as_text().zip(b.as_text()).map(|(a, b)| {
                [a, b].map(|text| {
                    if normalize_json {
                        serde_json::from_str::<Value>(text)
                            .and_then(|value| serde_json::to_string_pretty(&value))
                            .map(|formatted| formatted + "\n")
                            .unwrap_or_else(|_| text.to_owned())
                    } else {
                        text.to_owned()
                    }
                })
            });
            Ok(json!({"names": names, "texts": texts}))
        }
        Request::Patch { pair } => {
            let [a, b] = pair.read()?;
            let (left, right) = a
                .as_text()
                .zip(b.as_text())
                .ok_or("A patch requires two text files.")?;
            Ok(json!({"text":Diff::new(left,right,false).patch(&a.name,&b.name)}))
        }
        Request::Folders {
            roots,
            exclude,
            hide_hidden,
            skip_above,
        } => {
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
        Request::FolderPaths { roots } => Ok(json!([
            folder_workflows::paths(&roots[0])?,
            folder_workflows::paths(&roots[1])?,
        ])),
        Request::ClonePreview { roots, path, from } => {
            Ok(json!(folder_workflows::clone_preview(&roots, &path, from)?))
        }
        Request::Copy { roots, items } => {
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
        Request::Git { root, a, b, path } => {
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
        Request::RepositoryRoot { root } => Ok(json!({"root": Repository::root_at(&root)?})),
        Request::RepositoryBrowser {
            root,
            reference,
            after,
            exclude,
            skip,
            query,
            surrounding,
        } => serde_json::to_value(crate::files::repository_browser::browse(
            &root,
            &reference,
            after.as_deref(),
            exclude.as_deref(),
            skip,
            query.as_deref(),
            surrounding,
        )?)
        .map_err(|error| error.to_string()),
        Request::History {
            repo,
            row,
            limit,
            query,
        } => serde_json::to_value(repo.into_repo().search_history(
            &row,
            limit.clamp(1, 10_000),
            query.as_deref(),
        )?)
        .map_err(|e| e.to_string()),
        Request::Merge {
            a,
            base,
            b,
            choices,
            draft,
        } => {
            let (a, b) = (a.read()?, b.read()?);
            if matches!(
                (&a.content, &b.content),
                (Content::Image(_), Content::Image(_))
            ) {
                return Ok(json!({"image": true}));
            }
            let base = base.map(Input::read).transpose()?;
            let (left, right) = a
                .as_text()
                .zip(b.as_text())
                .ok_or("Choose two text files or two images to merge.")?;
            let mut merge = if let Some(base) = &base {
                Merge::three(
                    base.as_text().ok_or("The merge base must be text.")?,
                    left,
                    right,
                )
            } else {
                Merge::two(left, right)
            };
            for pick in choices {
                if let Some(Part::Review { choice, .. }) = merge.parts.get_mut(pick.index) {
                    *choice = Some(pick.choice);
                }
            }
            let unresolved = merge.unresolved();
            let generated = merge.result();
            let mut draft = draft.unwrap_or_else(|| MergeDraft::new(generated.clone()));
            if unresolved == 0 {
                draft.update(generated);
            } else if !draft.edited() {
                draft = MergeDraft::new(generated);
            }
            let parts = merge
                .parts
                .iter()
                .enumerate()
                .filter_map(|(index, part)| {
                    if let Part::Review { a, base, b, .. } = part {
                        Some(json!({"index":index,"a":a,"base":base,"b":b}))
                    } else {
                        None
                    }
                })
                .collect::<Vec<_>>();
            Ok(
                json!({"parts":parts,"unresolved":unresolved,"draft":draft,"regions":merge.view_regions()}),
            )
        }
        Request::ConfirmDraft { mut draft } => {
            if !draft.finish_review() {
                return Err("Resolve the draft overlap markers first.".into());
            }
            serde_json::to_value(draft).map_err(|e| e.to_string())
        }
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
mod tests {
    use super::*;

    #[test]
    fn native_bridge_preserves_unicode_and_rust_diff_spans() {
        let input = json!({"op":"compare","pair":{"kind":"inputs",
            "a":{"kind":"text","name":"A","text":"café ☕\n"},
            "b":{"kind":"text","name":"B","text":"café 🌱\n"}}});
        let input = CString::new(input.to_string()).unwrap();
        unsafe {
            let result = hdiff_request(input.as_ptr());
            let value: Value = serde_json::from_slice(CStr::from_ptr(result).to_bytes()).unwrap();
            hdiff_release(result);
            assert_eq!(value["value"]["rows"][0]["left"]["text"], "café ☕\n");
            assert_eq!(value["value"]["changes"][0]["kind"], "Modified");
        }
    }
}

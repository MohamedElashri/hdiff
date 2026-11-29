use std::hash::{DefaultHasher, Hash, Hasher};

use serde_json::{Value, json};

use super::image::{image_payload, png};
use super::inputs::{MergePick, Pair};
use crate::files::Content;
use crate::images::{ImageAlignment, ImageCanvas};
use crate::text_diff::Diff;

fn text_stamp(source: &str) -> String {
    let mut hasher = DefaultHasher::new();
    source.hash(&mut hasher);
    format!("{:016x}", hasher.finish())
}

pub(super) fn compare(
    pair: Pair,
    ignore: bool,
    ignore_line_edges: bool,
    alignment: ImageAlignment,
    image_metadata: bool,
) -> Result<Value, String> {
    let sources = pair.read()?;
    let names = sources.each_ref().map(|s| s.name.as_str());
    match (&sources[0].content, &sources[1].content) {
        (Content::Text(a), Content::Text(b)) => {
            let diff = if ignore_line_edges {
                Diff::new_ignoring_line_edges(a, b)
            } else {
                Diff::new(a, b, ignore)
            };
            let result = json!({"kind":"text", "names":names, "rows":diff.rows,
                "changes":diff.changes, "inserted":diff.inserted, "deleted":diff.deleted,
                "text_stamps":[text_stamp(a), text_stamp(b)], "text_sizes":[a.len(), b.len()]});
            #[cfg(target_os = "linux")]
            let result = {
                let mut result = result;
                result["text_paths"] = json!(sources.each_ref().map(|source| source.path.as_ref()));
                result
            };
            Ok(result)
        }
        (Content::Image(a), Content::Image(b)) => {
            let canvas = ImageCanvas::new([a, b], alignment);
            let mut response = json!({"kind":"image", "names":names, "images":[image_payload(a)?, image_payload(b)?],
                "size":canvas.size, "offsets":canvas.offsets,
                "dimensions":[[a.width(), a.height()], [b.width(), b.height()]]});
            if image_metadata {
                let extended = [a.extended_range(), b.extended_range()];
                response["extended_range"] = json!(extended);
                if extended.contains(&true) {
                    response["hdr_previews"] = json!([
                        png(&canvas.render_preview(a, None, Some(0.0))?)?,
                        png(&canvas.render_preview(b, None, Some(0.0))?)?
                    ]);
                }
            }
            Ok(response)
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

pub(super) fn edits(
    pair: Pair,
    stamps: [String; 2],
    choices: Vec<MergePick>,
    ignore_line_edges: bool,
    #[cfg(target_os = "linux")] save: bool,
) -> Result<Value, String> {
    let sources = pair.read()?;
    let [a, b] = &sources;
    let (Some(a), Some(b)) = (a.as_text(), b.as_text()) else {
        return Err("The comparison inputs are no longer both text.".into());
    };
    if [text_stamp(a), text_stamp(b)] != stamps {
        return Err(
            "A comparison input changed. Reset the staged changes and reopen the current versions."
                .into(),
        );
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
    #[cfg(target_os = "linux")]
    if save {
        let written = crate::files::text_edits::save(&sources, outputs)?;
        return Ok(json!({"written":written}));
    }
    Ok(json!({"originals": [a, b], "outputs": outputs}))
}

pub(super) fn sources(pair: Pair, normalize_json: bool) -> Result<Value, String> {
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

pub(super) fn patch(pair: Pair) -> Result<Value, String> {
    let [a, b] = pair.read()?;
    let (left, right) = a
        .as_text()
        .zip(b.as_text())
        .ok_or("A patch requires two text files.")?;
    Ok(json!({"text":Diff::new(left,right,false).patch(&a.name,&b.name)}))
}

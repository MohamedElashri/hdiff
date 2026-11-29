use serde_json::{Value, json};

use super::inputs::{Input, MergePick};
use crate::files::Content;
use crate::text_diff::{Merge, MergeDraft, Part};

pub(super) fn resolve(
    a: Input,
    base: Option<Input>,
    b: Input,
    choices: Vec<MergePick>,
    draft: Option<MergeDraft>,
) -> Result<Value, String> {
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
    Ok(json!({"parts":parts,"unresolved":unresolved,"draft":draft,"regions":merge.view_regions()}))
}

pub(super) fn confirm(mut draft: MergeDraft) -> Result<Value, String> {
    if !draft.finish_review() {
        return Err("Resolve the draft overlap markers first.".into());
    }
    serde_json::to_value(draft).map_err(|e| e.to_string())
}

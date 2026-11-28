#[cfg(feature = "macos-bridge")]
use std::collections::BTreeMap;
use std::ops::Range;

use std::borrow::Cow;

use similar::{Algorithm, ChangeTag, DiffOp, DiffTag, TextDiff, capture_diff_slices};

pub const CONTEXT: usize = 3;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
pub enum Kind {
    Same,
    Modified,
    Removed,
    Added,
}

#[derive(Clone, Default)]
#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
pub struct Line {
    pub index: usize,
    pub text: String,
    pub emphasis: Vec<Range<usize>>,
}

#[derive(Clone)]
#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
pub struct Row {
    pub left: Option<Line>,
    pub right: Option<Line>,
    pub kind: Kind,
    pub change: Option<usize>,
}

#[derive(Clone)]
#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
pub struct Change {
    pub row: usize,
    pub left: Range<usize>,
    pub right: Range<usize>,
    pub kind: Kind,
}

#[derive(Default)]
pub struct Diff {
    pub rows: Vec<Row>,
    pub changes: Vec<Change>,
    pub left: Vec<String>,
    pub right: Vec<String>,
    pub inserted: usize,
    pub deleted: usize,
}

fn keys(lines: &[&str], ignore: bool) -> Vec<String> {
    lines
        .iter()
        .map(|line| {
            if ignore {
                line.chars()
                    .filter(|c| !c.is_whitespace() || *c == '\n' || *c == '\r')
                    .collect()
            } else {
                (*line).to_owned()
            }
        })
        .collect()
}

fn operations(left: &[&str], right: &[&str], ignore: bool) -> Vec<DiffOp> {
    if ignore {
        capture_diff_slices(Algorithm::Patience, &keys(left, true), &keys(right, true))
    } else {
        capture_diff_slices(Algorithm::Patience, left, right)
    }
}

fn span_ranges(a: &str, b: &str) -> (Vec<Range<usize>>, Vec<Range<usize>>) {
    let a = a.trim_end_matches(['\r', '\n']);
    let b = b.trim_end_matches(['\r', '\n']);
    if a.len() + b.len() > 12_000 {
        return (Vec::new(), Vec::new());
    }

    let diff = TextDiff::from_unicode_words(a, b);
    let mut offsets = [0, 0];
    let mut ranges: [Vec<Range<usize>>; 2] = [Vec::new(), Vec::new()];
    for item in diff.iter_all_changes() {
        let count = item.value().len();
        match item.tag() {
            ChangeTag::Equal => {
                offsets[0] += count;
                offsets[1] += count;
            }
            tag => {
                let side = usize::from(tag == ChangeTag::Insert);
                let range = offsets[side]..offsets[side] + count;
                if let Some(last) = ranges[side].last_mut()
                    && last.end == range.start
                {
                    last.end = range.end;
                } else {
                    ranges[side].push(range.clone());
                }
                offsets[side] = range.end;
            }
        }
    }
    let [a, b]: [Vec<Range<usize>>; 2] = ranges;
    (a, b)
}

impl Diff {
    pub fn new(left: &str, right: &str, ignore: bool) -> Self {
        Self::with_operations(left, right, |a, b| operations(a, b, ignore))
    }

    #[cfg(feature = "macos-bridge")]
    pub fn new_ignoring_line_edges(left: &str, right: &str) -> Self {
        Self::with_operations(left, right, |a, b| {
            let old: Vec<_> = a.iter().map(|line| line.trim()).collect();
            let new: Vec<_> = b.iter().map(|line| line.trim()).collect();
            capture_diff_slices(Algorithm::Patience, &old, &new)
        })
    }

    fn with_operations(
        left: &str,
        right: &str,
        compare: impl FnOnce(&[&str], &[&str]) -> Vec<DiffOp>,
    ) -> Self {
        let a: Vec<_> = left.split_inclusive('\n').collect();
        let b: Vec<_> = right.split_inclusive('\n').collect();
        let mut diff = Self {
            left: a.iter().map(|line| (*line).to_owned()).collect(),
            right: b.iter().map(|line| (*line).to_owned()).collect(),
            ..Default::default()
        };

        for op in compare(&a, &b) {
            let left = op.old_range();
            let right = op.new_range();
            let kind = match op.tag() {
                DiffTag::Equal => Kind::Same,
                DiffTag::Delete => Kind::Removed,
                DiffTag::Insert => Kind::Added,
                DiffTag::Replace => Kind::Modified,
            };
            let change = (kind != Kind::Same).then_some(diff.changes.len());
            if change.is_some() {
                diff.deleted += left.len();
                diff.inserted += right.len();
                diff.changes.push(Change {
                    row: diff.rows.len(),
                    left: left.clone(),
                    right: right.clone(),
                    kind,
                });
            }
            for offset in 0..left.len().max(right.len()) {
                let mut line_a = (offset < left.len()).then(|| Line {
                    index: left.start + offset,
                    text: a[left.start + offset].to_owned(),
                    emphasis: Vec::new(),
                });
                let mut line_b = (offset < right.len()).then(|| Line {
                    index: right.start + offset,
                    text: b[right.start + offset].to_owned(),
                    emphasis: Vec::new(),
                });
                if kind == Kind::Modified
                    && let (Some(a), Some(b)) = (&mut line_a, &mut line_b)
                {
                    (a.emphasis, b.emphasis) = span_ranges(&a.text, &b.text);
                }
                diff.rows.push(Row {
                    kind,
                    left: line_a,
                    right: line_b,
                    change,
                });
            }
        }
        diff
    }

    pub fn patch(&self, a: &str, b: &str) -> String {
        TextDiff::configure()
            .algorithm(Algorithm::Patience)
            .diff_lines(&self.left.concat(), &self.right.concat())
            .unified_diff()
            .context_radius(CONTEXT)
            .header(a, b)
            .to_string()
    }

    #[cfg(feature = "macos-bridge")]
    pub fn plan_edits(
        &self,
        choices: &BTreeMap<usize, Choice>,
    ) -> Result<[Option<String>; 2], String> {
        if choices.keys().any(|index| *index >= self.changes.len()) {
            return Err("A selected change is no longer in this comparison.".into());
        }
        let lines = [&self.left, &self.right];
        fn append_lines(output: &mut String, lines: &[String]) {
            for line in lines {
                if !output.is_empty() && !output.ends_with('\n') {
                    output.push('\n');
                }
                output.push_str(line);
            }
        }
        let mut outputs = [None, None];
        for side in 0..2 {
            let mut result = String::new();
            let mut cursor = 0;
            let mut applies = false;
            for (&index, &choice) in choices {
                let change = &self.changes[index];
                let ranges = [&change.left, &change.right];
                let picked = match choice {
                    Choice::A if side == 1 => [Some(0), None],
                    Choice::B if side == 0 => [Some(1), None],
                    Choice::AThenB => [Some(0), Some(1)],
                    Choice::BThenA => [Some(1), Some(0)],
                    Choice::Base | Choice::Neither => {
                        return Err("Choose A, B, or both versions.".into());
                    }
                    _ => continue,
                };
                let target = ranges[side];
                append_lines(&mut result, &lines[side][cursor..target.start]);
                for source in picked.into_iter().flatten() {
                    append_lines(&mut result, &lines[source][ranges[source].clone()]);
                }
                cursor = target.end;
                applies = true;
            }
            if applies {
                append_lines(&mut result, &lines[side][cursor..]);
                outputs[side] = Some(result);
            }
        }
        Ok(outputs)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
pub enum Choice {
    A,
    B,
    Base,
    AThenB,
    BThenA,
    Neither,
}

#[derive(Clone)]
#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
pub enum Part {
    Same(String),
    Review {
        a: String,
        base: Option<String>,
        b: String,
        choice: Option<Choice>,
    },
}

#[derive(Default)]
pub struct Merge {
    pub parts: Vec<Part>,
    #[cfg(feature = "macos-bridge")]
    inherited_sources: BTreeMap<usize, (usize, String)>,
}

#[cfg(feature = "macos-bridge")]
#[derive(serde::Serialize)]
pub struct MergeViewRegion<'a> {
    index: Option<usize>,
    a: &'a str,
    output: Cow<'a, str>,
    b: &'a str,
}

impl Part {
    fn selected_text(&self) -> Option<Cow<'_, str>> {
        match self {
            Self::Same(text) => Some(Cow::Borrowed(text)),
            Self::Review { a, base, b, choice } => match choice {
                Some(Choice::A) => Some(Cow::Borrowed(a)),
                Some(Choice::B) => Some(Cow::Borrowed(b)),
                Some(Choice::Base) => Some(Cow::Borrowed(base.as_deref().unwrap_or_default())),
                Some(Choice::AThenB) => Some(Cow::Owned(format!("{a}{b}"))),
                Some(Choice::BThenA) => Some(Cow::Owned(format!("{b}{a}"))),
                Some(Choice::Neither) => Some(Cow::Borrowed("")),
                None => None,
            },
        }
    }
}

#[derive(Clone)]
struct Edit {
    base: Range<usize>,
    replacement: Range<usize>,
    side: usize,
}

fn touches(range: &Range<usize>, next: &Range<usize>) -> bool {
    if range.is_empty() {
        next.start == range.start
    } else if next.is_empty() {
        next.start > range.start && next.start < range.end
    } else {
        next.start < range.end
    }
}

fn applying(base: &[&str], side: &[&str], edits: &[&Edit], range: Range<usize>) -> String {
    let mut result = String::new();
    let mut pos = range.start;
    for edit in edits {
        result.push_str(&base[pos..edit.base.start].concat());
        result.push_str(&side[edit.replacement.clone()].concat());
        pos = edit.base.end;
    }
    result.push_str(&base[pos..range.end].concat());
    result
}

impl Merge {
    pub fn two(left: &str, right: &str) -> Self {
        let a: Vec<_> = left.split_inclusive('\n').collect();
        let b: Vec<_> = right.split_inclusive('\n').collect();
        let parts = operations(&a, &b, false)
            .into_iter()
            .map(|op| {
                let left = a[op.old_range()].concat();
                if op.tag() == DiffTag::Equal {
                    Part::Same(left)
                } else {
                    Part::Review {
                        a: left,
                        base: None,
                        b: b[op.new_range()].concat(),
                        choice: None,
                    }
                }
            })
            .collect();
        Self {
            parts,
            #[cfg(feature = "macos-bridge")]
            inherited_sources: BTreeMap::new(),
        }
    }

    pub fn three(base: &str, left: &str, right: &str) -> Self {
        let base: Vec<_> = base.split_inclusive('\n').collect();
        let sides: [Vec<_>; 2] = [
            left.split_inclusive('\n').collect(),
            right.split_inclusive('\n').collect(),
        ];
        let mut edits = Vec::new();
        for (side, lines) in sides.iter().enumerate() {
            edits.extend(
                operations(&base, lines, false)
                    .into_iter()
                    .filter(|op| op.tag() != DiffTag::Equal)
                    .map(|op| Edit {
                        base: op.old_range(),
                        replacement: op.new_range(),
                        side,
                    }),
            );
        }
        edits.sort_by_key(|e| (e.base.start, e.base.end));
        let mut parts = Vec::new();
        #[cfg(feature = "macos-bridge")]
        let mut inherited_sources = BTreeMap::new();
        let mut pos = 0;
        let mut i = 0;
        while i < edits.len() {
            let start = i;
            let mut range = edits[i].base.clone();
            i += 1;
            while i < edits.len() && touches(&range, &edits[i].base) {
                range.end = range.end.max(edits[i].base.end);
                i += 1;
            }
            if pos < range.start {
                parts.push(Part::Same(base[pos..range.start].concat()));
            }
            let [a, b] = [0, 1].map(|side| {
                let active: Vec<_> = edits[start..i].iter().filter(|e| e.side == side).collect();
                applying(&base, &sides[side], &active, range.clone())
            });
            let original = base[range.clone()].concat();
            pos = range.end;
            if a == b {
                parts.push(Part::Same(a));
            } else if b == original {
                #[cfg(feature = "macos-bridge")]
                inherited_sources.insert(parts.len(), (1, b));
                parts.push(Part::Same(a));
            } else if a == original {
                #[cfg(feature = "macos-bridge")]
                inherited_sources.insert(parts.len(), (0, a));
                parts.push(Part::Same(b));
            } else {
                parts.push(Part::Review {
                    a,
                    base: Some(original),
                    b,
                    choice: None,
                });
            }
        }
        if pos < base.len() {
            parts.push(Part::Same(base[pos..].concat()));
        }
        Self {
            parts,
            #[cfg(feature = "macos-bridge")]
            inherited_sources,
        }
    }

    pub fn unresolved(&self) -> usize {
        self.parts
            .iter()
            .filter(|p| matches!(p, Part::Review { choice: None, .. }))
            .count()
    }

    pub fn result(&self) -> String {
        self.result_with_labels("A", "B")
    }

    #[cfg(feature = "macos-bridge")]
    pub fn view_regions(&self) -> Vec<MergeViewRegion<'_>> {
        self.parts
            .iter()
            .enumerate()
            .map(|(index, part)| {
                let output = part.selected_text().unwrap_or(Cow::Borrowed(""));
                match part {
                    Part::Same(text) => {
                        let mut sources = [text.as_str(); 2];
                        if let Some((side, original)) = self.inherited_sources.get(&index) {
                            sources[*side] = original;
                        }
                        let [a, b] = sources;
                        MergeViewRegion {
                            index: None,
                            a,
                            output,
                            b,
                        }
                    }
                    Part::Review { a, b, .. } => MergeViewRegion {
                        index: Some(index),
                        a,
                        output,
                        b,
                    },
                }
            })
            .collect()
    }

    fn result_with_labels(&self, left: &str, right: &str) -> String {
        let mut output = String::new();
        for part in &self.parts {
            if let Some(text) = part.selected_text() {
                output.push_str(&text);
            } else if let Part::Review { a, b, .. } = part {
                output.push_str(&format!("<<<<<<< {left}\n"));
                output.push_str(a);
                if !a.is_empty() && !a.ends_with('\n') {
                    output.push('\n');
                }
                output.push_str("=======\n");
                output.push_str(b);
                if !b.is_empty() && !b.ends_with('\n') {
                    output.push('\n');
                }
                output.push_str(&format!(">>>>>>> {right}\n"));
            }
        }
        output
    }
}

#[cfg_attr(feature = "macos-bridge", derive(serde::Serialize, serde::Deserialize))]
pub struct MergeDraft {
    pub text: String,
    pub needs_review: bool,
    generated: String,
}

impl MergeDraft {
    pub fn new(generated: String) -> Self {
        Self {
            text: generated.clone(),
            generated,
            needs_review: false,
        }
    }

    pub fn edited(&self) -> bool {
        self.text != self.generated
    }

    pub fn update(&mut self, generated: String) {
        if generated == self.generated {
            return;
        }
        if self.edited() {
            let replay = Merge::three(&self.generated, &self.text, &generated);
            self.needs_review |= replay.unresolved() != 0;
            self.text = replay.result_with_labels("Draft edits", "Updated merge");
        } else {
            self.text.clone_from(&generated);
        }
        self.generated = generated;
    }

    pub fn finish_review(&mut self) -> bool {
        if self
            .text
            .lines()
            .any(|line| matches!(line, "<<<<<<< Draft edits" | ">>>>>>> Updated merge"))
        {
            return false;
        }
        self.needs_review = false;
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn draft_replays_manual_edits_and_keeps_both_versions_on_overlap() {
        let mut draft = MergeDraft::new("original\nkeep\nbase\n".into());
        draft.text = "manual\nkeep\nbase\n".into();
        draft.update("original\nkeep\nchoice\n".into());
        assert_eq!(draft.text, "manual\nkeep\nchoice\n");
        assert!(!draft.needs_review);
        draft.update("updated\nkeep\nchoice\n".into());
        assert!(draft.needs_review);
        assert!(draft.text.contains("manual\n"));
        assert!(draft.text.contains("updated\n"));
        assert!(!draft.finish_review());
        draft.text = "manually combined\nkeep\nchoice\n".into();
        assert!(draft.finish_review());
    }

    #[test]
    fn whitespace_mode_preserves_the_original_lines_and_newline_presence() {
        let left = "éclair\t chaud\n";
        let right = "éclair chaud\n";
        assert_eq!(Diff::new(left, right, false).changes.len(), 1);
        let quiet = Diff::new(left, right, true);
        assert!(quiet.changes.is_empty());
        assert_eq!(quiet.left.concat(), left);
        assert_eq!(quiet.right.concat(), right);
        assert_eq!(Diff::new("a\n", "a", true).changes.len(), 1);
    }

    #[test]
    fn three_way_combines_independent_edits_and_applies_selected_conflict() {
        let base = "title\nold\nseparator\nlast\n";
        let a = "title\nleft\nseparator\nlast\n";
        let b = "title\nright\nseparator\nnew last\n";
        let mut merge = Merge::three(base, a, b);
        assert_eq!(merge.unresolved(), 1);
        assert!(merge.result().contains("<<<<<<< A\nleft\n"));
        for part in &mut merge.parts {
            if let Part::Review { choice, .. } = part {
                *choice = Some(Choice::AThenB);
            }
        }
        assert_eq!(merge.unresolved(), 0);
        assert_eq!(merge.result(), "title\nleft\nright\nseparator\nnew last\n");
    }

    #[test]
    fn three_way_handles_competing_insertions_and_identical_changes() {
        let a = "first\ninsert A\nsecond\n";
        let b = "first\ninsert B\nsecond\n";
        let base = "first\nsecond\n";
        let both = Merge::three(base, a, a);
        assert_eq!(both.unresolved(), 0);
        assert_eq!(both.result(), a);
        assert_eq!(Merge::three(base, a, b).unresolved(), 1);
    }

    #[cfg(feature = "macos-bridge")]
    #[test]
    fn merge_view_regions_preserve_all_three_documents() {
        let base = "head\na-old\nanchor-a\nconflict\nanchor-b\nb-old\ntail\n";
        let a = "head\na-new\nanchor-a\nleft\nanchor-b\nb-old\ntail\n";
        let b = "head\na-old\nanchor-a\nright\nanchor-b\nb-new\ntail\n";
        let mut merge = Merge::three(base, a, b);
        let pending = merge.view_regions();
        let conflict = pending
            .iter()
            .find(|region| region.index.is_some())
            .unwrap();
        let index = conflict.index.unwrap();
        assert!(conflict.output.is_empty());
        assert_eq!(pending.iter().map(|region| region.a).collect::<String>(), a);
        assert_eq!(pending.iter().map(|region| region.b).collect::<String>(), b);

        if let Part::Review { choice, .. } = &mut merge.parts[index] {
            *choice = Some(Choice::AThenB);
        }
        let output = merge
            .view_regions()
            .into_iter()
            .map(|region| region.output)
            .collect::<String>();
        assert_eq!(output, merge.result());
        assert!(output.contains("a-new\nanchor-a\nleft\nright\nanchor-b\nb-new\n"));
    }

    #[test]
    fn patch_has_standard_hunk_markers_and_refined_unicode_line() {
        let diff = Diff::new("keep\ncafé\n", "keep\ncafé ☕\n", false);
        let row = &diff.rows[1];
        assert_eq!(row.kind, Kind::Modified);
        let right = row.right.as_ref().unwrap();
        assert!(
            right
                .emphasis
                .iter()
                .any(|r| right.text[r.clone()].contains('☕'))
        );
        let patch = diff.patch("a.txt", "b.txt");
        assert!(patch.starts_with("--- a.txt\n+++ b.txt\n@@"));
        assert!(patch.contains("-café\n+café ☕\n"));
    }
}

use std::{ops::Range, sync::Arc, time::Duration};

use eframe::egui::{
    self, Align2, Color32, ColorImage, FontId, Pos2, Rect, RichText, ScrollArea, Sense, Stroke,
    TextureHandle, Ui, Vec2, pos2, text::LayoutJob, vec2,
};
pub use hdiff::images::ImageAlignment;
use hdiff::images::{ImageAsset, ImageCanvas, ImageMask};
use image::{Rgba, RgbaImage};

use crate::{
    Job,
    files::{Content, Source},
    text_diff::{CONTEXT, Diff, Kind, Line},
    theme::*,
};

#[derive(Clone, Copy, PartialEq, Eq, Default)]
pub enum TextView {
    #[default]
    Blocks,
    Fluid,
    Unified,
}

#[derive(Clone, Copy)]
enum DisplayRow {
    Aligned(usize),
    Fluid(Option<usize>, Option<usize>),
    Unified(usize, usize),
    Fold(usize),
}

impl DisplayRow {
    fn sources(self) -> [Option<usize>; 2] {
        match self {
            Self::Aligned(i) => [Some(i), Some(i)],
            Self::Fluid(a, b) => [a, b],
            Self::Unified(i, 0) => [Some(i), None],
            Self::Unified(i, _) => [None, Some(i)],
            Self::Fold(_) => [None, None],
        }
    }
}

fn equal_run(
    rows: &mut Vec<DisplayRow>,
    range: Range<usize>,
    collapse: bool,
    at_start: bool,
    at_end: bool,
) {
    let leading = if at_start { 0 } else { CONTEXT };
    let trailing = if at_end { 0 } else { CONTEXT };
    if collapse && range.len() > leading + trailing + 2 {
        rows.extend((range.start..range.start + leading).map(DisplayRow::Aligned));
        rows.push(DisplayRow::Fold(range.len() - leading - trailing));
        rows.extend((range.end - trailing..range.end).map(DisplayRow::Aligned));
    } else {
        rows.extend(range.map(DisplayRow::Aligned));
    }
}

fn display_rows(diff: &Diff, mode: TextView, collapse: bool) -> Vec<DisplayRow> {
    if mode == TextView::Fluid {
        let a: Vec<_> = diff
            .rows
            .iter()
            .enumerate()
            .filter_map(|(i, r)| r.left.as_ref().map(|_| i))
            .collect();
        let b: Vec<_> = diff
            .rows
            .iter()
            .enumerate()
            .filter_map(|(i, r)| r.right.as_ref().map(|_| i))
            .collect();
        return (0..a.len().max(b.len()))
            .map(|i| DisplayRow::Fluid(a.get(i).copied(), b.get(i).copied()))
            .collect();
    }
    let mut rows = Vec::new();
    let mut i = 0;
    while i < diff.rows.len() {
        let start = i;
        let change = diff.rows[i].change;
        while i < diff.rows.len() && diff.rows[i].change == change {
            i += 1;
        }
        if change.is_none() {
            equal_run(
                &mut rows,
                start..i,
                collapse,
                start == 0,
                i == diff.rows.len(),
            );
        } else if mode == TextView::Unified {
            rows.extend(
                (start..i)
                    .filter(|&j| diff.rows[j].left.is_some())
                    .map(|j| DisplayRow::Unified(j, 0)),
            );
            rows.extend(
                (start..i)
                    .filter(|&j| diff.rows[j].right.is_some())
                    .map(|j| DisplayRow::Unified(j, 1)),
            );
        } else {
            rows.extend((start..i).map(DisplayRow::Aligned));
        }
    }
    rows
}

pub struct TextOptions<'a> {
    pub view: TextView,
    pub wrap: bool,
    pub numbers: bool,
    pub collapse: bool,
    pub selected: Option<usize>,
    pub search: &'a str,
    pub search_row: Option<usize>,
    pub jump: Option<usize>,
    pub height: f32,
}

pub enum TextAction {
    Select(usize),
    Expand,
}

const ROW_H: f32 = 21.0;

#[derive(Default)]
pub struct TextLayout {
    options: Option<(TextView, bool)>,
    rows: Vec<DisplayRow>,
    positions: Vec<Option<usize>>,
    wrapped: Option<WrappedRows>,
}

struct WrappedRows {
    width: f32,
    scale: f32,
    numbers: bool,
    offsets: Vec<f32>,
}

fn text_pane_width(width: f32, full: bool) -> f32 {
    if full {
        width
    } else {
        (width - DIVIDER_WIDTH) * 0.5
    }
}

fn text_gutter(full: bool, numbers: bool) -> f32 {
    if !numbers {
        11.0
    } else if full {
        76.0
    } else {
        39.0
    }
}

impl TextLayout {
    fn prepare(&mut self, ui: &Ui, diff: &Diff, p: &TextOptions<'_>) {
        let options = (p.view, p.collapse && p.search.is_empty());
        if self.options != Some(options) {
            self.options = Some(options);
            self.rows = display_rows(diff, options.0, options.1);
            self.positions = vec![None; diff.rows.len()];
            for (position, row) in self.rows.iter().enumerate() {
                for i in row.sources().into_iter().flatten() {
                    self.positions[i].get_or_insert(position);
                }
            }
            self.wrapped = None;
        }
        if !p.wrap {
            return;
        }
        let width = ui.available_width().max(180.0);
        let scale = ui.ctx().pixels_per_point();
        if self.wrapped.as_ref().is_some_and(|wrap| {
            wrap.width == width && wrap.scale == scale && wrap.numbers == p.numbers
        }) {
            return;
        }
        let full = p.view == TextView::Unified;
        let line_width = text_pane_width(width, full) - text_gutter(full, p.numbers) - 31.0;
        let mut offsets = Vec::with_capacity(self.rows.len() + 1);
        offsets.push(0.0);
        for row in &self.rows {
            let [a, b] = row.sources();
            let mut lines = [
                a.and_then(|i| diff.rows[i].left.as_ref()),
                b.and_then(|i| diff.rows[i].right.as_ref()),
            ];
            if full && lines.iter().all(Option::is_some) {
                lines[1] = None;
            }
            let height = lines
                .into_iter()
                .flatten()
                .map(|line| {
                    let job = line_job(line, line_width, true, "", Color32::TRANSPARENT);
                    ui.painter().layout_job(job).size().y + 6.0
                })
                .fold(ROW_H, f32::max);
            offsets.push(offsets.last().unwrap() + height);
        }
        self.wrapped = Some(WrappedRows {
            width,
            scale,
            numbers: p.numbers,
            offsets,
        });
    }
}

pub fn text_rows(
    ui: &mut Ui,
    diff: &Diff,
    layout: &mut TextLayout,
    p: TextOptions<'_>,
) -> Option<TextAction> {
    if diff.rows.is_empty() {
        empty(ui, Icon::Text, "Both files are empty", "", p.height);
        return None;
    }
    if p.view != TextView::Unified {
        comparison_divider(ui, p.height);
    }
    layout.prepare(ui, diff, &p);
    let rows = &layout.rows;
    let offsets = layout
        .wrapped
        .as_ref()
        .filter(|_| p.wrap)
        .map(|wrap| wrap.offsets.as_slice());
    let jump = p
        .jump
        .and_then(|target| layout.positions.get(target).copied().flatten());
    let mut scroll = ScrollArea::vertical()
        .id_salt("text_rows")
        .max_height(p.height)
        .auto_shrink([false, false]);
    if let Some(i) = jump {
        let first = i.saturating_sub(3);
        let y = offsets.map_or(first as f32 * ROW_H, |offsets| {
            offsets[first].max(offsets[i] - p.height * 0.25)
        });
        scroll = scroll.vertical_scroll_offset(y);
    }
    let mut action = None;
    let render = |ui: &mut Ui, range: Range<usize>, action: &mut Option<TextAction>| {
        ui.spacing_mut().item_spacing.y = 0.0;
        let width = ui.available_width().max(180.0);
        for i in range {
            let item = rows[i];
            let (a, b, fold, full) = match item {
                DisplayRow::Aligned(j) if p.view == TextView::Unified => {
                    (Some(j), Some(j), None, true)
                }
                DisplayRow::Aligned(j) => (Some(j), Some(j), None, false),
                DisplayRow::Fluid(a, b) => (a, b, None, false),
                DisplayRow::Unified(j, 0) => (Some(j), None, None, true),
                DisplayRow::Unified(j, _) => (None, Some(j), None, true),
                DisplayRow::Fold(n) => (None, None, Some(n), p.view == TextView::Unified),
            };
            if let Some(n) = fold {
                let (r, resp) = ui.allocate_exact_size(vec2(width, ROW_H), Sense::click());
                let painter = ui.painter();
                painter.rect_filled(r, 0, if resp.hovered() { SOFT } else { PAGE });
                painter.text(
                    r.center(),
                    Align2::CENTER_CENTER,
                    format!("Show {n} unchanged lines"),
                    FontId::proportional(12.0),
                    ACCENT,
                );
                if resp.clicked() {
                    *action = Some(TextAction::Expand);
                }
                continue;
            }

            let line_a = a.and_then(|j| diff.rows[j].left.as_ref());
            let line_b = b.and_then(|j| diff.rows[j].right.as_ref());
            let line_w = text_pane_width(width, full);
            let mut lines = [line_a, line_b];
            if full && lines.iter().all(Option::is_some) {
                lines[1] = None;
            }
            let gutter = text_gutter(full, p.numbers);
            let galleys = lines.map(|line| {
                line.map(|line| {
                    let job = line_job(
                        line,
                        line_w - gutter - 31.0,
                        p.wrap,
                        p.search,
                        if line_a.is_some_and(|a| std::ptr::eq(a, line)) {
                            REMOVE_HI
                        } else {
                            ADD_HI
                        },
                    );
                    ui.painter().layout_job(job)
                })
            });
            let height = offsets.map_or(ROW_H, |offsets| offsets[i + 1] - offsets[i]);
            let (r, resp) = ui.allocate_exact_size(vec2(width, height), Sense::click());

            let left = Rect::from_min_size(r.min, vec2(line_w, height));
            let right =
                Rect::from_min_size(r.right_top() - vec2(line_w, 0.0), vec2(line_w, height));
            for (side, (index, rect)) in [(a, left), (b, right)].into_iter().enumerate() {
                if full && ((side == 0 && a.is_none()) || (side == 1 && a.is_some())) {
                    continue;
                }
                let row_index = index;
                let row = index.map(|j| &diff.rows[j]);
                let actual = [line_a, line_b][side];
                let kind = row.map_or(Kind::Same, |row| row.kind);
                let active_change = row
                    .and_then(|row| row.change)
                    .filter(|idx| Some(*idx) == p.selected);
                let found = p.search_row.is_some() && p.search_row == row_index;
                let changed = kind != Kind::Same && actual.is_some();
                let fill = if changed {
                    if side == 0 { REMOVE_BG } else { ADD_BG }
                } else if kind != Kind::Same && !full {
                    PAGE
                } else {
                    PAPER
                };
                let painter = ui.painter().with_clip_rect(rect.intersect(ui.clip_rect()));
                painter.rect_filled(rect, 0, fill);
                if changed && (active_change.is_some() || found) {
                    let accent = if side == 0 { REMOVE } else { ADD };
                    painter.rect_filled(
                        Rect::from_min_size(rect.left_top(), vec2(3.0, height)),
                        0,
                        accent,
                    );
                }
                if found {
                    painter.rect_stroke(
                        rect.shrink(0.5),
                        0,
                        Stroke::new(1.0_f32, ACCENT),
                        egui::StrokeKind::Inside,
                    );
                }
                if p.numbers {
                    let numbers = if full {
                        vec![(line_a, 34.0), (line_b, 69.0)]
                    } else {
                        vec![(actual, 34.0)]
                    };
                    for (line, x) in numbers {
                        if let Some(line) = line {
                            painter.text(
                                rect.left_top() + vec2(x, ROW_H * 0.5),
                                Align2::RIGHT_CENTER,
                                (line.index + 1).to_string(),
                                FontId::monospace(11.0),
                                MUTED,
                            );
                        }
                    }
                    painter.line_segment(
                        [
                            rect.left_top() + vec2(gutter + 4.0, 0.0),
                            rect.left_bottom() + vec2(gutter + 4.0, 0.0),
                        ],
                        Stroke::new(1.0_f32, BORDER.gamma_multiply(0.76)),
                    );
                }
                if changed {
                    let color = if side == 0 { REMOVE } else { ADD };
                    painter.text(
                        rect.left_top() + vec2(gutter + 17.0, ROW_H * 0.5),
                        Align2::CENTER_CENTER,
                        if side == 0 { "−" } else { "+" },
                        FontId::monospace(13.0),
                        color,
                    );
                }
                if let Some(galley) = &galleys[side] {
                    painter.galley(
                        rect.left_top()
                            + vec2(gutter + 29.0, ((ROW_H - galley.size().y) * 0.5).max(3.0)),
                        galley.clone(),
                        INK,
                    );
                }
            }
            if !full {
                let mid = Rect::from_min_max(left.right_top(), right.left_bottom());
                let pp = ui.painter();
                pp.rect_filled(mid, 0, PAGE);
                pp.line_segment(
                    [mid.left_top(), mid.left_bottom()],
                    Stroke::new(1.0_f32, BORDER),
                );
                pp.line_segment(
                    [mid.right_top(), mid.right_bottom()],
                    Stroke::new(1.0_f32, BORDER),
                );
                if let (Some(j), Some(k)) = (a, b)
                    && j == k
                    && let Some(change) = diff.rows[j].change
                {
                    let first = diff.changes[change].row == j;
                    let last = diff
                        .rows
                        .get(j + 1)
                        .is_none_or(|r| r.change != Some(change));
                    let tint = match diff.rows[j].kind {
                        Kind::Added => ADD,
                        Kind::Removed => REMOVE,
                        _ => ACCENT,
                    };
                    let active = p.selected == Some(change);
                    let stroke = Stroke::new(if active { 2.0_f32 } else { 1.0_f32 }, tint);
                    let x = mid.center().x;
                    let top = if first { mid.center().y } else { mid.top() };
                    let bottom = if last { mid.center().y } else { mid.bottom() };
                    if bottom > top {
                        pp.vline(x, top..=bottom, stroke);
                    }
                    if first {
                        pp.circle_filled(mid.center(), if active { 3.5 } else { 2.5 }, tint);
                    }
                }
            }
            if resp.clicked() {
                let side_b = resp
                    .interact_pointer_pos()
                    .is_some_and(|pos| pos.x > r.center().x);
                let index = if side_b { b.or(a) } else { a.or(b) };
                if let Some(change) = index.and_then(|j| diff.rows[j].change) {
                    *action = Some(TextAction::Select(change));
                }
            }
        }
    };
    if let Some(offsets) = offsets {
        scroll.show_viewport(ui, |ui, viewport| {
            let start = offsets
                .partition_point(|&y| y <= viewport.min.y)
                .saturating_sub(2)
                .min(rows.len());
            let end = offsets
                .partition_point(|&y| y < viewport.max.y)
                .saturating_add(1)
                .min(rows.len());
            ui.set_min_height(*offsets.last().unwrap());
            ui.add_space(offsets[start]);
            render(ui, start..end, &mut action);
        });
    } else {
        scroll.show_rows(ui, ROW_H, rows.len(), |ui, range| {
            render(ui, range, &mut action)
        });
    }
    action
}

fn line_job(line: &Line, width: f32, wrap: bool, search: &str, emphasis: Color32) -> LayoutJob {
    let text = line.text.trim_end_matches(['\r', '\n']);
    let mut cuts = vec![0, text.len()];
    let search_ranges: Vec<_> = if search.is_empty() {
        Vec::new()
    } else {
        text.match_indices(search)
            .map(|(i, t)| i..i + t.len())
            .collect()
    };
    for r in line.emphasis.iter().chain(search_ranges.iter()) {
        cuts.push(r.start);
        cuts.push(r.end);
    }
    cuts.sort_unstable();
    cuts.dedup();
    let mut job = LayoutJob::default();
    if wrap {
        job.wrap.max_width = width.max(40.0);
    }
    for span in cuts.windows(2) {
        let i = span[0];
        let bg = if search_ranges.iter().any(|r| r.contains(&i)) {
            SEARCH_HI
        } else if line.emphasis.iter().any(|r| r.contains(&i)) {
            emphasis
        } else {
            Color32::TRANSPARENT
        };
        job.append(
            &text[i..span[1]].replace('\t', "    "),
            0.0,
            egui::TextFormat {
                font_id: FontId::monospace(13.0),
                color: INK,
                background: bg,
                ..Default::default()
            },
        );
    }
    job
}

pub fn empty(ui: &mut Ui, symbol: Icon, title: &str, instruction: &str, height: f32) {
    let (r, _) = ui.allocate_exact_size(
        vec2(ui.available_width(), height.max(120.0)),
        Sense::hover(),
    );
    let p = ui.painter();
    let center = r.center() - vec2(0.0, 25.0);
    p.rect_filled(Rect::from_center_size(center, Vec2::splat(44.0)), 11, SOFT);
    icon(p, center, symbol, ACCENT);
    p.text(
        center + vec2(0., 42.),
        Align2::CENTER_CENTER,
        title,
        FontId::proportional(18.0),
        INK,
    );
    if !instruction.is_empty() {
        p.text(
            center + vec2(0., 66.),
            Align2::CENTER_CENTER,
            instruction,
            FontId::proportional(13.0),
            MUTED,
        );
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Default)]
pub enum ImageView {
    #[default]
    Two,
    One,
    Split,
    Difference,
}

type MaskKey = (ImageAlignment, bool);
type PendingMask = (MaskKey, Option<Job<Result<ImageMask, String>>>);

pub struct ImageState {
    pub mode: ImageView,
    pub side: usize,
    pub blink: bool,
    pub blink_ms: u64,
    pub split: f32,
    pub zoom: f32,
    pub opacity: f32,
    pub absolute: bool,
    pub vertical: bool,
    pub inspect: bool,
    pub alignment: ImageAlignment,
    pub changed: u64,
    pub total: u64,
    pub pixel: Option<String>,
    pan: Vec2,
    textures: Option<[TextureHandle; 2]>,
    mask: Option<TextureHandle>,
    mask_key: Option<MaskKey>,
    pending_mask: Option<PendingMask>,
    pub mask_error: Option<String>,
}

impl Default for ImageState {
    fn default() -> Self {
        Self {
            mode: ImageView::Two,
            side: 0,
            blink: false,
            blink_ms: 500,
            split: 0.5,
            zoom: 1.0,
            opacity: 0.72,
            absolute: true,
            vertical: true,
            inspect: false,
            alignment: ImageAlignment::Center,
            changed: 0,
            total: 0,
            pixel: None,
            pan: Vec2::ZERO,
            textures: None,
            mask: None,
            mask_key: None,
            pending_mask: None,
            mask_error: None,
        }
    }
}

fn color_image(im: &RgbaImage) -> ColorImage {
    ColorImage::from_rgba_unmultiplied([im.width() as usize, im.height() as usize], im.as_raw())
}

impl ImageState {
    pub fn clear(&mut self) {
        self.textures = None;
        self.mask = None;
        self.mask_key = None;
        self.pending_mask = None;
        self.mask_error = None;
        self.changed = 0;
        self.total = 0;
        self.pixel = None;
    }

    pub fn reset_zoom(&mut self) {
        self.zoom = 1.0;
        self.pan = Vec2::ZERO;
    }

    fn update_mask(
        &mut self,
        ctx: &egui::Context,
        images: [&Arc<ImageAsset>; 2],
        canvas: ImageCanvas,
    ) {
        let key = (self.alignment, self.absolute);
        if self.mask_key != Some(key) {
            self.mask = None;
            self.mask_error = None;
            self.changed = 0;
            self.total = 0;
            self.mask_key = None;
        }
        if let Some((pending_key, job)) = &mut self.pending_mask
            && let Some(result) = Job::take(job)
        {
            if *pending_key == key {
                self.mask_key = Some(key);
                match result {
                    Ok(mask) => {
                        self.changed = mask.changed;
                        self.total = mask.compared;
                        self.mask = Some(ctx.load_texture(
                            "image difference",
                            color_image(&mask.pixels),
                            egui::TextureOptions::NEAREST,
                        ));
                    }
                    Err(error) => self.mask_error = Some(error),
                }
            }
            self.pending_mask = None;
        }
        if self.mode == ImageView::Difference
            && self.mask_key != Some(key)
            && self.pending_mask.is_none()
        {
            let [a, b] = images.map(Arc::clone);
            self.pending_mask = Some((
                key,
                Some(Job::start(ctx, move || canvas.difference([&a, &b], key.1))),
            ));
        }
    }

    pub fn render(&mut self, ui: &mut Ui, images: [&Arc<ImageAsset>; 2], height: f32) {
        let [a, b] = images;
        let coordinates = ImageCanvas::new([a, b], self.alignment);
        let [w, h] = coordinates.size;
        let canvas = vec2(w as f32, h as f32);
        let ctx = ui.ctx().clone();
        if self.textures.is_none() {
            self.textures = Some(images.map(|image| {
                ctx.load_texture(
                    "comparison image",
                    color_image(image),
                    egui::TextureOptions::NEAREST,
                )
            }));
        }
        self.update_mask(&ctx, images, coordinates);

        let (area, response) = ui.allocate_exact_size(
            vec2(ui.available_width(), height.max(140.0)),
            Sense::click_and_drag(),
        );
        let p = ui.painter().with_clip_rect(area);
        p.rect_filled(area, 0, PAPER);
        if response.hovered() {
            let movement = ctx.input(|i| i.raw_scroll_delta.y);
            if movement != 0.0 {
                self.zoom = (self.zoom * (movement * 0.002).exp()).clamp(0.2, 16.0);
            }
        }
        if response.dragged() {
            if self.mode == ImageView::Split
                && let Some(pos) = response.interact_pointer_pos()
            {
                self.split = if self.vertical {
                    (pos.x - area.left()) / area.width()
                } else {
                    (pos.y - area.top()) / area.height()
                }
                .clamp(0.0, 1.0);
            } else {
                self.pan += response.drag_delta();
            }
        }
        if response.double_clicked() {
            self.reset_zoom();
        }
        let side = if self.blink && self.mode == ImageView::One {
            ctx.request_repaint_after(Duration::from_millis(30));
            ((ctx.input(|i| i.time) * 1000.0) as u64 / self.blink_ms % 2) as usize
        } else {
            self.side
        };
        let textures = self.textures.as_ref().unwrap();
        let uv = Rect::from_min_max(Pos2::ZERO, pos2(1.0, 1.0));
        let mut boxes = [area; 2];
        if self.mode == ImageView::Two {
            if self.vertical {
                boxes[0].set_right(area.center().x - 1.0);
                boxes[1].set_left(area.center().x + 1.0);
            } else {
                boxes[0].set_bottom(area.center().y - 1.0);
                boxes[1].set_top(area.center().y + 1.0);
            }
        }
        let geometry = |pane: Rect| {
            let available = pane.size() - vec2(40.0, 48.0);
            let scale = (available.x / canvas.x)
                .min(available.y / canvas.y)
                .max(0.01)
                * self.zoom;
            (
                Rect::from_center_size(pane.center() + self.pan, canvas * scale),
                scale,
            )
        };
        let [ag, bg] = boxes.map(geometry);
        let clipped_image = |index: usize, geometry: (Rect, f32), clip: Rect| {
            let rect = Rect::from_min_size(
                geometry.0.min
                    + vec2(
                        coordinates.offsets[index][0] as f32,
                        coordinates.offsets[index][1] as f32,
                    ) * geometry.1,
                vec2(images[index].width() as f32, images[index].height() as f32) * geometry.1,
            );
            p.with_clip_rect(clip)
                .image(textures[index].id(), rect, uv, Color32::WHITE);
        };
        let backdrop = |geometry: (Rect, f32), clip: Rect| {
            let r = geometry.0.intersect(clip);
            let pp = p.with_clip_rect(r);
            pp.rect_filled(r, 0, PAGE);
            let step = 12.0;
            for y in 0..(r.height() / step).ceil() as i32 {
                for x in 0..(r.width() / step).ceil() as i32 {
                    if (x + y) % 2 == 0 {
                        pp.rect_filled(
                            Rect::from_min_size(
                                r.min + vec2(x as f32 * step, y as f32 * step),
                                Vec2::splat(step),
                            ),
                            0,
                            TOOLBAR,
                        );
                    }
                }
            }
        };
        backdrop(ag, boxes[0]);
        match self.mode {
            ImageView::Two => {
                backdrop(bg, boxes[1]);
                clipped_image(0, ag, boxes[0]);
                clipped_image(1, bg, boxes[1]);
                for (i, r) in boxes.into_iter().enumerate() {
                    let tag = Rect::from_min_size(r.min + vec2(12.0, 12.0), Vec2::splat(24.0));
                    p.rect_filled(tag, 5, TOOLBAR);
                    p.text(
                        tag.center(),
                        Align2::CENTER_CENTER,
                        if i == 0 { "A" } else { "B" },
                        FontId::monospace(12.0),
                        INK,
                    );
                }
            }
            ImageView::One => clipped_image(side, ag, area),
            ImageView::Split => {
                let mut leading = area;
                let mut trailing = area;
                let line = if self.vertical {
                    let divider = egui::lerp(area.x_range(), self.split);
                    leading.set_right(divider);
                    trailing.set_left(divider);
                    [pos2(divider, area.top()), pos2(divider, area.bottom())]
                } else {
                    let divider = egui::lerp(area.y_range(), self.split);
                    leading.set_bottom(divider);
                    trailing.set_top(divider);
                    [pos2(area.left(), divider), pos2(area.right(), divider)]
                };
                clipped_image(0, ag, leading);
                clipped_image(1, ag, trailing);
                p.line_segment(line, Stroke::new(2.0_f32, Color32::WHITE));
                p.circle_filled(line[0].lerp(line[1], 0.5), 6.5, Color32::WHITE);
            }
            ImageView::Difference => {
                clipped_image(side, ag, area);
                let opacity = (255.0 * self.opacity) as u8;
                if let Some(mask) = &self.mask {
                    p.image(mask.id(), ag.0, uv, Color32::from_white_alpha(opacity));
                } else if self.pending_mask.is_some() {
                    p.text(
                        area.center_top() + vec2(0.0, 16.0),
                        Align2::CENTER_CENTER,
                        "Calculating difference…",
                        FontId::proportional(13.0),
                        INK,
                    );
                }
            }
        }
        self.pixel = None;
        if self.inspect
            && let Some(pos) = response.hover_pos()
        {
            let (bounds, factor) = if self.mode == ImageView::Two && boxes[1].contains(pos) {
                bg
            } else {
                ag
            };
            if bounds.contains(pos) {
                let relative = (pos - bounds.min) / factor;
                let [x, y] = [relative.x as u32, relative.y as u32];
                let format = |value: Option<[u8; 4]>| {
                    value
                        .map(|[r, g, b, a]| format!("#{r:02X}{g:02X}{b:02X}{a:02X}"))
                        .unwrap_or_else(|| "outside image".into())
                };
                self.pixel = Some(format!(
                    "({x}, {y})   A {}   B {}",
                    format(coordinates.pixel(a, 0, x, y)),
                    format(coordinates.pixel(b, 1, x, y))
                ));
                p.line_segment(
                    [pos - vec2(8., 0.), pos + vec2(8., 0.)],
                    Stroke::new(1.0_f32, Color32::WHITE),
                );
                p.line_segment(
                    [pos - vec2(0., 8.), pos + vec2(0., 8.)],
                    Stroke::new(1.0_f32, Color32::WHITE),
                );
            }
        }
    }
}

pub fn image_sample() -> [Source; 2] {
    [false, true].map(|later| {
        let mut img = RgbaImage::new(760, 510);
        for (x, y, pixel) in img.enumerate_pixels_mut() {
            let x = x as f32;
            let y = y as f32;
            let shades: [u8; 4] = if (x - 528.0 - if later { 17.0 } else { 0.0 }).powi(2)
                + (y - 154.0).powi(2)
                < 60.0_f32.powi(2)
            {
                if later {
                    [254, 180, 109, 255]
                } else {
                    [253, 193, 128, 255]
                }
            } else if y > 348.0 + (x * 0.015).sin() * 25.0 + x * 0.04 {
                [57, 59, 109, 255]
            } else if y > 317.0 + (x * 0.012 + 2.1).cos() * 46.0 + x * 0.032 {
                [89, 78, 133, 255]
            } else if y > 268.0 + (x * 0.014).sin() * 38.0 + x * 0.035 {
                [120, 100, 158, 255]
            } else {
                let t = y / 510.0;
                [
                    (219.0 + 31.0 * t) as u8,
                    (180.0 - 32.0 * t) as u8,
                    (219.0 - 31.0 * t) as u8,
                    255,
                ]
            };
            *pixel = Rgba(shades);
        }
        Source {
            name: if later {
                "dusk-revised.png"
            } else {
                "dusk.png"
            }
            .into(),
            path: None,
            content: Content::Image(Arc::new(img.into())),
        }
    })
}

pub fn binary(ui: &mut Ui, a: &[u8], b: &[u8], height: f32) {
    let same = a == b;
    let mismatch = a
        .iter()
        .zip(b)
        .position(|(l, r)| l != r)
        .unwrap_or(a.len().min(b.len()));
    let summary = if same {
        format!("{} bytes on both sides", a.len())
    } else {
        format!(
            "A {} bytes   /   B {} bytes   /   First difference at byte {}",
            a.len(),
            b.len(),
            mismatch + 1
        )
    };
    ui.vertical_centered(|ui| {
        ui.add_space((height * 0.30).max(20.0));
        heading(
            ui,
            if same {
                "Identical binary files"
            } else {
                "Binary files differ"
            },
            21.0,
        );
        small(ui, summary);
        if !same {
            let span = mismatch.saturating_sub(4)..mismatch.saturating_add(12);
            for (side, data) in [a, b].into_iter().enumerate() {
                let value = data
                    .get(span.start..span.end.min(data.len()))
                    .unwrap_or_default();
                let bytes = value
                    .iter()
                    .map(|byte| format!("{byte:02X}"))
                    .collect::<Vec<_>>()
                    .join(" ");
                ui.label(
                    RichText::new(format!("{}  {bytes}", if side == 0 { "A" } else { "B" }))
                        .monospace()
                        .color(if side == 0 { REMOVE } else { ADD }),
                );
            }
        }
    });
}

#[cfg(test)]
mod comparison_view_tests {
    use super::*;

    #[test]
    fn image_alignment_uses_the_same_coordinates_for_mask_and_pixel_inspection() {
        let left = RgbaImage::from_pixel(3, 3, Rgba([10, 20, 30, 255]));
        let right = RgbaImage::from_pixel(1, 1, Rgba([10, 20, 34, 255]));
        let canvas = ImageCanvas::new([&left, &right], ImageAlignment::Center);
        assert_eq!(canvas.offsets, [[0, 0], [1, 1]]);
        assert_eq!(canvas.pixel(&right, 1, 0, 0), None);
        assert_eq!(canvas.pixel(&right, 1, 1, 1), Some([10, 20, 34, 255]));
        let mask = canvas.difference([&left, &right], false).unwrap();
        assert_eq!(mask.compared, 9);
        assert_eq!(mask.changed, 9);
        assert_eq!(mask.pixels.get_pixel(1, 1).0[3], 4);
        assert_eq!(mask.pixels.get_pixel(0, 0).0[3], 255);
        let corner = ImageCanvas::new([&left, &right], ImageAlignment::BottomRight);
        assert_eq!(corner.offsets[1], [2, 2]);
        let mask = corner.difference([&left, &right], true).unwrap();
        assert_eq!(mask.pixels.get_pixel(2, 2).0[3], 255);
    }

    #[test]
    fn difference_mask_is_built_only_when_requested() {
        let a = Arc::new(ImageAsset::from(RgbaImage::from_pixel(
            3,
            2,
            Rgba([10, 20, 30, 255]),
        )));
        let b = Arc::new(ImageAsset::from(RgbaImage::from_pixel(
            1,
            1,
            Rgba([10, 20, 30, 255]),
        )));
        let ctx = egui::Context::default();
        let mut state = ImageState::default();
        let draw = |state: &mut ImageState| {
            let _ = ctx.run(egui::RawInput::default(), |ctx| {
                egui::CentralPanel::default().show(ctx, |ui| state.render(ui, [&a, &b], 200.0));
            });
        };
        draw(&mut state);
        assert!(state.pending_mask.is_none());
        assert!(state.mask.is_none());
        state.mode = ImageView::Difference;
        draw(&mut state);
        assert!(state.pending_mask.is_some());
        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        while state.mask.is_none() {
            assert!(std::time::Instant::now() < deadline);
            std::thread::sleep(Duration::from_millis(2));
            draw(&mut state);
        }
        assert_eq!((state.changed, state.total), (5, 6));
    }

    #[test]
    fn wrapped_hunk_jump_uses_measured_rows() {
        let prefix = (0..100)
            .map(|i| format!("Line {i} {}\n", "wrapping text ".repeat(18)))
            .collect::<String>();
        let left = format!("{prefix}removed target\n");
        let right = format!("{prefix}inserted target\n");
        let diff = Diff::new(&left, &right, false);
        let mut layout = TextLayout::default();
        let ctx = egui::Context::default();
        let target = diff.changes[0].row;
        let output = ctx.run(
            egui::RawInput {
                screen_rect: Some(Rect::from_min_size(Pos2::ZERO, vec2(420.0, 250.0))),
                ..Default::default()
            },
            |ctx| {
                egui::CentralPanel::default().show(ctx, |ui| {
                    ui.spacing_mut().item_spacing.y = 0.0;
                    text_rows(
                        ui,
                        &diff,
                        &mut layout,
                        TextOptions {
                            view: TextView::Blocks,
                            wrap: true,
                            numbers: true,
                            collapse: false,
                            selected: Some(0),
                            search: "",
                            search_row: None,
                            jump: Some(target),
                            height: 220.0,
                        },
                    );
                });
            },
        );
        let position = layout.positions[target].unwrap();
        let offsets = &layout.wrapped.as_ref().unwrap().offsets;
        assert!(offsets[position] > position as f32 * ROW_H * 2.0);
        assert!(output.shapes.iter().any(|shape| match &shape.shape {
            egui::epaint::Shape::Text(text) => {
                text.galley.text() == "inserted target"
                    && shape
                        .clip_rect
                        .contains(text.pos + text.galley.size() * 0.5)
            }
            _ => false,
        }));
    }
}

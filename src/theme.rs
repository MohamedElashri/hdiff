use eframe::egui::{
    self, Align2, Color32, FontId, Pos2, Rect, Response, RichText, Sense, Stroke, Ui, pos2, vec2,
};

pub const PAPER: Color32 = Color32::from_rgb(20, 26, 34);
pub const PAGE: Color32 = Color32::from_rgb(25, 34, 44);
pub const TOOLBAR: Color32 = Color32::from_rgb(33, 45, 57);
pub const BORDER: Color32 = Color32::from_rgb(53, 68, 81);
pub const INK: Color32 = Color32::from_rgb(223, 232, 238);
pub const MUTED: Color32 = Color32::from_rgb(159, 179, 194);
pub const ACCENT: Color32 = Color32::from_rgb(126, 211, 232);
pub const SOFT: Color32 = Color32::from_rgb(42, 68, 83);
pub const REMOVE: Color32 = Color32::from_rgb(247, 157, 151);
pub const REMOVE_BG: Color32 = Color32::from_rgb(53, 35, 43);
pub const REMOVE_HI: Color32 = Color32::from_rgb(122, 59, 65);
pub const ADD: Color32 = Color32::from_rgb(133, 218, 178);
pub const ADD_BG: Color32 = Color32::from_rgb(29, 54, 48);
pub const ADD_HI: Color32 = Color32::from_rgb(43, 103, 77);
pub const SEARCH_HI: Color32 = Color32::from_rgb(115, 82, 29);
pub const DIVIDER_WIDTH: f32 = 29.0;

#[derive(Clone, Copy)]
pub enum Icon {
    Logo,
    Text,
    Image,
    Folder,
    Merge,
    Git,
    Plus,
    Open,
    Search,
    Swap,
    Up,
    Down,
    Back,
    Export,
    Split,
    Check,
    Play,
    Pause,
    File,
    Sidebar,
    Settings,
}

pub fn icon(p: &egui::Painter, center: Pos2, symbol: Icon, color: Color32) {
    let s = Stroke::new(1.55_f32, color);
    let at = |x, y| center + vec2(x, y);
    let line = |a: (f32, f32), b: (f32, f32)| {
        p.line_segment([at(a.0, a.1), at(b.0, b.1)], s);
    };
    let poly = |points: &[(f32, f32)]| {
        p.add(egui::Shape::line(
            points.iter().map(|&(x, y)| at(x, y)).collect(),
            s,
        ));
    };
    let outline = |a: (f32, f32), b: (f32, f32), corner| {
        p.rect_stroke(
            Rect::from_min_max(at(a.0, a.1), at(b.0, b.1)),
            corner,
            s,
            egui::StrokeKind::Inside,
        );
    };
    match symbol {
        Icon::Logo => {
            poly(&[(-5.5, 5.), (-5.5, -5.), (-2., -5.), (-2., 2.)]);
            poly(&[(1.5, -2.), (1.5, 5.), (5.5, 5.), (5.5, -5.)]);
        }
        Icon::Text => {
            line((-6., -5.), (6., -5.));
            line((-6., 0.), (3., 0.));
            line((-6., 5.), (6., 5.));
        }
        Icon::Image => {
            outline((-7.5, -6.5), (7.5, 6.5), 2);
            p.circle_filled(at(-3., -2.5), 1.2, color);
            poly(&[(-6., 4.), (-2., 1.), (1., 3.), (4., -1.), (6., 1.)]);
        }
        Icon::Folder => {
            poly(&[
                (-7.5, 5.5),
                (-7.5, -5.),
                (-2., -5.),
                (-0.5, -3.),
                (7., -3.),
                (7., 5.5),
                (-7.5, 5.5),
            ]);
        }
        Icon::Merge | Icon::Git => {
            line((-4., -4.), (-4., 4.));
            poly(&[
                (4.5, -4.),
                (4.5, 0.),
                (
                    -4.,
                    if matches!(symbol, Icon::Merge) {
                        3.
                    } else {
                        0.
                    },
                ),
            ]);
            for (x, y) in [(-4., -5.), (-4., 5.), (4.5, -5.)] {
                p.circle_filled(at(x, y), 1.8, color);
            }
        }
        Icon::Plus => {
            line((-5., 0.), (5., 0.));
            line((0., -5.), (0., 5.));
        }
        Icon::Open => {
            poly(&[(-7., 5.), (-7., -5.), (-2., -5.), (0., -3.), (6., -3.)]);
            poly(&[(-7., 5.), (-4., -1.), (7., -1.), (5., 5.), (-7., 5.)]);
        }
        Icon::Search => {
            p.circle_stroke(at(-1., -1.), 4.5, s);
            line((2.5, 2.5), (6., 6.));
        }
        Icon::Swap => {
            poly(&[(-6., -3.), (6., -3.), (3., -6.)]);
            poly(&[(6., 3.), (-6., 3.), (-3., 6.)]);
        }
        Icon::Up => poly(&[(-4., 2.), (0., -2.), (4., 2.)]),
        Icon::Down => poly(&[(-4., -2.), (0., 2.), (4., -2.)]),
        Icon::Back => {
            poly(&[(-1., -4.), (-5., 0.), (-1., 4.)]);
            line((-5., 0.), (5., 0.));
        }
        Icon::Export => {
            poly(&[(-3., 0.), (0., 3.), (3., 0.)]);
            line((0., -6.), (0., 3.));
            poly(&[(-6., 3.), (-6., 6.), (6., 6.), (6., 3.)]);
        }
        Icon::Split => {
            outline((-7., -5.5), (7., 5.5), 2);
            line((0., -5.), (0., 5.));
        }
        Icon::Check => poly(&[(-5., 0.), (-1., 4.), (6., -4.)]),
        Icon::Play => {
            p.add(egui::Shape::convex_polygon(
                vec![at(-3., -5.), at(5., 0.), at(-3., 5.)],
                color,
                Stroke::NONE,
            ));
        }
        Icon::Pause => {
            line((-2.5, -5.), (-2.5, 5.));
            line((2.5, -5.), (2.5, 5.));
        }
        Icon::File => {
            poly(&[
                (-4.5, 6.5),
                (-4.5, -6.5),
                (1., -6.5),
                (4.5, -3.),
                (4.5, 6.5),
                (-4.5, 6.5),
            ]);
            poly(&[(1., -6.5), (1., -3.), (4.5, -3.)]);
        }
        Icon::Sidebar => {
            outline((-7., -5.5), (7., 5.5), 2);
            line((-2., -5.), (-2., 5.));
            line((-5., -2.), (-4., -2.));
            line((-5., 1.), (-4., 1.));
        }
        Icon::Settings => {
            for (y, x) in [(-4.5, -2.5), (0., 3.), (4.5, -1.)] {
                line((-6., y), (6., y));
                p.circle_filled(at(x, y), 1.8, color);
            }
        }
    }
}

pub fn install(ctx: &egui::Context) {
    let mut style = (*ctx.style()).clone();
    style.spacing.item_spacing = vec2(7.0, 6.0);
    style.spacing.button_padding = vec2(9.0, 4.0);
    style.spacing.interact_size.y = 26.0;
    style.visuals = egui::Visuals::dark();
    let v = &mut style.visuals;
    v.override_text_color = Some(INK);
    v.panel_fill = PAGE;
    v.window_fill = PAPER;
    v.extreme_bg_color = PAPER;
    v.faint_bg_color = PAGE;
    v.hyperlink_color = ACCENT;
    v.widgets.inactive.bg_fill = PAGE;
    v.widgets.inactive.weak_bg_fill = PAGE;
    v.widgets.inactive.bg_stroke = Stroke::new(1.0_f32, BORDER);
    v.widgets.hovered.bg_fill = SOFT;
    v.widgets.hovered.weak_bg_fill = SOFT;
    v.widgets.hovered.bg_stroke = Stroke::new(1.0_f32, MUTED);
    v.widgets.active.bg_fill = SOFT;
    v.widgets.active.weak_bg_fill = SOFT;
    v.widgets.active.bg_stroke = Stroke::new(1.0_f32, ACCENT);
    v.selection.bg_fill = SOFT;
    v.selection.stroke = Stroke::new(1.0_f32, ACCENT);
    ctx.set_style(style);
}

pub fn label(ui: &mut Ui, text: impl Into<String>, size: f32, color: Color32) -> Response {
    ui.label(RichText::new(text).size(size).color(color))
}

pub fn small(ui: &mut Ui, text: impl Into<String>) -> Response {
    label(ui, text, 12.0, MUTED)
}

pub fn heading(ui: &mut Ui, text: impl Into<String>, size: f32) -> Response {
    ui.label(RichText::new(text).size(size).strong().color(INK))
}

pub fn button_width(ui: &Ui, text: &str, with_icon: bool) -> f32 {
    if text.is_empty() {
        DIVIDER_WIDTH
    } else {
        let galley = ui
            .painter()
            .layout_no_wrap(text.to_owned(), FontId::proportional(13.0), INK);
        (galley.size().x + if with_icon { 34.0 } else { 18.0 }).ceil()
    }
}

pub fn button(ui: &mut Ui, text: &str, symbol: Option<Icon>, primary: bool) -> Response {
    let font = FontId::proportional(13.0);
    let width = button_width(ui, text, symbol.is_some());
    let (r, response) = ui.allocate_exact_size(vec2(width, 27.0), Sense::click());
    let p = ui.painter();
    let fill = if !ui.is_enabled() {
        Color32::TRANSPARENT
    } else if primary && response.hovered() {
        ACCENT.linear_multiply(1.22)
    } else if primary {
        ACCENT
    } else if response.hovered() {
        SOFT
    } else {
        Color32::TRANSPARENT
    };
    let color = if !ui.is_enabled() {
        MUTED.gamma_multiply(0.68)
    } else if primary {
        PAPER
    } else {
        INK
    };
    let stroke = if response.has_focus() {
        Stroke::new(1.5_f32, ACCENT)
    } else if primary && ui.is_enabled() || text.is_empty() && !response.hovered() {
        Stroke::NONE
    } else {
        Stroke::new(1.0_f32, BORDER)
    };
    p.rect(r, 5, fill, stroke, egui::StrokeKind::Inside);
    if let Some(symbol) = symbol {
        let x = if text.is_empty() {
            r.center().x
        } else {
            r.left() + 13.0
        };
        icon(p, pos2(x, r.center().y), symbol, color);
    }
    if !text.is_empty() {
        let x = if symbol.is_some() {
            r.left() + 25.0
        } else {
            r.left() + 9.0
        };
        p.text(
            pos2(x, r.center().y),
            Align2::LEFT_CENTER,
            text,
            font,
            color,
        );
    }
    response
        .widget_info(|| egui::WidgetInfo::labeled(egui::WidgetType::Button, ui.is_enabled(), text));
    response
}

pub fn tool_button(ui: &mut Ui, symbol: Icon, description: &str) -> Response {
    let response = button(ui, "", Some(symbol), false);
    response.widget_info(|| {
        egui::WidgetInfo::labeled(egui::WidgetType::Button, ui.is_enabled(), description)
    });
    response.on_hover_text(description)
}

pub fn sidebar_item(ui: &mut Ui, name: &str, symbol: Icon, selected: bool) -> Response {
    let (r, response) = ui.allocate_exact_size(vec2(ui.available_width(), 29.0), Sense::click());
    let p = ui.painter();
    if selected || response.hovered() || response.has_focus() {
        p.rect_filled(r, 4, if selected { SOFT } else { TOOLBAR });
    }
    let color = if selected { ACCENT } else { INK };
    icon(p, r.left_center() + vec2(17.0, 0.0), symbol, color);
    p.text(
        r.left_center() + vec2(33.0, 0.0),
        Align2::LEFT_CENTER,
        name,
        FontId::proportional(13.0),
        color,
    );
    response.widget_info(|| {
        egui::WidgetInfo::selected(egui::WidgetType::SelectableLabel, true, selected, name)
    });
    response
}

pub fn group<T: Copy + PartialEq>(ui: &mut Ui, value: &mut T, entries: &[(T, &str)]) -> bool {
    let mut changed = false;
    egui::Frame::new()
        .fill(PAGE)
        .stroke(Stroke::new(1.0_f32, BORDER))
        .corner_radius(6)
        .inner_margin(egui::Margin::same(2))
        .show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 2.0;
                for (id, label) in entries {
                    let on = *value == *id;
                    let fill = if on { SOFT } else { PAGE };
                    let color = if on { ACCENT } else { MUTED };
                    let control =
                        egui::Button::new(RichText::new(*label).size(12.0).color(color).strong())
                            .fill(fill)
                            .stroke(Stroke::NONE)
                            .corner_radius(4)
                            .selected(on)
                            .min_size(vec2(0.0, 23.0));
                    if ui.add(control).clicked() && !on {
                        *value = *id;
                        changed = true;
                    }
                }
            });
        });
    changed
}

pub fn comparison_frame() -> egui::Frame {
    egui::Frame::new().fill(PAPER)
}

pub fn control_bar(ui: &mut Ui, add_contents: impl FnOnce(&mut Ui)) {
    egui::Frame::new()
        .fill(TOOLBAR)
        .inner_margin(egui::Margin::symmetric(10, 4))
        .show(ui, |ui| {
            ui.set_min_width(ui.available_width());
            ui.set_min_height(27.0);
            add_contents(ui);
        });
}

pub fn comparison_divider(ui: &Ui, height: f32) {
    let area = ui.available_rect_before_wrap();
    let divider = Rect::from_center_size(
        pos2(area.center().x, area.top() + height * 0.5),
        vec2(DIVIDER_WIDTH, height),
    );
    let painter = ui.painter();
    painter.rect_filled(divider, 0, PAGE);
    for edge in [divider.left(), divider.right()] {
        painter.vline(edge, divider.y_range(), Stroke::new(1.0_f32, BORDER));
    }
}

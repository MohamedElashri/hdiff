import CGtk
import Foundation
import Gtk
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI

struct TextChangeList: View {
    let changes: [DiffDocument.Hunk]
    let change: Int?
    let staged: Set<Int>
    let width: Double
    let palette: ComparisonPalette
    let select: @MainActor @Sendable (Int) -> Void

    private struct ChangeListEntry: Identifiable {
        let id: Int
        let hunk: DiffDocument.Hunk
    }

    var body: some View {
        HStack(spacing: 0) {
            palette.rule.frame(width: 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("Changes").font(.system(size: 13, weight: .bold))
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                if changes.isEmpty {
                    Text("No Differences")
                        .font(.system(size: 12))
                        .foregroundColor(palette.muted)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                    Spacer(minLength: 0)
                } else {
                    let entries = changes.enumerated().map { ChangeListEntry(id: $0.offset, hunk: $0.element) }
                    WorkspaceRows(rows: entries, width: width - 17, palette: palette, rowHeight: 28,
                                  reveal: change) { entry, rowWidth in
                        ChangeListRow()
                            .environment(\.changeListRow, ChangeListRow.Model(
                                title: entry.hunk.kind.rawValue, line: entry.hunk.lineNumber, width: rowWidth,
                                accent: palette.accentRGB(for: entry.hunk.kind), dark: palette.dark,
                                selected: entry.id == change, staged: staged.contains(entry.id),
                                select: { select(entry.id) }
                            ))
                    }.padding(.horizontal, 8)
                }
            }
            .frame(width: width - 1, alignment: .topLeading)
        }
        .frame(width: width)
        .background(palette.canvas)
    }
}

private struct ChangeListRowKey: EnvironmentKey {
    static let defaultValue: ChangeListRow.Model? = nil
}

private extension EnvironmentValues {
    var changeListRow: ChangeListRow.Model? {
        get { self[ChangeListRowKey.self] }
        set { self[ChangeListRowKey.self] = newValue }
    }
}

private struct ChangeListRow: GtkWidgetRepresentable {
    struct Model: Sendable {
        let title: String
        let line: Int
        let width: Double
        let accent: UInt32
        let dark: Bool
        let selected: Bool
        let staged: Bool
        let select: @MainActor @Sendable () -> Void
    }

    final class Coordinator {
        let dot = Gtk.Label(string: "")
        let title = Gtk.Label(string: "")
        let staged = Gtk.Label(string: "Staged")
        let line = Gtk.Label(string: "")
        var model: Model?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeGtkWidget(context: Context) -> Gtk.Button {
        _ = Self.styles
        let button = Gtk.Button()
        button.hasFrame = false
        gtk_widget_add_css_class(button.widgetPointer, "hdiff-change-row")
        let row = Gtk.Box(orientation: .horizontal, spacing: 8)
        let labels = context.coordinator
        gtk_widget_add_css_class(labels.dot.widgetPointer, "hdiff-change-dot")
        labels.title.ellipsize = .end
        gtk_widget_add_css_class(labels.staged.widgetPointer, "hdiff-change-staged")
        gtk_widget_add_css_class(labels.line.widgetPointer, "hdiff-change-line")
        labels.line.xalign = 1
        gtk_widget_set_hexpand(labels.line.widgetPointer, 1)
        for child in [labels.dot, labels.title, labels.staged, labels.line] {
            row.add(child)
        }
        let native = UnsafeMutableRawPointer(button.widgetPointer).assumingMemoryBound(to: GtkButton.self)
        gtk_button_set_child(native, row.widgetPointer)
        button.clicked = { [weak labels] _ in labels?.model?.select() }
        return button
    }

    func updateGtkWidget(_ button: Gtk.Button, context: Context) {
        guard let model = context.environment.changeListRow else { return }
        let labels = context.coordinator
        let previous = labels.model
        labels.model = model
        let labelChanged = previous?.title != model.title || previous?.line != model.line
        let stagedChanged = previous?.staged != model.staged
        if labelChanged {
            labels.title.label = model.title
            labels.line.label = String(model.line)
            gtk_widget_set_tooltip_text(button.widgetPointer, "\(model.title) at line \(model.line)")
        }
        if stagedChanged {
            gtk_widget_set_visible(labels.staged.widgetPointer, model.staged ? 1 : 0)
        }
        if labelChanged || stagedChanged {
            let description = "\(model.title) at line \(model.line)\(model.staged ? ", staged" : "")"
            hdiff_accessible_label(UnsafeMutableRawPointer(button.widgetPointer), description)
        }
        if previous?.accent != model.accent {
            gtk_label_set_markup(labels.dot.opaquePointer, "<span foreground=\"\(cssColor(model.accent))\">●</span>")
        }
        if previous?.dark != model.dark { setClass("hdiff-change-dark", enabled: model.dark, on: button) }
        if previous?.selected != model.selected { setClass("hdiff-change-selected", enabled: model.selected, on: button) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Button, context: Context) -> ViewSize {
        ViewSize(context.environment.changeListRow?.width ?? 0, 26)
    }

    private func setClass(_ name: String, enabled: Bool, on button: Gtk.Button) {
        if enabled { gtk_widget_add_css_class(button.widgetPointer, name) }
        else { gtk_widget_remove_css_class(button.widgetPointer, name) }
    }

    private static let styles: Gtk.CSSProvider = {
        let light = ComparisonPalette()
        let dark = ComparisonPalette(dark: true)
        let provider = Gtk.CSSProvider()
        provider.loadCss(from: """
            button.hdiff-change-row {
                min-width: 0;
                min-height: 0;
                padding: 0 8px;
                border: none;
                border-radius: 4px;
                font-size: 13px;
                color: \(cssColor(light.textRGB));
            }
            button.hdiff-change-row .hdiff-change-dot { min-width: 6px; font-size: 8px; }
            button.hdiff-change-row .hdiff-change-line, button.hdiff-change-row .hdiff-change-staged { color: \(cssColor(light.mutedRGB)); }
            button.hdiff-change-row .hdiff-change-staged { font-size: 10px; }
            button.hdiff-change-row.hdiff-change-selected { background: \(cssColor(light.selectedListRGB)); }
            button.hdiff-change-row.hdiff-change-dark { color: \(cssColor(dark.textRGB)); }
            button.hdiff-change-row.hdiff-change-dark .hdiff-change-line, button.hdiff-change-row.hdiff-change-dark .hdiff-change-staged { color: \(cssColor(dark.mutedRGB)); }
            button.hdiff-change-row.hdiff-change-dark.hdiff-change-selected { background: \(cssColor(dark.selectedListRGB)); }
            """)
        return provider
    }()
}

private func cssColor(_ rgb: UInt32) -> String {
    String(format: "#%06x", rgb)
}

import Foundation
import SwiftUI

enum TextSearchSide: String, CaseIterable, Identifiable {
    case a = "A", b = "B"
    var id: Self { self }
}

enum InvisibleCharacters: String, CaseIterable, Identifiable {
    case hidden = "Hide Invisible Characters"
    case changes = "Show in Changes"
    case all = "Show Everywhere"

    var id: Self { self }
}

struct TextProcessing: Equatable, Sendable {
    var normalizeJSON = false
    var filters: [TextFilter] = []

    var isActive: Bool { normalizeJSON || !filters.isEmpty }

    static func compare(
        _ pair: Pair, ignoreWhitespace: Bool, alignment: ImageAlignment, settings: TextProcessing
    ) async throws -> Comparison {
        let input: Pair
        if settings.isActive {
            let sources: TextSources = try await Core.request("text_sources", [
                "pair": try Core.encoded(pair),
                "normalize_json": settings.normalizeJSON,
            ])
            if let texts = sources.texts {
                let filtered = try await Task.detached(priority: .userInitiated) {
                    let rules = try settings.filters.map { filter in
                        (try filter.expression(), filter.replacement)
                    }
                    return texts.map { original in
                        rules.reduce(original) { text, rule in
                            rule.0.stringByReplacingMatches(
                                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: rule.1
                            )
                        }
                    }
                }.value
                input = .inputs(.text(sources.names[0], filtered[0]), .text(sources.names[1], filtered[1]))
            } else {
                input = pair
            }
        } else {
            input = pair
        }
        return try await Core.request("compare", [
            "pair": try Core.encoded(input), "ignore_line_edges": ignoreWhitespace, "alignment": alignment.rawValue,
        ])
    }

    private struct TextSources: Decodable, Sendable {
        let names: [String]
        let texts: [String]?
    }
}

struct TextFilter: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString
    var name: String
    var pattern: String
    var replacement = ""
    var notes = ""

    static let builtIn = [
        Self(id: "timestamps", name: "Timestamps",
             pattern: #"\b\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:Z|[+-]\d{2}:?\d{2})?"#,
             replacement: "<timestamp>"),
        Self(id: "addresses", name: "Hex Addresses", pattern: #"\b0[xX][0-9A-Fa-f]+\b"#,
             replacement: "<address>"),
        Self(id: "uuids", name: "UUIDs", pattern: #"(?i)\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b"#,
             replacement: "<uuid>"),
    ]

    func expression() throws -> NSRegularExpression {
        try NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
    }

    func preview(_ text: String) -> String? {
        guard let regex = try? expression() else { return nil }
        return regex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement
        )
    }
}

struct TextProcessingControls: View {
    @Bindable var tab: WorkspaceTab
    @AppStorage("textFilters") private var data = Data()
    @ViewState private var editing = false

    private var custom: [TextFilter] {
        (try? JSONDecoder().decode([TextFilter].self, from: data)) ?? []
    }

    var body: some View {
        Menu {
            Toggle("Ignore Whitespace", isOn: $tab.whitespace).disabled(tab.mode != .files)
            Toggle("Normalize JSON", isOn: $tab.textProcessing.normalizeJSON)
            Divider()
            Section("Text Filters") {
                ForEach(TextFilter.builtIn + custom) { filter in
                    Toggle(filter.name, isOn: Binding {
                        tab.textProcessing.filters.contains { $0.id == filter.id }
                    } set: { enabled in
                        if enabled { tab.textProcessing.filters.append(filter) }
                        else { tab.textProcessing.filters.removeAll { $0.id == filter.id } }
                    })
                }
                Button("Edit Filters…") { editing = true }
            }
        } label: {
            Label("Processing", systemImage: tab.textProcessing.isActive || tab.whitespace
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).fixedSize().help("Text processing")
        .sheet(isPresented: $editing) {
            TextFiltersSheet(filters: custom) { filters in
                guard let encoded = try? JSONEncoder().encode(filters) else { return }
                data = encoded
            }
        }
        .onAppear(perform: refreshSelection)
        .onChange(of: data) { _, _ in refreshSelection() }
    }

    private func refreshSelection() {
        let available = TextFilter.builtIn + custom
        let enabled = tab.textProcessing.filters.compactMap { filter in available.first { $0.id == filter.id } }
        if enabled != tab.textProcessing.filters { tab.textProcessing.filters = enabled }
    }
}

private struct TextFiltersSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState var filters: [TextFilter]
    let save: ([TextFilter]) -> Void
    @ViewState private var selected: TextFilter.ID?
    @ViewState private var sample = ""

    private var valid: Bool {
        filters.allSatisfy { filter in
            !filter.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !filter.pattern.isEmpty && (try? filter.expression()) != nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Text Filters").font(.title3.weight(.semibold))
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Done") {
                    save(filters)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(!valid)
            }.padding()
            Divider()
            HSplitView {
                VStack(spacing: 0) {
                    List(selection: $selected) {
                        ForEach(filters) { filter in
                            Text(filter.name.isEmpty ? "Untitled Filter" : filter.name)
                                .foregroundStyle((try? filter.expression()) == nil ? .red : .primary)
                                .tag(filter.id)
                        }
                    }.listStyle(.sidebar)
                    Divider()
                    HStack {
                        Button("Add Filter", systemImage: "plus") {
                            var next = filters.first { $0.id == selected } ?? TextFilter(name: "New Filter", pattern: "")
                            next.id = UUID().uuidString
                            if selected != nil { next.name += " Copy" }
                            filters.append(next)
                            selected = next.id
                        }.help("Add a filter or duplicate the selection")
                        Button("Remove Filter", systemImage: "minus") {
                            filters.removeAll { $0.id == selected }
                            selected = filters.first?.id
                        }.disabled(selected == nil).help("Remove the selected filter")
                        Spacer()
                    }.labelStyle(.iconOnly).buttonStyle(.borderless).padding(8)
                }.frame(minWidth: 150, idealWidth: 190, maxWidth: 260)
                if let index = filters.firstIndex(where: { $0.id == selected }) {
                    editor($filters[index])
                } else {
                    ContentUnavailableView("No Filter Selected", systemImage: "line.3.horizontal.decrease.circle")
                        .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onAppear { selected = filters.first?.id }
        .frame(minWidth: 650, idealWidth: 720, minHeight: 490)
    }

    private func editor(_ filter: Binding<TextFilter>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Name", text: filter.name)
            TextField("Notes", text: filter.notes)
            LabeledContent("Search Pattern") {
                TextField("Regular expression", text: filter.pattern)
                    .labelsHidden().font(.system(.body, design: .monospaced))
                Menu("Insert Pattern", systemImage: "chevron.down") {
                    Button("Digit") { filter.pattern.wrappedValue += #"\d"# }
                    Button("Word Character") { filter.pattern.wrappedValue += #"\w"# }
                    Button("Whitespace") { filter.pattern.wrappedValue += #"\s"# }
                    Button("Beginning of Line") { filter.pattern.wrappedValue += "^" }
                    Button("End of Line") { filter.pattern.wrappedValue += "$" }
                    Button("Capture Group") { filter.pattern.wrappedValue += "()" }
                }.labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize()
            }
            if !filter.pattern.wrappedValue.isEmpty, (try? filter.wrappedValue.expression()) == nil {
                Text("Enter a valid regular expression.").foregroundStyle(.red).font(.callout)
            }
            LabeledContent("Replace With") {
                TextField("Leave empty to delete matches", text: filter.replacement)
                    .labelsHidden().font(.system(.body, design: .monospaced))
                if let groups = try? filter.wrappedValue.expression().numberOfCaptureGroups, groups > 0 {
                    Menu("Insert Capture Group", systemImage: "chevron.down") {
                        ForEach(1...groups, id: \.self) { group in
                            Button("$\(group)") { filter.replacement.wrappedValue += "$\(group)" }
                        }
                    }.labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize()
                }
            }
            Divider().padding(.vertical, 2)
            HStack(alignment: .top) {
                VStack(alignment: .leading) {
                    Text("Sample").font(.headline)
                    TextEditor(text: $sample)
                        .accessibilityLabel("Sample")
                        .border(.quaternary)
                }
                VStack(alignment: .leading) {
                    Text("Result").font(.headline)
                    ScrollView {
                        Text(filter.wrappedValue.preview(sample) ?? sample)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(4)
                    }.border(.quaternary)
                }
            }.font(.system(.body, design: .monospaced))
        }
        .textFieldStyle(.roundedBorder)
        .padding().frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
    }
}

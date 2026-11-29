import Foundation
import SwiftCrossUI

struct TextFilterEditor: View {
    typealias Filter = TextProcessing.Filter
    let palette: ComparisonPalette
    let cancel: @MainActor @Sendable () -> Void
    let save: @MainActor @Sendable ([Filter]) -> Void
    @State private var filters: [Filter]
    @State private var selected: String?
    @State private var sample = ""

    init(filters: [Filter], palette: ComparisonPalette,
         cancel: @escaping @MainActor @Sendable () -> Void,
         save: @escaping @MainActor @Sendable ([Filter]) -> Void) {
        _filters = State(wrappedValue: filters)
        _selected = State(wrappedValue: filters.first?.id)
        self.palette = palette
        self.cancel = cancel
        self.save = save
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceHeading(title: "Text Filters", detail: "Regular expressions for text comparisons", palette: palette) {
                Button("Cancel", action: cancel)
                Button("Done") { save(filters) }.disabled(!filters.allSatisfy(\.valid))
            }
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    WorkspaceRows(rows: filters, width: 220, palette: palette, rowHeight: 32) { entry, width in
                        Button { selected = entry.id } label: {
                            Text(entry.name.isEmpty ? "Untitled Filter" : entry.name)
                                .lineLimit(1).padding(7)
                                .frame(width: max(0, width - 12), alignment: .leading)
                                .background(selected == entry.id ? palette.selectedList : palette.canvas)
                        }
                        .buttonStyle(.plain)
                    }
                    HStack {
                        Button("Add Filter") {
                            let next = Filter(name: "New Filter", pattern: "", replacement: "")
                            filters.append(next)
                            selected = next.id
                        }
                        Button("Duplicate") {
                            guard let original = filters.first(where: { $0.id == selected }) else { return }
                            var copy = original
                            copy.id = UUID().uuidString
                            copy.name += " Copy"
                            filters.append(copy)
                            selected = copy.id
                        }.disabled(selected == nil)
                        Button("Remove") {
                            filters.removeAll { $0.id == selected }
                            selected = filters.first?.id
                        }.disabled(selected == nil)
                    }.padding(5)
                }.frame(width: 220)
                palette.rule.frame(width: 1)
                if let index = filters.firstIndex(where: { $0.id == selected }) {
                    editor(filters[index], index: index)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    Text("Select or add a filter").foregroundColor(palette.muted).padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
    }

    private func editor(_ filter: Filter, index: Int) -> some View {
        let expression = try? filter.expression()
        let result = expression.map {
            $0.stringByReplacingMatches(in: sample, range: NSRange(sample.startIndex..., in: sample),
                                       withTemplate: filter.replacement)
        }
        return VStack(alignment: .leading, spacing: 9) {
            Text("Name").font(.system(size: 12, weight: .semibold))
            TextField("Filter name", text: binding(index, \.name))
            TextField("Notes (optional)", text: Binding {
                filters.indices.contains(index) ? filters[index].notes ?? "" : ""
            } set: { value in
                if filters.indices.contains(index) { filters[index].notes = value.isEmpty ? nil : value }
            })
            Text("Search Pattern").font(.system(size: 12, weight: .semibold))
            TextField("Regular expression", text: binding(index, \.pattern)).font(comparisonCodeFont)
            HStack(spacing: 5) {
                ForEach([#"\d+"#, #"\w+"#, #"\s+"#, #"([^,]+)"#, #"(?<name>…)"#], id: \.self) { token in
                    Button(token) { if filters.indices.contains(index) { filters[index].pattern += token } }
                }
            }
            if !filter.pattern.isEmpty && (try? filter.expression()) == nil {
                Text("Enter a valid regular expression.").foregroundColor(palette.accent(for: .removed))
            }
            Text("Replace With").font(.system(size: 12, weight: .semibold))
            TextField("Leave empty to delete matches", text: binding(index, \.replacement)).font(comparisonCodeFont)
            if let expression {
                let captures = min(12, expression.numberOfCaptureGroups)
                HStack(spacing: 5) {
                    Text("Insert Group").font(.system(size: 11)).foregroundColor(palette.muted)
                    ForEach(Array(0...captures), id: \.self) { capture in
                        Button("$\(capture)") {
                            if filters.indices.contains(index) { filters[index].replacement += "$\(capture)" }
                        }
                    }
                }
            }
            palette.rule.frame(height: 1)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading) {
                    Text("Sample")
                    TextEditor(text: $sample).font(comparisonCodeFont).frame(minHeight: 140)
                }
                VStack(alignment: .leading) {
                    Text("Result")
                    ScrollView(.vertical) {
                        Text(result ?? sample).font(comparisonCodeFont).textSelectionEnabled()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            Spacer(minLength: 0)
        }.padding(12)
    }

    private func binding(_ index: Int, _ field: WritableKeyPath<Filter, String>) -> Binding<String> {
        Binding { filters.indices.contains(index) ? filters[index][keyPath: field] : "" } set: { value in
            if filters.indices.contains(index) { filters[index][keyPath: field] = value }
        }
    }
}

import Foundation
import HDiffTextSupport
import SwiftCrossUI

struct TextProcessing: Sendable {
    var ignoreWhitespace = false
    var normalizeJSON = false
    var filters: [Filter] = []

    var isActive: Bool { ignoreWhitespace || changesText }
    var changesText: Bool { normalizeJSON || !filters.isEmpty }

    struct Filter: Codable, Equatable, Identifiable, Sendable {
        var id = UUID().uuidString
        var name: String
        var pattern: String
        var replacement: String
        var notes: String? = nil

        static let builtIn = TextFilters.builtIn.map {
            Self(id: $0.id, name: $0.name, pattern: $0.pattern, replacement: $0.replacement)
        }

        var valid: Bool {
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !pattern.isEmpty && (try? expression()) != nil
        }

        func expression() throws -> NSRegularExpression {
            try TextFilters.expression(pattern)
        }
    }

    func apply(to texts: [String]) throws -> [String] {
        try TextFilters.apply(filters.map { ($0.pattern, $0.replacement) }, to: texts)
    }
}

struct TextProcessingMenu: View {
    let processing: TextProcessing
    let palette: ComparisonPalette
    let custom: [TextProcessing.Filter]
    let edit: @MainActor @Sendable () -> Void
    let apply: @MainActor @Sendable (TextProcessing) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            option("Ignore Whitespace", active: processing.ignoreWhitespace) {
                $0.ignoreWhitespace.toggle()
            }
            option("Normalize JSON", active: processing.normalizeJSON) {
                $0.normalizeJSON.toggle()
            }
            palette.rule.frame(height: 1).padding(.vertical, 3)
            Text("Text Filters")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(palette.muted)
                .padding(.leading, 25)
            ScrollView(.vertical) {
                VStack(spacing: 2) {
                    ForEach(TextProcessing.Filter.builtIn + custom, id: \.id) { filter in
                        let active = processing.filters.contains { $0.id == filter.id }
                        option(filter.name, active: active) { settings in
                            if active {
                                settings.filters.removeAll { $0.id == filter.id }
                            } else {
                                settings.filters.append(filter)
                            }
                        }
                    }
                }
            }
            .frame(height: Double(min(6, 3 + custom.count) * 27))
            Button("Edit Filters…", action: edit).buttonStyle(.plain).padding(.leading, 25)
        }
        .padding(6)
        .frame(width: 189)
        .background {
            RoundedRectangle(cornerRadius: 7).fill(palette.canvas).overlay {
                RoundedRectangle(cornerRadius: 7).chromeStroke(palette.rule)
            }
        }
    }

    private func option(
        _ title: String, active: Bool, update: @escaping @MainActor @Sendable (inout TextProcessing) -> Void
    ) -> some View {
        Button {
            var next = processing
            update(&next)
            apply(next)
        } label: {
            HStack(spacing: 6) {
                ChromeIcon.check.outline(palette.accent).opacity(active ? 1 : 0)
                Text(title).font(.system(size: 12))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 5)
            .frame(height: 25)
            .background {
                RoundedRectangle(cornerRadius: 4).fill(active ? palette.selectedList : palette.canvas)
            }
        }
        .buttonStyle(.plain)
    }
}

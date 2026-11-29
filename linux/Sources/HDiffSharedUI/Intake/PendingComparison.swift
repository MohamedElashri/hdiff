import SwiftCrossUI

struct PendingComparison: Codable, Sendable {
    let inputs: [SourceInput]
    var assignments: [SourceInput?]? = nil
    var title: String {
        if inputs.count == 1, let source = inputs.first {
            return source.name ?? source.path.map(pathName) ?? "New Comparison"
        }
        return "New Comparison"
    }
}

struct PendingComparisonScreen: View {
    let batch: PendingComparison
    let width: Double
    let palette: ComparisonPalette
    @Binding var shelfItems: [ShelfItem]
    let compare: @MainActor @Sendable (SourceInput, SourceInput) -> Void
    @State private var a: SourceInput?
    @State private var b: SourceInput?
    @State private var notice: String?

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceHeading(title: batch.title, detail: "Choose two inputs", palette: palette) {
                Button("Compare") { if let a, let b { compare(a, b) } }.disabled(a == nil || b == nil)
            }
            FileShelf(items: $shelfItems, sources: [a ?? .missing("A"), b ?? .missing("B")],
                      width: width, palette: palette, type: "File", acceptsText: true, acceptsChanges: true,
                      assign: { source, side in
                          let pair = [a, b].assigningComparisonSide(source, to: side)
                          (a, b) = (pair[0], pair[1])
                      },
                      compare: compare, history: nil, reportError: { notice = $0 })
                .environment(\.shelfRemove, { item in
                    shelfItems.removeAll { $0.id == item.id }
                })
            palette.rule.frame(height: 1)
            HStack {
                WorkspaceSource(side: 0, name: sourceName(a) ?? "Select a shelf item as A", palette: palette)
                WorkspaceSource(side: 1, name: sourceName(b) ?? "Select a shelf item as B", palette: palette)
            }
            Spacer(minLength: 0)
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
        }
        .onAppear {
            if let assignments = batch.assignments, assignments.count == 2 {
                let sources = shelfItems.map(\.source)
                a = assignments[0].flatMap { sources.contains($0) ? $0 : nil }
                b = assignments[1].flatMap { sources.contains($0) ? $0 : nil }
            } else if a == nil {
                a = batch.inputs.first
            }
        }
        .onChange(of: shelfItems.map(\.source)) {
            let sources = shelfItems.map(\.source)
            if let a, !sources.contains(a) { self.a = nil }
            if let b, !sources.contains(b) { self.b = nil }
        }
    }

    private func sourceName(_ input: SourceInput?) -> String? {
        guard let input else { return nil }
        return shelfItems.first { $0.source == input }?.name ?? input.name ?? input.path.map(pathName)
    }
}

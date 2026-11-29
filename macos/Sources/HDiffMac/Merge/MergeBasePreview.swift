import SwiftUI

struct MergeBasePreview: View {
    let base: String
    let branch: String
    let side: Int
    let openFiles: () -> Void
    @ViewState private var comparison: Comparison?
    @ViewState private var error: String?
    @ViewState private var viewport = DiffViewportState()
    private let revision = UUID()

    private var branchName: String { side == 0 ? "A" : "B" }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Base").font(.headline).frame(maxWidth: .infinity)
                Text(branchName).font(.headline).frame(maxWidth: .infinity)
            }.padding(8).comparisonBar()
            Divider()
            if let comparison {
                DiffSurface(viewport: viewport, revision: revision, rows: comparison.rows ?? [], layout: .blocks,
                            wrap: true, numbers: false, collapse: false, invisibleCharacters: .hidden,
                            editLine: { _, _ in }, editableSides: [], selectedChange: 0, jump: 0,
                            search: "", find: 0, searchSide: .a, findBackward: false,
                            appearance: TextAppearance(), languages: [])
            } else if let error {
                Text(error).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                LoadingView(text: "Comparing with base…")
            }
            Divider()
            HStack {
                Spacer()
                Button("Compare Entire Files", action: openFiles).buttonStyle(.borderedProminent)
            }.padding(8).comparisonBar()
        }
        .frame(width: 680, height: 320)
        .task {
            do {
                let pair = Pair.inputs(.text("Base", base), .text(branchName, branch))
                comparison = try await TextProcessing.compare(pair, ignoreWhitespace: false,
                                                              alignment: .center, settings: TextProcessing())
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

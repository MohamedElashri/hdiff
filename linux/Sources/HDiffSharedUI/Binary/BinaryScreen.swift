import Foundation
import SwiftCrossUI

struct BinaryScreen: View {
    @Environment(\.textAppearance) private var appearance
    @Environment(\.workspaceShortcut) private var shortcut
    @State var document: ComparisonResponse
    @State var pair: ComparisonPair
    @State var files: FileSnapshot?
    let width: Double
    let palette: ComparisonPalette
    let watching: Bool
    @Binding var shelfItems: [ShelfItem]
    let compareFromShelf: @MainActor @Sendable (SourceInput, SourceInput) -> Void
    let fileHistory: @MainActor @Sendable (String) -> Void
    let onComparison: @MainActor @Sendable (ComparisonPair) -> Void
    @State private var notice: String?
    @State private var showingInfo = false
    @State private var showingShelf = false
    @State private var revision = UUID()

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceHeading(title: displayNames.joined(separator: " | "),
                             detail: document.equal == true ? "Identical Bytes" : "First Difference at Byte \(document.firstDifference ?? 0)",
                             palette: palette) {
                if pair.sources != nil {
                    ChromeButton(title: "File Shelf", icon: .shelf, palette: palette, active: showingShelf) { showingShelf.toggle() }
                }
                ChromeButton(title: "Files Info", icon: .info, palette: palette, active: showingInfo) { showingInfo.toggle() }
            }
            if showingShelf, let sources = pair.sources {
                FileShelf(items: $shelfItems, sources: sources, width: width, palette: palette, type: "Binary",
                          acceptsChanges: true, assign: { assign($0, $1) }, compare: compareFromShelf,
                          history: fileHistory, reportError: { notice = $0 })
                palette.rule.frame(height: 1)
            }
            if showingInfo {
                FileComparisonPanel(request: .init(names: document.names, pair: pair, revision: revision,
                                                   sizes: document.sizes), palette: palette) { showingInfo = false }
            }
            BinarySamples(document: document, width: width, palette: palette, names: displayNames)
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
        }
        .onChange(of: shortcut) { if shortcut?.action == .showShelf { showingShelf = true } }
        .onFileChanges(watching && appearance.refreshOnChanges ? files : nil) {
            do {
                let pair = pair
                let revision = revision
                let result = try await Task.detached(priority: .utility) {
                    let snapshot = FileSnapshot(pair)
                    let response: ComparisonResponse = try Core.call("compare", ["pair": pair])
                    return (response, snapshot)
                }.value
                guard !Task.isCancelled, self.revision == revision else { return }
                guard result.0.kind == "binary" else {
                    throw Core.Failure(message: "The files changed type. Open them in a new comparison.")
                }
                (document, files) = result
                self.revision = UUID()
                notice = nil
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    private var displayNames: [String] {
        guard let sources = pair.sources else { return document.names }
        return sources.enumerated().map { side, source in
            shelfItems.first { $0.source == source }?.displayName ?? document.names[side]
        }
    }

    private func assign(_ source: SourceInput, _ side: Int) {
        guard let sources = pair.sources else { return }
        let inputs = sources.assigningComparisonSide(source, to: side)
        let candidate = ComparisonPair.inputs(inputs[0], inputs[1])
        do {
            guard case let .binary(next, _, stamps) = try WorkspaceContent.compare(candidate) else {
                throw Core.Failure(message: "Choose a binary file or compare the shelf item in a new tab.")
            }
            (document, pair, files) = (next, candidate, stamps)
            revision = UUID()
            onComparison(candidate)
            notice = nil
        } catch { notice = error.localizedDescription }
    }
}

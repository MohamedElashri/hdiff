import AppKit
import PDFKit
import Testing
@testable import HDiffMac

@Test func regularExpressionFiltersAndJSONNormalizationUseTheRustDiff() async throws {
    let pair = Pair.inputs(
        .text("Before.json", #"{"status":"request-123","count":2,"internal":"hidden-a"}"#),
        .text("After.json", #"{"internal":"hidden-b","count":2,"status":"request-456"}"#)
    )
    let plain = try await TextProcessing.compare(pair, ignoreWhitespace: false, alignment: .center, settings: .init())
    #expect(plain.changes?.count == 1)

    let rules = [
        TextFilter(name: "Request number", pattern: #"(request-)(?=\d)\d+"#, replacement: "$1id"),
        TextFilter(name: "Internal value", pattern: #"hidden-\w+"#),
    ]
    let filtered = try await TextProcessing.compare(
        pair, ignoreWhitespace: false, alignment: .center,
        settings: TextProcessing(normalizeJSON: true, filters: rules)
    )
    #expect(filtered.names == ["Before.json", "After.json"])
    #expect(filtered.changes?.isEmpty == true)
    #expect(filtered.rows?.compactMap { $0.left?.text }.contains { $0.contains("request-id") } == true)
    #expect(filtered.rows?.compactMap { $0.left?.text }.contains { $0.contains("hidden-") } == false)

    let patch: TextResponse = try await Core.request("patch", ["pair": try Core.encoded(pair)])
    #expect(patch.text.contains("request-123"))
    #expect(patch.text.contains("request-456"))
}

@Test func textWhitespaceModePreservesInteriorDifferencesAndTheOriginalLines() async throws {
    let pair = Pair.inputs(.text("A", "  alpha \r\na b\r\n"), .text("B", "alpha\nab"))
    let comparison = try await TextProcessing.compare(
        pair, ignoreWhitespace: true, alignment: .center, settings: .init()
    )
    let rows = try #require(comparison.rows)
    #expect(rows.map(\.kind) == [.same, .modified])
    #expect(rows.first?.left?.text == "  alpha \r\n")
    #expect(rows.last?.right?.text == "ab")
}

@Test @MainActor func textPDFPaginatesAndKeepsBothSidesSelectable() async throws {
    let common = (1...160).map { "shared line \($0)\n" }.joined()
    let wrapped = Array(repeating: "very long line", count: 30).joined(separator: " ") + " wrap-marker\n"
    let pair = Pair.inputs(
        .text("Before.txt", "first-before-value\n" + wrapped + common),
        .text("After.txt", "first-after-value\n" + common)
    )
    let tab = WorkspaceTab()
    tab.comparison = try await TextProcessing.compare(pair, ignoreWhitespace: false, alignment: .center, settings: .init())
    let output = try #require(TextPrintView(tab: tab))
    let destination = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
    defer { try? FileManager.default.removeItem(at: destination) }
    let info = TextPrintView.printInfo()
    info.paperSize = NSSize(width: 612, height: 792)
    info.orientation = .landscape
    try output.writePDF(to: destination, info: info)

    let pdf = try #require(PDFDocument(url: destination))
    #expect(pdf.pageCount > 1)
    let first = try #require(pdf.page(at: 0))
    #expect(first.bounds(for: .mediaBox).width > first.bounds(for: .mediaBox).height)
    let left = try #require(pdf.findString("first-before-value", withOptions: []).first)
    let right = try #require(pdf.findString("first-after-value", withOptions: []).first)
    #expect(left.bounds(for: first).minX < first.bounds(for: .mediaBox).midX)
    #expect(right.bounds(for: first).minX > first.bounds(for: .mediaBox).midX)
    #expect(pdf.findString("wrap-marker", withOptions: []).isEmpty == false)
    #expect(pdf.findString("shared line 160", withOptions: []).isEmpty == false)
}

@Test @MainActor func textSearchFindsNextAndPreviousWithinTheSelectedPane() async throws {
    let pair = Pair.inputs(.text("A", "left target\n"), .text("B", "first target\nsecond target\n"))
    let comparison = try await TextProcessing.compare(
        pair, ignoreWhitespace: false, alignment: .center, settings: .init()
    )
    let rows = try #require(comparison.rows)
    let view = NativeDiffView()
    let revision = UUID()
    view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
    func search(_ count: Int, backward: Bool = false) {
        view.update(revision: revision, rows: rows, mode: .blocks, wrap: false, numbers: true,
                    collapse: false, selected: 0, jump: 0, search: "target", find: count,
                    searchSide: .b, findBackward: backward)
    }
    search(1)
    let split = try #require(view.subviews.first as? NSSplitView)
    let editors = split.arrangedSubviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }
    let left = try #require(editors.first)
    let right = try #require(editors.last)
    let first = right.selectedRange()
    #expect(first.length == 6)
    search(2)
    #expect(right.selectedRange().location > first.location)
    search(3, backward: true)
    #expect(right.selectedRange() == first)
    #expect(left.selectedRange().length == 0)
}

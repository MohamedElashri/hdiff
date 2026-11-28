import Foundation
import Testing
@testable import HDiffMac

@Test @MainActor func htmlExportEscapesComparisonContentAndKeepsBothSides() async throws {
    let item = Workspace().tab
    item.label = "<untrusted>"
    item.wrap = true
    item.comparison = try await TextProcessing.compare(
        .inputs(.text("A & B", "<script>café original</script>\n"), .text("C", "<script>café revised</script>\n")),
        ignoreWhitespace: false, alignment: .center, settings: TextProcessing()
    )
    let export = try #require(TextHTMLExport(tab: item))
    let html = String(decoding: export.document(), as: UTF8.self)
    #expect(html.contains("<title>&lt;untrusted&gt;</title>"))
    #expect(html.contains("A · A &amp; B"))
    #expect(html.contains("B · C"))
    #expect(html.contains("white-space:pre-wrap"))
    #expect(html.contains("café"))
    #expect(html.contains("<mark>original</mark>"))
    #expect(html.contains("<mark>revised</mark>"))
    #expect(!html.contains("<script>"))
}

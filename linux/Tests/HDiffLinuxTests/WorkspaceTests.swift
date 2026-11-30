import Foundation
import XCTest
@testable import HDiffSharedUI

final class WorkspaceTests: XCTestCase {
    func testPathOutlineKeepsFoldersWithTheirDescendants() {
        let outline = PathOutline(["src-tools/a", "src/z", "src/core/parser.swift", "src", "tests/file"], path: { $0 })
        XCTAssertEqual(outline.entries.map(\.row), ["src", "src/core/parser.swift", "src/z", "src-tools/a", "tests/file"])
        XCTAssertEqual(outline.entries[1].parents, ["src", "src/core"])
        XCTAssertTrue(outline.entries[0].parents.isEmpty)
    }

    func testLineEndingsCountMixedASCIISeparatorsInUnicodeText() {
        XCTAssertEqual(InspectedText.endings("雪\r\r\n👩‍💻\n\u{0301}\r"), "LF (1), CRLF (1), CR (2)")
        XCTAssertEqual(InspectedText.endings("\n\r\n\r\n"), "LF (1), CRLF (2)")
        XCTAssertEqual(InspectedText.endings("雪\u{0085}\u{2028}"), "None")
    }

    func testInputGroupingPreservesEncounterOrderAndKeepsMissingImagePeer() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let missing = SourceInput.missing("Missing")
        let image = SourceInput.file("/tmp/fixture.avif")
        let text = SourceInput.text("Old", "before")
        let directory = SourceInput.file(folder.path)
        XCTAssertEqual(SourceInput.groups([missing, image, text, directory]), [[missing, image], [text], [directory]])
        XCTAssertEqual([text, image].assigningComparisonSide(image, to: 0), [image, text])
    }

    func testLinksDecodeLocalPathsAndPreserveLiteralPlus() throws {
        let url = try XCTUnwrap(URL(string: "hdiff://compare?label=A+%2B+B&path=/tmp/a+b.txt&file=/tmp/c%2Bd.txt"))
        let link = try WorkspaceLink(url)
        XCTAssertEqual(link.action, "compare")
        XCTAssertEqual(link.label, "A + B")
        XCTAssertEqual(link.paths, ["/tmp/a b.txt", "/tmp/c+d.txt"])
        for invalid in ["hdiff://compare?path=relative.txt", "hdiff://compare?path=/tmp/a%00b",
                        "hdiff://someone@compare?path=/tmp/a", "https://compare?path=/tmp/a"] {
            XCTAssertThrowsError(try WorkspaceLink(try XCTUnwrap(URL(string: invalid))))
        }
    }

    func testTabTransitionsPreserveWelcomeAndChooseSurvivingNeighbors() {
        let first = UUID()
        let middle = UUID()
        let last = UUID()
        let order = WorkspaceTabOrder(ids: [first, middle, last])
        XCTAssertNil(order.restore(nil))
        XCTAssertEqual(order.restore(UUID()), last)
        XCTAssertEqual(order.adjacent(to: last, forward: true), first)
        XCTAssertEqual(order.adjacent(to: nil, forward: false), last)

        let remaining = WorkspaceTabOrder(ids: [first, last])
        XCTAssertEqual(remaining.afterClosing(middle, at: 1, selection: middle), last)
        XCTAssertEqual(remaining.afterClosing(middle, at: 1, selection: first), first)
        XCTAssertNil(remaining.afterClosing(middle, at: 1, selection: nil))
        XCTAssertNil(WorkspaceTabOrder(ids: []).afterClosing(first, at: 0, selection: first))
    }
}

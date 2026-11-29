import HDiffTextSupport
import XCTest

final class TextFiltersTests: XCTestCase {
    func testBuiltInFiltersReplaceTokensWithoutChangingUnicodeOrLineEndings() throws {
        let input = "⚙️ 2026-11-29T20:15:30.12+01:00 0xabc\r\n7AF01234-abcd-1234-EF00-0123456789ab\n"
        let rules = TextFilters.builtIn.map { ($0.pattern, $0.replacement) }
        XCTAssertEqual(try TextFilters.apply(rules, to: [input]),
                       ["⚙️ <timestamp> <address>\r\n<uuid>\n"])
    }

    func testCustomRulesUseCaptureGroupsAndApplyInOrder() throws {
        let rules = [(#"^key=(.+)$"#, "$1"), ("old", "new")]
        XCTAssertEqual(try TextFilters.apply(rules, to: ["comment\nkey=old\n", "key=old"]),
                       ["comment\nnew\n", "new"])
        XCTAssertThrowsError(try TextFilters.apply([("(", "")], to: ["unchanged"]))
    }
}

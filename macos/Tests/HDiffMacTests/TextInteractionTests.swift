import AppKit
import Testing
@testable import HDiffMac

@Test func editorHandoffsUseCaretOrSelectionAccordingToEditorSupport() throws {
    let file = URL(fileURLWithPath: "/tmp/file name.swift")
    let application = URL(fileURLWithPath: "/Applications/Editor.app")
    let location = EditorLocation(start: EditorPoint(line: 2, column: 4), end: EditorPoint(line: 5, column: 1))
    let mate = try #require(TextEditorApp.textMate.command(application, file: file, location: location))
    #expect(mate.arguments == ["-l", "2:4-5:1", file.path])
    let code = try #require(TextEditorApp.visualStudioCode.command(application, file: file, location: location))
    #expect(code.arguments == ["--goto", "\(file.path):2:4"])
    let cot = try #require(TextEditorApp.cotEditor.command(application, file: file, location: location))
    #expect(cot.arguments == ["--line", "2", "--column", "4", file.path])
}

@Test @MainActor func swiftCommentHighlightingCarriesAcrossLinesAndResumesAfterTheClose() {
    let highlighter = TextHighlighter(language: .swift, theme: .system)
    var state = TextHighlighter.State()
    let start = NSMutableAttributedString(string: "/* outer comment\n")
    let nested = NSMutableAttributedString(string: "/* nested */ still comment\n")
    let close = NSMutableAttributedString(string: "// comment */ func member() {}\n")
    highlighter.decorate(start, state: &state)
    #expect(state.commentDepth == 1)
    highlighter.decorate(nested, state: &state)
    #expect(state.commentDepth == 1)
    highlighter.decorate(close, state: &state)
    #expect(state.commentDepth == 0)
    let functionIndex = (close.string as NSString).range(of: "func").location
    #expect(close.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
    #expect(close.attribute(.foregroundColor, at: functionIndex, effectiveRange: nil) as? NSColor == .systemPurple)
}

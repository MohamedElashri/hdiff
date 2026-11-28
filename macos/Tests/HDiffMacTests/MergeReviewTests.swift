import AppKit
import Testing
@testable import HDiffMac

@Test @MainActor func nativeMergePanesAlignAndEditTheExactDraft() throws {
    let regions = [
        MergeRegion(index: nil, a: "header\n", output: "header\n", b: "header\n"),
        MergeRegion(index: 1, a: "left\nextra left\n", output: "right\n", b: "right\n"),
        MergeRegion(index: nil, a: "footer", output: "footer", b: "footer"),
    ]
    let draft = "header\nright\nfooter"
    let content = MergeDisplayContent(
        regions: regions, choices: [1: .b], draft: Draft(text: draft, needsReview: false, generated: draft),
        busy: false, editable: true
    )
    func surface(editing: Bool, layout: DiffLayout = .blocks) -> MergeSurface {
        MergeSurface(content: content, activePart: 1, jump: 0, editing: editing, wrap: false, numbers: true,
                     appearance: TextAppearance(), names: ["A", "Output", "B"],
                     paths: [nil, nil, nil], palette: ChangePalette(), select: { _ in },
                     keep: { _, _ in }, edit: {}, updateDraft: { _ in }, chooseFile: { _ in }, layout: layout)
    }

    let view = NativeMergeView()
    view.frame = NSRect(x: 0, y: 0, width: 900, height: 400)
    view.layout()
    view.update(surface(editing: false))
    let split = try #require(view.subviews.first as? NSSplitView)
    func visibleEditors() -> [NSTextView] {
        split.arrangedSubviews.compactMap { pane in
            pane.subviews.compactMap { $0 as? NSScrollView }.first?.documentView as? NSTextView
        }
    }
    let editors = visibleEditors()
    #expect(editors.count == 3)
    let output = try #require(editors.dropFirst().first)
    #expect(output.string == "header\nright\n\nfooter\n")
    #expect(!output.isEditable)

    view.update(surface(editing: false, layout: .fluid))
    #expect(visibleEditors().count == 3)
    #expect(output.string == "header\nright\nfooter\n")

    view.update(surface(editing: false, layout: .unified))
    #expect(visibleEditors().count == 2)
    #expect(editors.first?.string == "header\nleft\nextra left\nright\nfooter\n")
    #expect(output.string == "header\nright\nfooter\n")

    view.update(surface(editing: true, layout: .unified))
    #expect(output.string == draft)
    #expect(output.isEditable)

    view.update(surface(editing: true, layout: .blocks))
    #expect(visibleEditors().count == 3)
    #expect(output.string == draft)
    #expect(editors.first?.string == "header\nleft\nextra left\nfooter\n")
}

@Test @MainActor func largeMergeCanReachALateConflictAndEditTheExactOutput() throws {
    let prefix = String(repeating: "same line in each version\n", count: 25_000)
    let selected = "replacement line from B\n"
    let footer = "footer without a terminating newline"
    let alternatives = "two lines from A\n" + String(repeating: "extended A line with a tab\t", count: 8) + "\n"
    let regions = [
        MergeRegion(index: nil, a: prefix, output: prefix, b: prefix),
        MergeRegion(index: 9, a: alternatives, output: selected, b: selected),
        MergeRegion(index: nil, a: footer, output: footer, b: footer),
    ]
    let draft = prefix + selected + footer
    func surface(editing: Bool, layout: DiffLayout = .blocks, wrap: Bool = false) -> MergeSurface {
        MergeSurface(content: .init(regions: regions, choices: [9: .b],
                                    draft: Draft(text: draft, needsReview: false, generated: draft),
                                    busy: false, editable: true),
                     activePart: 9, jump: 1, editing: editing, wrap: wrap, numbers: true,
                     appearance: TextAppearance(), names: ["A.txt", "Output.txt", "B.txt"],
                     paths: [nil, nil, nil], palette: ChangePalette(), select: { _ in },
                     keep: { _, _ in }, edit: {}, updateDraft: { _ in }, chooseFile: { _ in }, layout: layout)
    }
    let view = NativeMergeView()
    view.frame = NSRect(x: 0, y: 0, width: 960, height: 460)
    view.layout()
    view.update(surface(editing: false))
    let split = try #require(view.subviews.first as? NSSplitView)
    let centerPane = try #require(split.arrangedSubviews.dropFirst().first)
    let scroll = try #require(centerPane.subviews.compactMap { $0 as? NSScrollView }.first)
    let output = try #require(scroll.documentView as? ViewportTextView)
    #expect(scroll.contentView.bounds.origin.y > 250_000)
    #expect(output.string.hasSuffix("replacement line from B\n\n" + footer + "\n"))
    #expect(output.layoutManager?.allowsNonContiguousLayout == true)
    let conflict = try #require(output.viewportBounds(for: 25_000))
    let manager = try #require(output.layoutManager)
    let hit = (output.string as NSString).range(of: selected)
    let glyph = manager.glyphRange(forCharacterRange: NSRange(location: hit.location, length: 1),
                                  actualCharacterRange: nil)
    let line = manager.lineFragmentRect(forGlyphAt: glyph.location, effectiveRange: nil)
    #expect(abs(line.minY + output.textContainerOrigin.y - conflict.minY) < 1)
    view.update(surface(editing: false, wrap: true))
    let firstPane = try #require(split.arrangedSubviews.first)
    let firstScroll = try #require(firstPane.subviews.compactMap { $0 as? NSScrollView }.first)
    let left = try #require(firstScroll.documentView as? ViewportTextView)
    #expect(left.viewportBounds(for: 25_001)?.height ?? 0 > TextAppearance().lineHeight)
    #expect(left.viewportBounds(for: 25_002)?.minY == output.viewportBounds(for: 25_002)?.minY)
    view.update(surface(editing: false, layout: .fluid, wrap: true))
    #expect(output.viewportGeometry != nil)
    #expect(output.string.hasSuffix(selected + footer + "\n"))
    view.update(surface(editing: false, layout: .unified, wrap: true))
    #expect(output.string.hasSuffix(selected + footer + "\n"))
    #expect(output.viewportGeometry != nil)
    view.update(surface(editing: true, layout: .unified, wrap: true))
    #expect(output.string == draft)
    #expect(output.isEditable)
    #expect(output.viewportGeometry != nil)
    let location = try #require(output.viewportBounds(for: 25_001))
    let inserted = "new line before the footer\n"
    output.insertText(inserted, replacementRange: NSRange(location: draft.utf16.count - footer.utf16.count, length: 0))
    #expect(output.string == prefix + selected + inserted + footer)
    let newLocation = try #require(output.viewportBounds(for: 25_002))
    #expect(newLocation.minY - location.minY == CGFloat(TextAppearance().lineHeight))
    let afterEdit = (output.string as NSString).range(of: footer)
    let footerGlyph = manager.glyphRange(forCharacterRange: NSRange(location: afterEdit.location, length: 1),
                                         actualCharacterRange: nil)
    let footerLine = manager.lineFragmentRect(forGlyphAt: footerGlyph.location, effectiveRange: nil)
    #expect(abs(footerLine.minY + output.textContainerOrigin.y - newLocation.minY) < 1)
}

@Test func draftEditsRefreshLineNumbersWithoutScanningUnchangedText() throws {
    let edits: [(source: String, from: String, to: String)] = [
        ("first\nsecond\nlast", "second", "🌱 edited"),
        ("first\r\nsecond\r\nlast", "\nsecond", " separated"),
        ("first\nsecond\nlast", "second\n", ""),
        ("first\nsecond\nlast", "last", "extra\nlast\n"),
        ("first\nsecond\nlast", "first\nsecond\nlast", ""),
    ]
    for edit in edits {
        let original = edit.source as NSString
        let match = original.range(of: edit.from)
        let new = original.replacingCharacters(in: match, with: edit.to) as NSString
        let range = NSRange(location: match.location, length: edit.to.utf16.count)
        var indexed = MergeDraftLines.all(in: original)
        #expect(MergeDraftLines.update(&indexed, in: new, edited: range, delta: range.length - match.length) != nil)
        #expect(indexed == MergeDraftLines.all(in: new))
    }
    let text = "a\n<<<<<<< Draft edits\nchange\n>>>>>>> Updated merge\nb" as NSString
    #expect(MergeDraftLines.all(in: text).map(\.warning) == [false, true, true, true, false])
}

@Test func renameConflictAttributionFindsBothVerifiedPaths() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "hdiff-rename-conflict-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    func git(_ args: String...) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = root
        process.arguments = ["-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
                             "-c", "commit.gpgSign=false"] + args
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: result, as: UTF8.self))
    }
    #expect(try git("init", "-q", "--initial-branch=main").0 == 0)
    try Data("shared content\n".utf8).write(to: root.appending(path: "original"))
    #expect(try git("add", "original").0 == 0)
    #expect(try git("commit", "-qm", "base").0 == 0)
    #expect(try git("switch", "-qc", "incoming").0 == 0)
    #expect(try git("mv", "original", "renamed right").0 == 0)
    #expect(try git("commit", "-qm", "incoming rename").0 == 0)
    #expect(try git("switch", "-q", "main").0 == 0)
    #expect(try git("mv", "original", "renamed left").0 == 0)
    #expect(try git("commit", "-qm", "local rename").0 == 0)
    let merge = try git("merge", "--no-edit", "incoming")
    #expect(merge.0 != 0)
    #expect(merge.1.contains("rename/rename"))
    let context = try #require(MergeGitContext.read(output: root.appending(path: "renamed left")))
    #expect(context.left?.subject == "local rename")
    #expect(context.right?.subject == "incoming rename")
}

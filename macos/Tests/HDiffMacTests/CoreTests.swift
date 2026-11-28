import AppKit
import Testing
@testable import HDiffMac

@Test func rustDiffDecodesUnicodeAndHunks() async throws {
    let pair = Pair.inputs(.text("A", "Café ☕\nunchanged\n"), .text("B", "Café 🌱\nunchanged\n"))
    let result: Comparison = try await Core.request("compare", ["pair": try Core.encoded(pair)])
    #expect(result.kind == .text)
    #expect(result.names == ["A", "B"])
    #expect(result.rows?.first?.right?.text == "Café 🌱\n")
    #expect(result.changes?.first?.kind == .modified)
}

@Test func rustMergeExposesTheEditableDraft() async throws {
    let inputs: [String: Any] = [
        "a": try Core.encoded(Input.text("A", "before\nchosen A\n")),
        "base": try Core.encoded(Input.text("Base", "before\noriginal\n")),
        "b": try Core.encoded(Input.text("B", "before\nchosen B\n")),
    ]
    let result: MergeResult = try await Core.request("merge", inputs)
    let part = try #require(result.parts.first)
    #expect(result.unresolved == 1)
    var chosen = inputs
    chosen["choices"] = try Core.encoded([MergePick(index: part.index, choice: .b)])
    chosen["draft"] = try Core.encoded(result.draft)
    let resolved: MergeResult = try await Core.request("merge", chosen)
    #expect(resolved.unresolved == 0)
    #expect(resolved.draft.text == "before\nchosen B\n")
}

@Test @MainActor func appKitDiffProvidesTwoSelectableTextEditors() async throws {
    let pair = Pair.inputs(.text("A", "original\n"), .text("B", "changed\n"))
    let result: Comparison = try await Core.request("compare", ["pair": try Core.encoded(pair)])
    let view = NativeDiffView()
    view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
    view.update(revision: UUID(), rows: try #require(result.rows), mode: .blocks,
                wrap: false, numbers: true, collapse: false, selected: 0, jump: 0, search: "", find: 0)
    let split = try #require(view.subviews.first as? NSSplitView)
    let editors = split.arrangedSubviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }
    #expect(editors.count == 2)
    #expect(editors.allSatisfy { $0.isSelectable && !$0.isEditable })
    #expect(editors.map(\.string) == ["original\n", "changed\n"])
}

@Test @MainActor func largeTextComparisonNavigatesAndFindsChangesNearTheEnd() throws {
    let count = 75_000
    let rows = (0..<count).map { index in
        let text = "Event \(index): stage complete\n"
        let left = DiffLine(index: index, text: text, emphasis: [])
        guard index == count - 2 else {
            return DiffRow(left: left, right: left, kind: .same, change: nil)
        }
        let right = DiffLine(index: index, text: "Event: last match here\n", emphasis: [ByteRange(start: 7, end: 17)])
        return DiffRow(left: left, right: right, kind: .modified, change: 0)
    }
    let view = NativeDiffView()
    view.frame = NSRect(x: 0, y: 0, width: 820, height: 500)
    view.layoutSubtreeIfNeeded()
    let revision = UUID()
    view.update(revision: revision, rows: rows, mode: .blocks, wrap: false, numbers: true,
                collapse: false, selected: 0, jump: 0, search: "", find: 0)
    let split = try #require(view.subviews.first as? NSSplitView)
    let scroll = try #require(split.arrangedSubviews.last as? NSScrollView)
    let editor = try #require(scroll.documentView as? NSTextView)
    #expect(editor.isSelectable)
    #expect(editor.string.contains("Event 74999: stage complete"))
    view.update(revision: revision, rows: rows, mode: .blocks, wrap: false, numbers: true,
                collapse: false, selected: 0, jump: 1, search: "last match here", find: 1, searchSide: .b)
    let selection = editor.selectedRange()
    #expect((editor.string as NSString).substring(with: selection) == "last match here")
    #expect(scroll.contentView.bounds.origin.y > 20_000)
    let manager = try #require(editor.layoutManager)
    let container = try #require(editor.textContainer)
    let glyphs = manager.glyphRange(forCharacterRange: selection, actualCharacterRange: nil)
    let rendered = manager.boundingRect(forGlyphRange: glyphs, in: container)
    let expected = CGFloat(count - 2) * TextAppearance().lineHeight
    #expect(abs(rendered.minY - expected) <= TextAppearance().lineHeight,
            "TextKit placed the glyphs at \(rendered.minY), expected \(expected).")
}

@Test @MainActor func wrappedLargeComparisonFindsTheLateChange() throws {
    let count = 20_000
    let short = "shared short line\n"
    let long = "common wrapped text with several words, tabs\tand a line that reaches the next visual line\n"
    let rows = (0..<count).map { index in
        let left = DiffLine(index: index, text: index % 3 == 0 ? long : short, emphasis: [])
        guard index == count - 2 else {
            return DiffRow(left: left, right: left, kind: .same, change: nil)
        }
        let right = DiffLine(index: index, text: long.trimmingCharacters(in: .newlines) + " LAST WRAPPED MATCH\n", emphasis: [])
        return DiffRow(left: left, right: right, kind: .modified, change: 0)
    }
    let view = NativeDiffView()
    view.frame = NSRect(x: 0, y: 0, width: 830, height: 500)
    view.layoutSubtreeIfNeeded()
    let revision = UUID()
    view.update(revision: revision, rows: rows, mode: .blocks, wrap: true, numbers: true,
                collapse: false, selected: 0, jump: 0, search: "", find: 0)
    view.update(revision: revision, rows: rows, mode: .blocks, wrap: true, numbers: true,
                collapse: false, selected: 0, jump: 1, search: "LAST WRAPPED MATCH", find: 1, searchSide: .b)
    let split = try #require(view.subviews.first as? NSSplitView)
    let scroll = try #require(split.arrangedSubviews.last as? NSScrollView)
    let editor = try #require(scroll.documentView as? ViewportTextView)
    let leftScroll = try #require(split.arrangedSubviews.first as? NSScrollView)
    let leftEditor = try #require(leftScroll.documentView as? ViewportTextView)
    let hit = editor.selectedRange()
    #expect((editor.string as NSString).substring(with: hit) == "LAST WRAPPED MATCH")
    #expect(scroll.contentView.bounds.origin.y > 150_000)
    #expect(editor.layoutManager?.allowsNonContiguousLayout == true)
    let body = try #require(editor.viewportBounds(for: count - 2))
    #expect(leftEditor.viewportBounds(for: count - 2)?.minY == body.minY)
    let manager = try #require(editor.layoutManager)
    let glyph = manager.glyphRange(forCharacterRange: NSRange(location: hit.location, length: 1),
                                  actualCharacterRange: nil)
    let line = manager.lineFragmentRect(forGlyphAt: glyph.location, effectiveRange: nil)
    let hitY = line.minY + editor.textContainerOrigin.y
    #expect(hitY > body.minY && hitY < body.maxY)
    #expect(scroll.contentView.bounds.minY <= hitY && hitY < scroll.contentView.bounds.maxY)
}

@Test @MainActor func expandsOneUnchangedBlockThenTheRest() throws {
    let rows = (0..<26).map { index in
        let left = DiffLine(index: index, text: "source \(index)\n", emphasis: [])
        if index == 13 {
            let right = DiffLine(index: index, text: "changed\n", emphasis: [])
            return DiffRow(left: left, right: right, kind: .modified, change: 0)
        }
        return DiffRow(left: left, right: left, kind: .same, change: nil)
    }
    let model = DiffViewportState()
    let view = NativeDiffView(viewport: model)
    let revision = UUID()
    func render(_ mode: DiffLayout) {
        view.update(revision: revision, rows: rows, mode: mode, wrap: false, numbers: true,
                    collapse: true, selected: 0, jump: 0, search: "", find: 0)
    }
    func text() throws -> String {
        let split = try #require(view.subviews.first as? NSSplitView)
        let editor = try #require((split.arrangedSubviews.first as? NSScrollView)?.documentView as? NSTextView)
        return editor.string
    }
    render(.blocks)
    #expect(try !text().contains("source 5\n"))
    #expect(try !text().contains("source 19\n"))
    view.expandFold(3)
    #expect(try text().contains("source 5\n"))
    #expect(try !text().contains("source 19\n"))
    render(.unified)
    #expect(try text().contains("source 5\n"))
    view.expandFold(17, all: true)
    #expect(try text().contains("source 19\n"))
    #expect(model.expandedAllFolds)
}

@Test @MainActor func grammarColoringResolvesSidesAndKeepsMultilineState() async throws {
    let catalog: TextSyntaxCatalog = try await Core.request("syntax_catalog", [:])
    #expect(catalog.languages.count > 30)
    #expect(catalog.languages.contains("Python"))
    #expect(catalog.languages.contains("Rust"))
    let first = "/* comment\ninline comment continuation\n*/\nlet note = \"🌱\";\n"
    let second = "plain text input\n"
    let pair = Pair.inputs(.text("Fixture.rs", first), .text("Notes.txt", second))
    let comparison = try await TextProcessing.compare(pair, ignoreWhitespace: false, alignment: .center,
                                                       settings: TextProcessing())
    let syntax = try await TextSyntaxColoring.request(rows: try #require(comparison.rows), names: comparison.names,
                                                      language: nil, theme: "InspiredGitHub")
    #expect(syntax.sides[0]?.language == "Rust")
    #expect(syntax.background != nil && syntax.foreground != nil)
    #expect(syntax.sides[1]?.lines.flatMap { $0 }.isEmpty != false)
    let opening = try #require(syntax.runs(side: 0, line: 1)?.first)
    let continuation = try #require(syntax.runs(side: 0, line: 2)?.first)
    #expect(continuation.rgb == opening.rgb)
    let line = "let note = \"🌱\";" as NSString
    let colored = syntax.runs(side: 0, line: 4) ?? []
    #expect(colored.contains { run in
        NSMaxRange(NSRange(location: run.start, length: run.length)) <= line.length
            && line.substring(with: NSRange(location: run.start, length: run.length)).contains("🌱")
    })
    var appearance = TextAppearance()
    appearance.tintEditor = true
    let view = NativeDiffView()
    view.update(revision: UUID(), rows: try #require(comparison.rows), mode: .blocks,
                wrap: false, numbers: true, collapse: false, selected: 0, jump: 0, search: "", find: 0,
                appearance: appearance, syntax: TextSyntaxPresentation(coloring: syntax))
    let split = try #require(view.subviews.first as? NSSplitView)
    let editor = try #require((split.arrangedSubviews.first as? NSScrollView)?.documentView as? NSTextView)
    #expect(editor.textStorage?.attribute(.foregroundColor, at: opening.start, effectiveRange: nil) as? NSColor == opening.color)
    let background = try #require(syntax.background)
    #expect(editor.backgroundColor == NSColor(srgbHex: background))
}

@Test @MainActor func syntaxThemeWorksWithColoringDisabled() async throws {
    let colors = try await SyntaxThemeColors.request("Solarized (light)")
    let background = NSColor(srgbHex: try #require(colors.background))
    let foreground = NSColor(srgbHex: try #require(colors.foreground))
    #expect(ComparisonTheme(colors: colors, tintsWindow: true).chrome != nil)
    #expect(ComparisonTheme(colors: colors, tintsWindow: false).chrome == nil)

    var appearance = TextAppearance()
    appearance.syntax = false
    appearance.tintEditor = true
    let row = DiffLine(index: 0, text: "a shared line\n", emphasis: [])
    let rows = [DiffRow(left: row, right: row, kind: .same, change: nil)]
    let view = NativeDiffView()
    let revision = UUID()
    view.update(revision: revision, rows: rows, mode: .blocks, wrap: false, numbers: true,
                collapse: false, selected: 0, jump: 0, search: "", find: 0, appearance: appearance, theme: colors)
    let split = try #require(view.subviews.first as? NSSplitView)
    let editor = try #require((split.arrangedSubviews.first as? NSScrollView)?.documentView as? NSTextView)
    #expect(editor.backgroundColor == background)
    #expect(editor.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == foreground)
    appearance.tintEditor = false
    view.update(revision: revision, rows: rows, mode: .blocks, wrap: false, numbers: true,
                collapse: false, selected: 0, jump: 0, search: "", find: 0, appearance: appearance, theme: colors)
    #expect(editor.backgroundColor == .textBackgroundColor)
}

@Test func everyThemeHasReadableLightAndDarkPalettes() async throws {
    func luminance(_ color: UInt32) -> Double {
        func linear(_ bits: UInt32) -> Double {
            let channel = Double(bits & 255) / 255
            return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color >> 16) + 0.7152 * linear(color >> 8) + 0.0722 * linear(color)
    }
    var paired = 0
    for theme in TextAppearance.SyntaxTheme.allCases {
        let light = try await SyntaxThemeColors.request(theme.parserTheme(dark: false))
        let dark = try await SyntaxThemeColors.request(theme.parserTheme(dark: true))
        let day = luminance(try #require(light.background))
        let night = luminance(try #require(dark.background))
        #expect(day > night)
        if let tokens = light.tokens {
            paired += 1
            let lightText = [try #require(light.foreground)] + tokens
            let darkText = [try #require(dark.foreground)] + (try #require(dark.tokens))
            for color in lightText { #expect((day + 0.05) / (luminance(color) + 0.05) >= 4.5) }
            for color in darkText { #expect((luminance(color) + 0.05) / (night + 0.05) >= 4.5) }
        }
    }
    #expect(paired == 20)
}

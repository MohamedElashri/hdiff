import Foundation
import SwiftCrossUI

struct MergeDocument: Decodable, Sendable {
    struct Part: Codable, Equatable, Identifiable, Sendable {
        let index: Int
        let a: String
        let base: String?
        let b: String
        var id: Int { index }

        func hasSameAlternatives(as other: Self) -> Bool {
            a == other.a && base == other.base && b == other.b
        }
    }

    struct Region: Decodable, Sendable {
        let index: Int?
        let a: String
        let output: String
        let b: String
    }

    struct Draft: Codable, Sendable {
        var text: String
        let generated: String
        let needsReview: Bool
    }

    enum Choice: String, CaseIterable, Codable, Sendable {
        case a = "A", base = "Base", b = "B", aThenB = "AThenB", bThenA = "BThenA", neither = "Neither"

        var title: String {
            switch self {
            case .a: return "Keep A"
            case .base: return "Keep Base"
            case .b: return "Keep B"
            case .aThenB: return "Keep A Then B"
            case .bThenA: return "Keep B Then A"
            case .neither: return "Keep Neither"
            }
        }
    }

    struct Pick: Encodable {
        let index: Int
        let choice: Choice
    }

    let parts: [Part]
    let unresolved: Int
    var draft: Draft
    let regions: [Region]

    enum Response: Decodable {
        case text(MergeDocument)
        case image

        private enum Key: String, CodingKey { case image }

        init(from decoder: Decoder) throws {
            if try decoder.container(keyedBy: Key.self).decodeIfPresent(Bool.self, forKey: .image) == true {
                self = .image
            } else {
                self = .text(try MergeDocument(from: decoder))
            }
        }
    }

    static func load(_ session: MergeSources, choices: [Int: Choice], draft: Draft) throws -> Self {
        guard case let .text(document) = try response(session, choices: choices, draft: draft) else {
            throw Core.Failure(message: "The merge inputs changed type.")
        }
        return document
    }

    static func response(_ session: MergeSources, choices: [Int: Choice] = [:], draft: Draft? = nil) throws -> Response {
        var input: [String: any Encodable] = [
            "a": session.a, "b": session.b,
            "choices": choices.map { Pick(index: $0.key, choice: $0.value) }
        ]
        if let base = session.base { input["base"] = base }
        if let draft { input["draft"] = draft }
        return try Core.call("merge", input)
    }
}

struct MergeSources: Codable, Sendable {
    let a: SourceInput
    let base: SourceInput?
    let b: SourceInput
    let output: String?
    var names: [String] { [a, b].map { $0.name ?? pathName($0.path ?? "") } }
    var files: FileSnapshot { FileSnapshot(paths: [a.path, base?.path, b.path].compactMap { $0 }) }

    func checkCopyDestination(_ path: String, primary: String?) throws {
        guard let primary = output ?? primary else { return }
        let original = URL(fileURLWithPath: primary).resolvingSymlinksInPath().standardizedFileURL
        let copy = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        if original == copy { throw Core.Failure(message: "Choose a different file for the merged copy.") }
    }
}

struct MergeScreen: View {
    @State private var paneGeometry: TextPaneGeometry?
    @State private var sources: MergeSources
    let workspaceWidth: Double
    let baseComparison: @MainActor @Sendable (SourceInput, SourceInput) -> Void
    let openMerge: @MainActor @Sendable (MergeSources, MergeDocument) -> Void
    let checkpoint: @MainActor @Sendable (MergeTabRecovery) -> Void
    let openCommit: @MainActor @Sendable (String, String) -> Void
    let workspacePalette: ComparisonPalette
    @State private var document: MergeDocument
    @State private var projection: MergeProjection
    @State private var choices: [Int: MergeDocument.Choice] = [:]
    @State private var inputFiles: FileSnapshot
    @State private var layout = TextLayout.blocks
    @State private var active = 0
    @State private var jump = 0
    @State private var revealConflict: Int?
    @State private var wrap = true
    @State private var numbers = true
    @State private var moreChoices = false
    @State private var showingBase = false
    @State private var basePreview: WorkspaceContent?
    @State private var basePreviewSide = 0
    @State private var outputOnly = false
    @State private var editing = false
    @State private var showingInfo = false
    @State private var savedText: String?
    @State private var notice: String?
    @State private var saving = false
    @State private var destination: String?
    @State private var gitContext: MergeGitContext?
    @State private var gitDetails: MergeGitCommit?
    @State private var syntaxResult: (MergeSyntaxRequest, TextSyntaxColoring)?
    @State private var jumpingToConflict = false
    @State private var replacingInput = false
    @Environment(\.chooseFile) private var chooseFile
    @Environment(\.chooseFileSaveDestination) private var chooseFileSaveDestination
    @Environment(\.textAppearance) private var appearance
    @Environment(\.textThemeColors) private var themeColors
    @Environment(\.workspaceShortcut) private var shortcut

    init(sources: MergeSources, document: MergeDocument, workspaceWidth: Double, palette: ComparisonPalette,
         recovery: MergeTabRecovery?,
         baseComparison: @escaping @MainActor @Sendable (SourceInput, SourceInput) -> Void,
         openMerge: @escaping @MainActor @Sendable (MergeSources, MergeDocument) -> Void,
         checkpoint: @escaping @MainActor @Sendable (MergeTabRecovery) -> Void,
         openCommit: @escaping @MainActor @Sendable (String, String) -> Void) {
        _sources = State(wrappedValue: sources)
        self.workspaceWidth = workspaceWidth
        workspacePalette = palette
        self.baseComparison = baseComparison
        self.openMerge = openMerge
        self.checkpoint = checkpoint
        self.openCommit = openCommit
        _document = State(wrappedValue: document)
        let choices = recovery?.choices ?? [:]
        let layout = recovery?.layout ?? .blocks
        let active = min(max(0, recovery?.active ?? 0), max(0, document.parts.count - 1))
        _inputFiles = State(wrappedValue: recovery?.files ?? sources.files)
        _choices = State(wrappedValue: choices)
        _layout = State(wrappedValue: layout)
        _active = State(wrappedValue: active)
        _savedText = State(wrappedValue: recovery?.savedText)
        _destination = State(wrappedValue: recovery?.destination)
        let projection = MergeProjection(regions: document.regions, choices: choices, layout: layout)
        _projection = State(wrappedValue: projection)
        let part = document.parts.indices.contains(active) ? document.parts[active] : nil
        _revealConflict = State(wrappedValue: part?.index)
    }

    private var ready: Bool { document.unresolved == 0 && !document.draft.needsReview }
    private var reviewingDraft: Bool { document.unresolved == 0 && document.draft.text != document.draft.generated }
    private var part: MergeDocument.Part? { document.parts.indices.contains(active) ? document.parts[active] : nil }
    private var changeName: String { sources.base == nil ? "Change" : "Conflict" }
    private var palette: ComparisonPalette {
        var palette = workspacePalette
        if appearance.tintEditor {
            palette.editorBackground = themeColors?.background
            palette.editorForeground = themeColors?.foreground
        }
        return palette
    }

    private var outputName: String { sources.output.map(pathName) ?? "Merged Output" }
    private struct MergeSyntaxRequest: Equatable, Sendable {
        let names: [String]
        let texts: [String]
        let theme: String
    }

    private var syntaxRequest: MergeSyntaxRequest? {
        guard appearance.syntax else { return nil }
        let texts = [document.regions.map(\.a).joined(), document.draft.text, document.regions.map(\.b).joined()]
        let limit = appearance.syntaxThreshold.rawValue
        guard limit == 0 || texts.allSatisfy({ $0.utf8.count <= limit }) else { return nil }
        return MergeSyntaxRequest(names: [sources.names[0], sources.output.map(pathName) ?? sources.names[0], sources.names[1]],
                                  texts: texts, theme: appearance.theme.parserName(dark: palette.dark))
    }

    private func updateDraft(_ text: String) {
        guard editing, document.draft.text != text else { return }
        document.draft.text = text
        updateDirty()
    }

    var body: some View {
        AllocatedGeometry { size in
            workspace(width: max(workspaceWidth, size.width))
        }
        .frame(minWidth: 880, minHeight: 460)
        .onChange(of: layout) { updateDirty() }
        .onChange(of: active) { basePreview = nil; updateDirty() }
        .task(id: syntaxRequest) {
            guard let request = syntaxRequest else { syntaxResult = nil; return }
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .utility) {
                try? TextSyntaxColoring.load(names: request.names, texts: request.texts, theme: request.theme)
            }.value
            if let result, !Task.isCancelled { syntaxResult = (request, result) }
        }
        .task(id: sources.output ?? destination) {
            guard let output = sources.output ?? destination else { gitContext = nil; return }
            let context = await Task.detached(priority: .utility) {
                MergeGitContext.read(output: URL(fileURLWithPath: output))
            }.value
            if !Task.isCancelled { gitContext = context }
        }
        .onChange(of: shortcut) {
            guard let shortcut else { return }
            switch shortcut.action {
            case .save: if ready && !saving { beginSave() }
            case .saveCopy: if ready && !saving { beginSave(asCopy: true) }
            case .copyOutput: if ready { copyText(document.draft.text) }
            case let .mergeChoice(choice):
                if let part, choice != .base || part.base != nil { pick(choice, part: part) }
            case let .change(direction): moveConflict(direction, in: projection)
            case let .layout(index):
                if TextLayout.allCases.indices.contains(index) { selectLayout(TextLayout.allCases[index]) }
            default: break
            }
        }
    }

    private func workspace(width: Double) -> some View {
        VStack(spacing: 0) {
            WorkspaceHeading(title: sources.names.joined(separator: " | "), detail: status, palette: palette) {
                Button(outputOnly ? "Review Versions" : "Show Output Only") { outputOnly.toggle() }
                Button(editing ? "Read Output" : "Edit Output") { editing.toggle() }.disabled(document.unresolved > 0)
                Button("Copy Merged Output") {
                    copyText(document.draft.text)
                    notice = "Merged output copied to clipboard."
                }
                Button("Save Merged Copy…") { beginSave(asCopy: true) }.disabled(!ready || saving)
                ChromeButton(title: "Files Info", icon: .info, palette: palette, active: showingInfo) { showingInfo.toggle() }
            }
            if let gitContext {
                MergeGitContextBar(context: gitContext, details: $gitDetails, palette: palette, open: openCommit)
            }
            if showingInfo {
                FileComparisonPanel(request: .init(names: sources.names, pair: .inputs(sources.a, sources.b),
                    readsText: true), palette: palette) { showingInfo = false }
            }
            if outputOnly {
                VStack(spacing: 0) {
                    heading(outputName, side: 1)
                    continuousMerge(projection.pages.flatMap { $0 }, sides: [1], onlyOutput: true)
                }
            } else {
                surface(projection.pages.flatMap { $0 }, width: width)
            }
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
            if jumpingToConflict { conflictPicker(width: width) }
            if moreChoices, let part { choiceBar(part) }
            if showingBase { baseBar }
            if let basePreview {
                HStack {
                    Button("Compare Entire Files") {
                        guard let base = sources.base else { return }
                        baseComparison(base, basePreviewSide == 0 ? sources.a : sources.b)
                    }
                    Spacer(minLength: 0)
                    Button("Close Base Preview") { self.basePreview = nil }
                }.padding(6)
                SummaryPreview(title: basePreviewSide == 0 ? "Base to A" : "Base to B",
                               content: basePreview, width: width, palette: palette) { _ in
                    if let base = sources.base { baseComparison(base, basePreviewSide == 0 ? sources.a : sources.b) }
                }.frame(height: 185)
            }
            palette.rule.frame(height: 1)
            controls
        }
    }

    private func surface(_ bands: [MergeProjection.Band], width: Double) -> some View {
        let sides = layout == .unified ? [0, 1] : [0, 1, 2]
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                let columns = paneGeometry?.splits(for: width, count: sides.count)
                ForEach(Array(sides.enumerated()), id: \.element) { index, side in
                    if index > 0 { palette.rule.frame(width: 5) }
                    let divider = index + 1 < sides.count ? 5.0 : 0
                    let measured = columns.map { $0[index + 1] - $0[index] - divider }
                    heading(title(side), side: side)
                        .frame(width: max(0, measured ?? (width - Double(sides.count - 1) * 5) / Double(sides.count)))
                }
            }
            .frame(height: 28)
            palette.rule.frame(height: 1)
            continuousMerge(bands, sides: sides)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.codeCanvas)
    }

    private func continuousMerge(_ bands: [MergeProjection.Band], sides: [Int], onlyOutput: Bool = false) -> some View {
        let wantsDraft = editing || reviewingDraft || onlyOutput
        let target = revealConflict.flatMap { conflict in bands.first { $0.conflict == conflict }?.id } ?? 0
        let outputLane = sides.firstIndex(of: 1)
        let coloring = syntaxResult.flatMap { $0.0 == syntaxRequest ? $0.1 : nil }
        let lanes = sides.map { side in
            if side == 1 && wantsDraft { return draftLines(bands, coloring: coloring) }
            return bands.flatMap { band in
                let lines = band.columns[side]
                let count = layout == .blocks && !wantsDraft ? band.height : max(1, lines.count)
                return (0..<count).map { index in
                    let line = lines.indices.contains(index) ? lines[index] : nil
                    let source = line?.source ?? side
                    let kind = band.tones[source]
                    let highlighted = band.conflict != nil && band.conflict == part?.index
                    let text = line?.text ?? ""
                    let spans = coloring?.foregrounds(side: source, index: (line?.number ?? 0) - 1, text: text)
                        .map { ContinuousLine.Span(range: $0.range, color: $0.rgb, foreground: true) } ?? []
                    return ContinuousLine(text: text, anchor: band.id * 64 + index, number: line?.number ?? 0,
                                          background: band.unresolved && source != 1
                                            ? palette.conflictHighlight
                                            : palette.fillRGB(kind, selected: highlighted),
                                          gutter: palette.gutterRGB(kind), spans: spans,
                                          synthetic: line == nil, source: line?.source ?? -1)
                }
            }
        }
        let conflicts = Dictionary(uniqueKeysWithValues: bands.compactMap { band in
            band.conflict.map { (band.id, $0) }
        })
        var content = ContinuousTextContent(lanes: lanes, appearance: appearance, wrap: wrap,
                                          numbers: numbers, palette: palette, jump: jump, anchor: target * 64,
                                          alignedBlocks: layout == .blocks && !wantsDraft)
        content.labels = sides.map { $0 == 1 ? "Merged Output" : (layout == .unified ? "Merge Alternatives" : title($0)) }
        if wantsDraft, let outputLane {
            content.draft = .init(lane: outputLane, text: document.draft.text, editing: editing)
        }
        return ContinuousText(content: content, select: { line in
            if let conflict = conflicts[line / 64] { select(conflict) }
        }, draftChanged: { updateDraft($0) }, contextActions: { lane, anchor, source in
            if lane == outputLane, document.unresolved == 0, !editing {
                return [ContextAction(title: "Edit Output") { editing = true }]
            }
            guard source == 0 || source == 2, let conflict = conflicts[anchor / 64],
                  let part = document.parts.first(where: { $0.index == conflict }) else { return [] }
            let choice: MergeDocument.Choice = source == 0 ? .a : .b
            return [ContextAction(title: choice.title, enabled: choices[conflict] != choice) {
                select(conflict)
                pick(choice, part: part)
            }]
        }, layoutChanged: { if !onlyOutput && paneGeometry != $0 { paneGeometry = $0 } })
    }

    private func draftLines(_ bands: [MergeProjection.Band], coloring: TextSyntaxColoring?) -> [ContinuousLine] {
        let original = bands.flatMap { band in
            band.columns[1].enumerated().map { (text: $0.element.text, anchor: band.id * 64 + $0.offset) }
        }
        let text = document.draft.text
        var lines: [(Substring, Character?)] = []
        var start = text.startIndex
        var cursor = start
        while cursor < text.endIndex {
            if text[cursor].isNewline {
                lines.append((text[start..<cursor], text[cursor]))
                start = text.index(after: cursor)
            }
            text.formIndex(after: &cursor)
        }
        lines.append((text[start...], nil))
        let common = min(lines.count, original.count)
        let prefix = (0..<common).prefix(while: { lines[$0].0 == original[$0].text[...] }).count
        let suffix = (0..<(common - prefix)).prefix(while: {
            lines[lines.count - 1 - $0].0 == original[original.count - 1 - $0].text[...]
        }).count
        return lines.enumerated().map { index, line in
            let reference: Int
            if index < prefix { reference = index }
            else if index >= lines.count - suffix { reference = index + original.count - lines.count }
            else {
                let remaining = max(1, lines.count - suffix - prefix)
                reference = prefix + (index - prefix) * max(0, original.count - suffix - prefix) / remaining
            }
            let anchor = original.isEmpty ? 0 : original[min(reference, original.count - 1)].anchor
            let text = String(line.0)
            let spans = coloring?.foregrounds(side: 1, index: index, text: text)
                .map { ContinuousLine.Span(range: $0.range, color: $0.rgb, foreground: true) } ?? []
            return ContinuousLine(text: text, anchor: anchor, number: index + 1,
                                  background: palette.fillRGB(.same, selected: false), gutter: palette.gutterRGB(.same),
                                  spans: spans, endsLine: line.1 != nil, originalEnding: line.1, source: 1)
        }
    }

    private func title(_ side: Int) -> String {
        switch side {
        case 0: return layout == .unified ? "Versions A and B" : sources.names[0]
        case 1: return outputName
        default: return sources.names[1]
        }
    }

    private func heading(_ title: String, side: Int) -> some View {
        HStack(spacing: 6) {
            if side == 1 { ChromeIcon.file.outline(palette.muted) }
            else { SideBadge(side: side == 0 ? 0 : 1, palette: palette) }
            Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .contextActions(side == 1 ? [] : sourceActions(side))
        .padding(.horizontal, 8)
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: 28)
        .background(palette.chrome)
    }

    private func sourceActions(_ side: Int) -> [ContextAction] {
        let available = side == 0 && layout == .unified ? [0, 2] : [side]
        return available.flatMap { side in
            let a = side == 0
            let label = a ? "A" : "B"
            let source = a ? sources.a : sources.b
            var items = [ContextAction(title: "Replace \(label)…", enabled: !replacingInput) {
                Task { @MainActor in
                    guard let url = await chooseFile(title: "Choose Version \(label)", allowSelectingFiles: true,
                                                     allowSelectingDirectories: false) else { return }
                    let replacement = SourceInput.file(url.path)
                    changeInputs(a: a ? replacement : sources.a, base: sources.base, b: a ? sources.b : replacement)
                }
            }]
            if let path = source.path {
                items.append(ContextAction(title: "Reveal \(label) in Files") {
                    Task { @MainActor in
                        do { try await Task.detached { try DesktopFiles.reveal(path) }.value }
                        catch { notice = error.localizedDescription }
                    }
                })
            }
            return items
        }
    }

    private struct ConflictEntry: Identifiable {
        let index: Int
        let id: Int
    }

    private func conflictPicker(width: Double) -> some View {
        let entries = document.parts.enumerated().map { ConflictEntry(index: $0.offset, id: $0.element.index) }
        return WorkspaceRows(rows: entries, width: max(0, width - 12), palette: palette, rowHeight: 32,
                             reveal: part?.index) { entry, _ in
            Button("\(changeName) \(entry.index + 1) · \(choices[entry.id]?.title ?? "Unresolved")") {
                select(entry.id)
                reveal(part, in: projection)
                jumpingToConflict = false
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: min(180, Double(entries.count) * 32))
        .padding(6)
    }

    private func choiceBar(_ part: MergeDocument.Part) -> some View {
        HStack(spacing: 5) {
            if let base = part.base {
                Button("Keep Base") { pick(.base, part: part) }
                Button("Compare Base to A") { openBase(base, side: 0, text: part.a) }
                Button("Compare Base to B") { openBase(base, side: 1, text: part.b) }
            }
            ForEach([MergeDocument.Choice.aThenB, .bThenA, .neither], id: \.self) { choice in
                Button(choice.title) { pick(choice, part: part) }
            }
            Spacer(minLength: 0)
        }
        .padding(6)
    }

    private var baseBar: some View {
        let name = sources.base?.name ?? sources.base?.path.map(pathName)
        let title = name == nil ? "Choose Base…" : "Change Base…"
        return HStack(spacing: 8) {
            Text(name.map { "Base · \($0)" } ?? "No merge base").lineLimit(1).font(.system(size: 12))
            PathPickerButton(title: title, onPick: { changeBase(.file($0)) }) {
                Text(title).padding(.horizontal, 7).padding(.vertical, 4).background(palette.pill)
            }
            if sources.base != nil { Button("Remove Base") { changeBase(nil) } }
            Spacer(minLength: 0)
        }
        .padding(6)
    }

    private var controls: some View {
        HStack(spacing: 5) {
            ForEach(TextLayout.allCases, id: \.self) { mode in
                Button {
                    selectLayout(mode)
                } label: {
                    Text(mode.rawValue).untruncatedLabel().font(.system(size: 11))
                        .frame(width: 53, height: 23)
                        .background(mode == layout ? palette.selectedList : palette.pill)
                }
                .buttonStyle(.plain)
            }
            ChromeButton(title: "Wrap Lines", icon: .collapse, palette: palette, active: wrap) { wrap.toggle() }
            ChromeButton(title: "Line Numbers", icon: .numbers, palette: palette, active: numbers) { numbers.toggle() }
            Spacer(minLength: 1)
            if let part {
                Button("Keep A") { pick(.a, part: part) }.disabled(choices[part.index] == .a)
                Button("More") {
                    showingBase = false
                    moreChoices.toggle()
                }.help("More Merge Choices")
                Button("Undo") { pick(nil, part: part) }.disabled(choices[part.index] == nil).help("Undo Choice")
                Button("Keep B") { pick(.b, part: part) }.disabled(choices[part.index] == .b)
            }
            Spacer(minLength: 1)
            ChromeButton(title: "Merge Base", icon: .mergeBase, palette: palette, active: showingBase) {
                moreChoices = false
                showingBase.toggle()
            }

            if part != nil {
                ChromeButton(title: "Previous \(changeName)", icon: .up, palette: palette, enabled: document.parts.count > 1) { moveConflict(-1, in: projection) }
                Button("\(changeName) \(active + 1) of \(document.parts.count)") { jumpingToConflict.toggle() }
                    .help("Jump to \(changeName)")
                ChromeButton(title: "Next \(changeName)", icon: .down, palette: palette, enabled: document.parts.count > 1) { moveConflict(1, in: projection) }
            }
            if document.draft.needsReview { Button("Confirm Edits") { confirmDraft() } }
            Button("Copy Output") { copyText(document.draft.text) }.disabled(!ready)
            Button("Save Output") { beginSave() }.disabled(!ready || saving)
        }
        .padding(.horizontal, 7)
        .frame(height: 36)
        .background(palette.chrome)
    }

    private func select(_ conflict: Int) {
        guard let index = document.parts.firstIndex(where: { $0.index == conflict }) else { return }
        active = index
    }

    private func selectLayout(_ mode: TextLayout) {
        guard layout != mode else { return }
        layout = mode
        projection = MergeProjection(regions: document.regions, choices: choices, layout: mode)
        reveal(part, in: projection)
    }

    private func reveal(_ part: MergeDocument.Part?, in projection: MergeProjection) {
        revealConflict = part?.index
        jump += 1
    }

    private func moveConflict(_ direction: Int, in projection: MergeProjection) {
        guard !document.parts.isEmpty else { return }
        active = (active + direction + document.parts.count) % document.parts.count
        reveal(part, in: projection)
    }

    private func openBase(_ base: String, side: Int, text: String) {
        let name = sources.base?.name ?? sources.base?.path.map(pathName) ?? "Base"
        do {
            basePreview = try .compare(.inputs(.text(name, base), .text(sources.names[side], text)))
            basePreviewSide = side
        } catch { notice = error.localizedDescription }
    }

    private func changeBase(_ base: SourceInput?) {
        changeInputs(a: sources.a, base: base, b: sources.b)
    }

    private func changeInputs(a: SourceInput, base: SourceInput?, b: SourceInput) {
        guard !replacingInput else { return }
        let dirty = isDirty
        let previous = sources
        let next = MergeSources(a: a, base: base, b: b, output: dirty ? nil : sources.output)
        replacingInput = true
        Task { @MainActor in
            defer { replacingInput = false }
            do {
                let response = try await Task.detached { try MergeDocument.response(next) }.value
                guard case let .text(rebuilt) = response else {
                    throw Core.Failure(message: "Choose text files for this merge.")
                }
                showingBase = false
                basePreview = nil
                if dirty || isDirty {
                    let copy = MergeSources(a: next.a, base: next.base, b: next.b, output: nil)
                    openMerge(copy, rebuilt)
                    return
                }
                guard sources.a == previous.a && sources.b == previous.b && sources.base == previous.base else { return }
                let destinationChanged = sources.a != next.a || sources.b != next.b
                sources = next
                if destinationChanged && next.output == nil { destination = nil }
                inputFiles = next.files
                document = rebuilt
                choices = [:]
                savedText = nil
                active = 0
                editing = false
                projection = MergeProjection(regions: rebuilt.regions, choices: [:], layout: layout)
                reveal(part, in: projection)
                notice = nil
                updateDirty()
            } catch { notice = error.localizedDescription }
        }
    }

    private var status: String {
        if document.unresolved > 0 {
            return "\(document.unresolved) unresolved \(changeName.lowercased())\(document.unresolved == 1 ? "" : "s")"
        }
        if document.draft.needsReview { return "Review the edited merge output" }
        return "All conflicts resolved"
    }

    private func pick(_ choice: MergeDocument.Choice?, part: MergeDocument.Part) {
        var next = choices
        next[part.index] = choice
        do {
            let refreshed = try MergeDocument.load(sources, choices: next, draft: document.draft)
            guard refreshed.parts.map(\.index) == document.parts.map(\.index),
                  zip(refreshed.parts, document.parts).allSatisfy({
                      $0.a == $1.a && $0.base == $1.base && $0.b == $1.b
                  }) else {
                throw Core.Failure(message: "An input changed. Reopen the merge to review the new contents.")
            }
            choices = next
            document = refreshed
            editing = false
            moreChoices = false
            projection = MergeProjection(regions: refreshed.regions, choices: next, layout: layout)
            updateDirty()
        } catch { notice = error.localizedDescription }
    }

    private func confirmDraft() {
        do {
            document.draft = try Core.call("confirm_draft", ["draft": document.draft])
            updateDirty()
        } catch { notice = error.localizedDescription }
    }

    private func beginSave(asCopy: Bool = false) {
        if !asCopy, let path = sources.output ?? destination { save(path, asCopy: false); return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            let name = (sources.output ?? destination).map(pathName) ?? "merged.txt"
            if let url = await chooseFileSaveDestination(title: asCopy ? "Save Merged Copy" : "Save Merged Output",
                                                        defaultFileName: name), ready {
                save(url.path, asCopy: asCopy)
            }
        }
    }

    private func save(_ path: String, asCopy: Bool) {
        do {
            if asCopy { try sources.checkCopyDestination(path, primary: destination) }
            try Core.save(document.draft.text, to: path)
            if !asCopy {
                if sources.output == nil { destination = path }
                savedText = document.draft.text
                updateDirty()
            }
            notice = "Saved \(path)"
        } catch { notice = error.localizedDescription }
    }

    private var isDirty: Bool {
        if let savedText {
            return document.draft.text != savedText
        } else {
            return !choices.isEmpty || document.draft.text != document.draft.generated
        }
    }

    private func updateDirty() {
        checkpoint(MergeTabRecovery(sources: sources, files: inputFiles, choices: choices, draft: document.draft,
                                    savedText: savedText, layout: layout, active: active, destination: destination,
                                    parts: document.parts))
    }
}

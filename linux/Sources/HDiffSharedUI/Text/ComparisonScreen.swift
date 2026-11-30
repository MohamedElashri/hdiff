import Foundation
import CGtk
import Gtk
import GtkBackend
import SwiftCrossUI

struct ComparisonScreen: View {
    private struct FindRequest: Equatable, Sendable {
        let revision: UUID
        let edits: [Int: MergeDocument.Choice]
        let query: String
        let scope: SearchScope
    }

    private struct FindResult: Sendable {
        let request: FindRequest
        var matches: [Int] = []
        var highlights: [[Int: [DiffDocument.ByteRange]]] = [[:], [:]]

        init?(request: FindRequest, rows: [DiffDocument.Row]) {
            self.request = request
            let sides = [0, 1].filter { request.scope.includes($0) }
            for (rowIndex, row) in rows.enumerated() {
                if Task.isCancelled { return nil }
                var found = false
                for side in sides {
                    guard let line = side == 0 ? row.left : row.right else { continue }
                    let text = line.text
                    var start = text.startIndex
                    var offset = 0
                    var ranges: [DiffDocument.ByteRange] = []
                    while start < text.endIndex,
                          let match = text.range(of: request.query, options: .caseInsensitive, range: start..<text.endIndex),
                          !match.isEmpty {
                        if Task.isCancelled { return nil }
                        found = true
                        // The native pane paints the line without its terminator.
                        if match.upperBound == text.endIndex && line.hasLineEnding { break }
                        let from = offset + text[start..<match.lowerBound].utf8.count
                        offset = from + text[match].utf8.count
                        ranges.append(.init(start: from, end: offset))
                        start = match.upperBound
                    }
                    if !ranges.isEmpty {
                        highlights[side][line.index] = ranges
                    }
                }
                if found { matches.append(rowIndex) }
            }
        }
    }

    private struct LaneInputs: Equatable {
        let revision: UUID
        let edits: [Int: MergeDocument.Choice]
        let layout: TextLayout
        let collapsed: Bool
        let expanded: Set<Int>
        let palette: ComparisonPalette
        let change: Int?
        let query: String
        let scope: SearchScope
        let syntax: TextSyntaxJob?
        let whitespace: WhitespaceVisibility
    }

    // Kept across layout passes. Updating it does not invalidate the view.
    private final class LaneCache: ObservableObject {
        var inputs: LaneInputs?
        var lanes: [[ContinuousLine]] = []
    }

    @State private var paneGeometry: TextPaneGeometry?
    @State private var laneCache = LaneCache()
    @State private var document: DiffDocument
    @State private var layout = TextLayout.blocks
    @State private var showShelf = true
    @State private var changesWidth: Double?
    @State private var showChanges = true
    @State private var lineNumbers = true
    @State private var collapse = false
    @State private var wrap = true
    @State private var expandedFolds: Set<Int> = []
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.textAppearance) private var appearance
    @Environment(\.textThemeColors) private var themeColors
    @Environment(\.comparisonColors) private var comparisonColors
    @Environment(\.chooseFileSaveDestination) private var chooseFileSaveDestination
    @AppStorage("linuxTextFilters") private var customFilters: [TextProcessing.Filter] = []
    @State private var editingFilters = false
    @State private var showExport = false
    @State private var showReportOptions = false
    @State private var reportPaper: ReportPaper? = .letter
    @State private var reportFont: ReportFontSize? = .nine
    @State private var reportLandscape = false
    @AppStorage("linuxExternalTextEditor") private var externalEditor = DesktopFiles.TextEditor.system
    @State private var showInfo = false
    @State private var reportWindow = ReportWindow()
    @State private var exporting = false
    @State private var readerMode = false
    @State private var query = ""
    @State private var findResult: FindResult?
    @State private var showFind = false
    @State private var searchScope = SearchScope.both
    @State private var whitespace = WhitespaceVisibility.hidden
    @State private var showSyntax = false
    @State private var syntaxChoice = SyntaxChoice.automatic
    @State private var syntaxLanguages: [String] = []
    @State private var syntaxResponse: (job: TextSyntaxJob, coloring: TextSyntaxColoring)?
    let active: Bool
    let inline: Bool
    let checkpoint: @MainActor @Sendable (ComparisonPair, TextTabOptions) -> Void
    @State private var showProcessing = false
    @State private var processing = TextProcessing()
    @State private var notice: String?
    @State private var firstRow = 0
    @State private var selectedChange: Int?
    @State private var selectedMatch: Int?
    @State private var scrollRevision = 0
    @State private var edits: TextEdits
    @State private var stagedPreview: [DiffDocument.Row]?
    @State private var savingEdits = false
    @State private var reloading = false
    @State private var pendingRefresh = false
    @State private var findFocusRequest = 0
    @State private var findFocus = FindFocus()
    @State private var showEditOptions = false
    @Environment(\.workspaceShortcut) private var shortcut
    let saving: @MainActor @Sendable (Bool) -> Void
    let didSave: @MainActor @Sendable (ComparisonPair) -> Bool
    let openMerge: @MainActor @Sendable (MergeSources) -> Void
    @Binding var shelfItems: [ShelfItem]
    let compareFromShelf: @MainActor @Sendable (SourceInput, SourceInput) -> Void
    let fileHistory: @MainActor @Sendable (String) -> Void

    private let centerWidth = 24.0

    init(document: DiffDocument, active: Bool, options: TextTabOptions?, inline: Bool = false, shelfItems: Binding<[ShelfItem]>,
         compareFromShelf: @escaping @MainActor @Sendable (SourceInput, SourceInput) -> Void,
         fileHistory: @escaping @MainActor @Sendable (String) -> Void,
         saving: @escaping @MainActor @Sendable (Bool) -> Void,
         didSave: @escaping @MainActor @Sendable (ComparisonPair) -> Bool,
         openMerge: @escaping @MainActor @Sendable (MergeSources) -> Void,
         checkpoint: @escaping @MainActor @Sendable (ComparisonPair, TextTabOptions) -> Void) {
        self.active = active
        self.inline = inline
        self.checkpoint = checkpoint
        self.saving = saving
        self.didSave = didSave
        self.openMerge = openMerge
        _shelfItems = shelfItems
        self.compareFromShelf = compareFromShelf
        self.fileHistory = fileHistory
        _document = State(wrappedValue: document)
        let choices = options?.staged.flatMap { $0.stamps == document.textStamps ? $0.choices : nil } ?? [:]
        let restored = TextEdits(choices: choices)
        _edits = State(wrappedValue: restored)
        _stagedPreview = State(wrappedValue: choices.isEmpty ? nil : restored.preview(document.rows))
        if let staged = options?.staged, staged.stamps != document.textStamps {
            _notice = State(wrappedValue: "Some staged choices could not be restored because the files changed.")
        }
        if let options {
            _layout = State(wrappedValue: options.layout)
            _showShelf = State(wrappedValue: options.shelf)
            _showChanges = State(wrappedValue: options.changes)
            _lineNumbers = State(wrappedValue: options.numbers)
            _collapse = State(wrappedValue: options.collapse)
            _wrap = State(wrappedValue: options.wrap ?? true)
            _whitespace = State(wrappedValue: options.whitespace ?? .hidden)
            _changesWidth = State(wrappedValue: options.changesWidth)
            _syntaxChoice = State(wrappedValue: options.syntax)
        }
    }

    private var options: TextTabOptions {
        TextTabOptions(layout: layout, shelf: showShelf, changes: showChanges, numbers: lineNumbers,
                       collapse: collapse, syntax: syntaxChoice, staged: edits.choices.isEmpty ? nil
                        : StagedTextRecovery(stamps: document.textStamps, choices: edits.choices), wrap: wrap,
                       whitespace: whitespace, changesWidth: changesWidth)
    }
    private var dark: Bool { colorScheme == .dark }

    private var displayNames: [String] {
        guard let sources = document.pair.sources else { return document.names }
        return sources.enumerated().map { side, source in
            shelfItems.first { $0.source == source }?.displayName ?? document.names[side]
        }
    }

    private var palette: ComparisonPalette {
        ComparisonPalette(dark: dark, windowTint: appearance.tintWindow ? themeColors?.background : nil,
                          editorBackground: appearance.tintEditor ? themeColors?.background : nil,
                          editorForeground: appearance.tintEditor ? themeColors?.foreground : nil,
                          colors: comparisonColors)
    }

    private var automaticallyPaused: Bool { appearance.pausesAutomaticColoring(byteCounts: document.textSizes) }

    private var syntaxJob: TextSyntaxJob? {
        guard edits.choices.isEmpty else { return nil }
        switch syntaxChoice {
        case .none: return nil
        case .automatic where !appearance.syntax || automaticallyPaused: return nil
        default:
            return TextSyntaxJob(revision: document.revision, theme: appearance.theme.parserName(dark: dark),
                                 language: syntaxChoice.language)
        }
    }

    private var coloring: TextSyntaxColoring? {
        guard let response = syntaxResponse, response.job == syntaxJob else { return nil }
        return response.coloring
    }
    private var change: Int? { selectedChange ?? (document.changes.isEmpty ? nil : 0) }
    private var visibleRows: [DiffDocument.Row] { stagedPreview ?? document.rows }
    private var findRequest: FindRequest? {
        query.isEmpty ? nil : FindRequest(revision: document.revision, edits: edits.choices, query: query, scope: searchScope)
    }
    private var currentFind: FindResult? {
        guard let findResult, findResult.request == findRequest else { return nil }
        return findResult
    }
    private var canChangeInputs: Bool { edits.choices.isEmpty && !savingEdits && !reloading }

    private var writableSides: [Bool] {
        guard !processing.isActive, document.textStamps.count == 2, document.textPaths.count == 2 else {
            return [false, false]
        }
        return document.textPaths.map { path in
            path.map { !WorkspaceStore.isManagedSnapshot($0) && FileManager.default.isWritableFile(atPath: $0) } ?? false
        }
    }

    var body: some View {
        let requestedJob = active ? syntaxJob : nil
        let requestedFind = findRequest
        Group {
            if editingFilters {
                TextFilterEditor(filters: customFilters, palette: palette, cancel: { editingFilters = false }) { updated in
                    customFilters = updated
                    refreshFilters(updated)
                    editingFilters = false
                }
            } else {
                GeometryReader { geometry in
                    workspace(width: max(Double(geometry.size.width), inline ? 320 : 720))
                }
            }
        }
        .onChange(of: customFilters) { refreshFilters(customFilters) }
        .onChange(of: options) { checkpoint(document.pair, options) }
        .onChange(of: collapse) { expandedFolds = [] }
        .onChange(of: document.revision) { checkpoint(document.pair, options) }
        .onChange(of: shortcut) {
            if active, let shortcut { Task { @MainActor in handle(shortcut.action) } }
        }
        .onAppear { checkpoint(document.pair, options) }
        .inspectWindow { reportWindow.pointer = UnsafeMutableRawPointer($0.widgetPointer) }
        .onFileChanges(active && appearance.refreshOnChanges ? document.files : nil) { await refreshFiles() }
        .task(id: requestedFind) { await search(requestedFind) }
        .task(id: requestedJob) { await loadSyntax(requestedJob) }
        .task(id: showSyntax) { if showSyntax { await loadSyntaxCatalog() } }
        .frame(minWidth: inline ? 320 : 720, minHeight: inline ? 280 : 460)
        .foregroundColor(palette.text)
        .background(palette.canvas)
    }

    private func workspace(width: Double) -> some View {
        let sidebarWidth = showChanges && !readerMode ? min(changesWidth ?? 300, width * 0.45) : 0
        let canvasWidth = width - sidebarWidth - (sidebarWidth > 0 ? ResizeGrip.thickness : 0)
        let splitWidth = ((canvasWidth - centerWidth) / 2).rounded(.down)
        let digitCount = String(max(1, document.rows.count)).count
        let numberWidth = max(25, ceil(Double(digitCount * appearance.fontSize) * 0.65) + 3)
        let presentation = DiffPresentation(
            layout: layout, canvasWidth: canvasWidth, leftWidth: splitWidth, centerWidth: centerWidth,
            palette: palette, lineNumbers: lineNumbers && !readerMode, change: change,
            query: showFind ? currentFind?.request.query ?? "" : "",
            searchScope: searchScope, coloring: coloring, appearance: appearance, numberWidth: numberWidth,
            whitespace: whitespace
        )
        return VStack(spacing: 0) {
            titleBar
            if !inline && showShelf && !readerMode, let pair = document.pair.sources {
                FileShelf(items: $shelfItems, sources: pair, width: width, palette: palette, type: "Text", acceptsText: true,
                          acceptsChanges: canChangeInputs, assign: { assign($0, side: $1) }, compare: compareFromShelf,
                          history: fileHistory, reportError: { notice = $0 })
                horizontalRule
            }
            HStack(spacing: 0) {
                sources(width: canvasWidth)
                if sidebarWidth > 0 { palette.chrome.frame(width: sidebarWidth + ResizeGrip.thickness, height: 26) }
            }
            horizontalRule
            if showInfo {
                FileComparisonPanel(request: .init(names: document.names, pair: document.pair, revision: document.revision,
                                                   readsText: true, paths: document.textPaths.count == 2 ? document.textPaths : nil,
                                                   sizes: document.textSizes), palette: palette) { showInfo = false }
                horizontalRule
            }
            if showFind {
                findBar
                horizontalRule
            }
            HStack(alignment: .top, spacing: 0) {
                comparison(presentation)
                if showChanges && !readerMode {
                    ResizeGrip { changesWidth = min(width * 0.45, max(145, sidebarWidth - $0)) }
                    TextChangeList(changes: document.changes, change: change, staged: Set(edits.choices.keys),
                                   width: sidebarWidth, palette: palette) { selectChange($0) }
                }
            }
            .frame(maxHeight: .infinity)
            horizontalRule
            if let notice {
                HStack {
                    Text(notice).font(.system(size: 12)).lineLimit(2)
                    Spacer()
                    Button("Dismiss") { self.notice = nil }.buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                horizontalRule
            }
            if showExport {
                VStack(spacing: 4) {
                    HStack(spacing: 7) {
                        Button("Copy Patch to Clipboard") { exportPatch(copy: true) }
                            .disabled(exporting || processing.changesText || !canChangeInputs)
                        Button("Save Patch File…") { exportPatch(copy: false) }
                            .disabled(exporting || processing.changesText || !canChangeInputs)
                        Spacer(minLength: 0)
                        ForEach(WhitespaceVisibility.allCases, id: \.self) { visibility in
                            Button(visibility.rawValue) { whitespace = visibility }.disabled(whitespace == visibility)
                        }
                    }
                    HStack(spacing: 7) {
                        Button("Export HTML…") { exportReport(html: true) }.disabled(exporting)
                        Button("Export PDF…") { exportReport(html: false) }.disabled(exporting)
                        Button("Print Comparison…") { printComparison() }.disabled(exporting)
                        Button("Page Setup") { showReportOptions.toggle() }
                        if let a = editorPath(side: 0) {
                            Button("Open A in Editor") { openEditor(a, side: 0) }
                        }
                        if let b = editorPath(side: 1) {
                            Button("Open B in Editor") { openEditor(b, side: 1) }
                        }
                        Spacer(minLength: 0)
                        Toggle("Wrap Lines", isOn: $wrap)
                    }
                    if showReportOptions {
                        HStack(spacing: 8) {
                            Text("PDF Paper").font(.system(size: 11))
                            Picker(of: ReportPaper.allCases, selection: $reportPaper).frame(width: 110)
                            Toggle("PDF Landscape", isOn: $reportLandscape)
                            Text("Text Size").font(.system(size: 11))
                            Picker(of: ReportFontSize.allCases, selection: $reportFont).frame(width: 82)
                            Button("Email HTML…") { exportReport(html: true, email: true) }.disabled(exporting)
                            Button("Email PDF…") { exportReport(html: false, email: true) }.disabled(exporting)
                            Spacer(minLength: 0)
                        }
                    }
                }.padding(6)
                horizontalRule
            }
            if showEditOptions { editOptions }
            footer
        }
        .background(palette.chrome)
        .overlay(alignment: .bottomLeading) {
            if showSyntax {
                ZStack(alignment: .bottomLeading) {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                        .onTapGesture { showSyntax = false }
                    SyntaxMenu(choice: syntaxChoice, languages: syntaxLanguages, paused: automaticallyPaused,
                               palette: palette) { choice in
                        syntaxChoice = choice
                        showSyntax = false
                    }
                    .padding(.leading, 182)
                    .padding(.bottom, 33)
                }
            } else if showProcessing {
                ZStack(alignment: .bottomLeading) {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .onTapGesture { showProcessing = false }
                    TextProcessingMenu(processing: processing, palette: palette, custom: customFilters, edit: {
                        showProcessing = false
                        editingFilters = true
                    }) { next in
                        showProcessing = false
                        load(document.pair, processing: next)
                    }
                    .padding(.leading, 96)
                    .padding(.bottom, 33)
                }
            }
        }
    }

    private var titleBar: some View {
        HStack(spacing: 7) {
            VStack(alignment: .leading, spacing: 1) {
                Text(displayNames.joined(separator: " | "))
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
                let count = document.changes.count
                Text(count == 0 ? "No Differences" : "\(count) Change\(count == 1 ? "" : "s")")
                    .font(.system(size: 11))
                    .foregroundColor(palette.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if reloading {
                ProgressView()
                Text("Updating Comparison…").font(.system(size: 11)).foregroundColor(palette.muted)
            }
            ControlPill(palette: palette) {
                ForEach(TextLayout.allCases, id: \.self) { mode in
                    ChromeButton(title: mode.rawValue, icon: mode.icon, palette: palette, active: mode == layout) {
                        layout = mode
                        scrollRevision += 1
                    }
                }
            }
            ChromeButton(title: "Change List", icon: .sidebar, palette: palette, active: showChanges) {
                showChanges.toggle()
            }
            ControlPill(palette: palette) {
                if !inline {
                    ChromeButton(title: "File Shelf", icon: .shelf, palette: palette, active: showShelf,
                             enabled: document.pair.sources != nil) {
                        showShelf.toggle()
                    }
                }
                ChromeButton(title: "Files Info", icon: .info, palette: palette, active: showInfo) { showInfo.toggle() }
            }
            if !inline {
                ControlPill(palette: palette) {
                    PathPickerButton(enabled: canChangeInputs && document.pair.sources != nil, title: "Replace File A", onPick: { replace(side: 0, path: $0) }) {
                        ChromeIcon.open.outline(palette.muted).frame(width: 24, height: 24)
                    }
                    PathPickerButton(enabled: canChangeInputs && document.pair.sources != nil, title: "Replace File B", onPick: { replace(side: 1, path: $0) }) {
                        ChromeIcon.file.outline(palette.muted).frame(width: 24, height: 24)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.leading, 12)
        .frame(height: 52)
    }

    private func sources(width: Double) -> some View {
        let boundary = layout == .unified ? nil : paneGeometry?.splits(for: width, count: 2)?[1]
        let sourceWidth = boundary.map { max(0, $0 - centerWidth) } ?? ((width - centerWidth) / 2).rounded(.down)
        return HStack(spacing: 0) {
            source(side: 0, width: sourceWidth)
            ChromeButton(title: "Swap Sides", icon: .swap, palette: palette, enabled: !inline && canChangeInputs && document.pair.reversed != nil) {
                if let pair = document.pair.reversed { load(pair) }
            }
            source(side: 1, width: width - sourceWidth - centerWidth)
        }
        .frame(height: 26)
    }

    private func source(side: Int, width: Double) -> some View {
        let path = editorPath(side: side)
        let labelWidth = max(0, width - (path == nil ? 0 : 28))
        return HStack(spacing: 4) {
            PathPickerButton(enabled: !inline && canChangeInputs && document.pair.sources != nil, title: "Choose File \(side == 0 ? "A" : "B")", onPick: { replace(side: side, path: $0) }) {
                HStack(spacing: 6) {
                    SideBadge(side: side, palette: palette)
                    ChromeIcon.file.outline(palette.muted)
                    Text(displayNames[side])
                        .font(.system(size: 13))
                        .foregroundColor(palette.text)
                        .lineLimit(1)
                }
                .padding(.leading, side == 0 ? 7 : 0)
                .frame(width: labelWidth, height: 26, alignment: .leading)
            }
            .onFileDrop { paths in
                guard !inline, canChangeInputs, document.pair.sources != nil, paths.count == 1, let path = paths.first else { return false }
                replace(side: side, path: path)
                return true
            }
            if let path {
                ChromeButton(title: "Edit \(side == 0 ? "A" : "B")", icon: .edit, palette: palette) {
                    openEditor(path, side: side)
                }.contextActions(DesktopFiles.TextEditor.allCases.filter(\.available).map { editor in
                    .init(title: editor.rawValue) {
                        externalEditor = editor
                        openEditor(path, side: side, with: editor)
                    }
                })
            }
        }.frame(width: width, height: 26)
    }

    private func comparison(_ presentation: DiffPresentation) -> some View {
        VStack(spacing: 0) {
            if document.rows.isEmpty {
                Text("Both files are empty.")
                    .foregroundColor(palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let content = surfaceContent(presentation)
                ContinuousText(content: content, activate: { row, alternate in
                    let rows = visibleRows
                    guard rows.indices.contains(row) else { return false }
                    if let hunk = rows[row].change {
                        if selectedChange != hunk { selectedChange = hunk }
                        return false  // Let GTK run its text selection gesture.
                    }
                    guard collapse else { return false }
                    let folds = displayRows(rows).filter(\.omitted)
                    guard let fold = folds.first(where: { $0.range.lowerBound == row }) else { return false }
                    if alternate { expandedFolds.formUnion(folds.map { $0.range.lowerBound - 3 }) }
                    else { expandedFolds.insert(fold.range.lowerBound - 3) }
                    return true
                }, edit: sourceEditor, contextActions: { _, row, _ in
                    let folds = displayRows(visibleRows).filter(\.omitted)
                    guard let fold = folds.first(where: { $0.range.lowerBound == row }) else { return [] }
                    return [
                        .init(title: "Expand Unchanged Lines") { expandedFolds.insert(fold.range.lowerBound - 3) },
                        .init(title: "Expand All Unchanged Lines") { expandedFolds.formUnion(folds.map { $0.range.lowerBound - 3 }) }
                    ]
                }, layoutChanged: { if paneGeometry != $0 { paneGeometry = $0 } })
            }
        }
        .frame(width: presentation.canvasWidth)
        .background {
            if layout == .unified {
                palette.codeCanvas
            } else {
                HStack(spacing: 0) {
                    palette.codeCanvas.frame(width: presentation.leftWidth)
                    verticalRule
                    palette.center.frame(width: centerWidth - 2)
                    verticalRule
                    palette.codeCanvas.frame(width: presentation.rightWidth)
                }
            }
        }
    }

    private func surfaceContent(_ presentation: DiffPresentation) -> ContinuousTextContent {
        let inputs = LaneInputs(revision: document.revision, edits: edits.choices, layout: layout, collapsed: collapse,
                                expanded: expandedFolds, palette: presentation.palette, change: presentation.change,
                                query: presentation.query, scope: presentation.searchScope,
                                syntax: presentation.coloring == nil ? nil : syntaxResponse?.job,
                                whitespace: presentation.whitespace)
        if laneCache.inputs != inputs {
            laneCache.lanes = continuousLanes(presentation)
            laneCache.inputs = inputs
        }
        var content = ContinuousTextContent(lanes: laneCache.lanes, appearance: appearance, wrap: wrap,
                                            numbers: presentation.lineNumbers, palette: palette, jump: scrollRevision,
                                            anchor: firstRow, alignedBlocks: layout == .blocks)
        content.labels = layout == .unified ? ["Unified comparison"] : displayNames.enumerated().map { "\($0.offset == 0 ? "A" : "B"): \($0.element)" }
        content.ribbons = layout != .unified && !document.changes.isEmpty
        return content
    }

    private var findBar: some View {
        let result = currentFind
        let hits = result?.matches ?? []
        return HStack(spacing: 7) {
            ChromeIcon.find.outline(palette.muted)
            TextField("Find in both files", text: $query)
                .inspect(.afterUpdate) { entry in findFocus.apply(findFocusRequest, to: entry) }
                .onChange(of: query) { selectedMatch = nil }
                .frame(maxWidth: 360)
            ForEach(SearchScope.allCases, id: \.self) { scope in
                Button {
                    searchScope = scope
                    selectedMatch = nil
                } label: {
                    Text(scope.rawValue).untruncatedLabel().font(.system(size: 11))
                        .frame(width: 35, height: 23)
                        .background(searchScope == scope ? palette.selectedList : palette.canvas)
                }
                .buttonStyle(.plain)
            }
            Text(!query.isEmpty && result == nil ? "Searching…" : "\(hits.count) matching line\(hits.count == 1 ? "" : "s")")
                .font(.system(size: 11))
                .foregroundColor(palette.muted)
            ChromeButton(title: "Previous Match", icon: .up, palette: palette, enabled: !hits.isEmpty) {
                find(by: -1, in: hits)
            }
            ChromeButton(title: "Next Match", icon: .down, palette: palette, enabled: !hits.isEmpty) {
                find(by: 1, in: hits)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .frame(height: 33)
    }

    private var footer: some View {
        HStack(spacing: 5) {
            ChromeButton(title: "Line Numbers", icon: .numbers, palette: palette, active: lineNumbers) { lineNumbers.toggle() }
            ChromeButton(title: "Collapse Unchanged Lines", icon: .collapse, palette: palette, active: collapse) {
                collapse.toggle()
            }
            ChromeButton(title: "Find", icon: .find, palette: palette, active: showFind) { showFind.toggle() }
            ChromeButton(title: "Text Processing", icon: .processing, palette: palette,
                         active: showProcessing || processing.isActive, enabled: canChangeInputs) {
                showSyntax = false
                showProcessing.toggle()
            }
            ChromeButton(title: "Reader View", icon: .file, palette: palette, active: readerMode) { readerMode.toggle() }
            ChromeButton(title: "Text Options and Export", icon: .export, palette: palette, active: showExport) { showExport.toggle() }
            ChromeButton(title: "Syntax Coloring", icon: .syntax, palette: palette, active: showSyntax || syntaxJob != nil) {
                showProcessing = false
                showSyntax.toggle()
            }
            if (writableSides.contains(true) && change != nil) || !edits.choices.isEmpty || document.pair.sources != nil {
                Button("Copy A to B") { stage(.a) }.disabled(!canStage(.a))
                    .altClick { if canStage(.aThenB) { stage(.aThenB) }; return true }
                Button("Copy B to A") { stage(.b) }.disabled(!canStage(.b))
                    .altClick { if canStage(.bThenA) { stage(.bThenA) }; return true }
                Button("Text Edit Options") { showEditOptions.toggle() }
            }
            Spacer(minLength: 6)
            if !edits.choices.isEmpty {
                Button(savingEdits ? "Saving…" : "Save Changes") { saveEdits() }.disabled(savingEdits)
            }
            Text(change.map { "Change \($0 + 1) of \(document.changes.count)" } ?? "No Differences")
                .font(.system(size: 11))
                .foregroundColor(palette.muted)
            ChromeButton(title: "Previous Change", icon: .up, palette: palette, enabled: (change ?? 0) > 0) {
                selectChange((change ?? 0) - 1)
            }
            ChromeButton(title: "Next Change", icon: .down, palette: palette,
                         enabled: change.map { $0 + 1 < document.changes.count } ?? false) {
                selectChange((change ?? 0) + 1)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 31)
    }

    private var horizontalRule: some View { palette.rule.frame(height: 1) }
    private var verticalRule: some View { palette.rule.frame(width: 1) }

    private var editOptions: some View {
        HStack(spacing: 7) {
            Button("Keep Both (A then B)") { stage(.aThenB) }.disabled(!canStage(.aThenB))
            Button("Keep Both (B then A)") { stage(.bThenA) }.disabled(!canStage(.bThenA))
            Button("Reset Choice") { stage(nil) }
                .disabled(change.flatMap { edits.choices[$0] } == nil || savingEdits)
            Button("Reset All Choices") { updateEdits([:]) }.disabled(edits.choices.isEmpty || savingEdits)
            Button("Undo") { undoEdits(redo: false) }.disabled(edits.undoHistory.isEmpty || savingEdits)
            Button("Redo") { undoEdits(redo: true) }.disabled(edits.redoHistory.isEmpty || savingEdits)
            if let pair = document.pair.sources {
                Button("New Merge from Comparison") { openMerge(MergeSources(a: pair[0], base: nil, b: pair[1], output: nil)) }
                    .disabled(savingEdits)
            }
            Spacer(minLength: 0)
            if !edits.choices.isEmpty { Text("\(edits.choices.count) staged").foregroundColor(palette.muted) }
        }
        .padding(6)
    }

    private func canStage(_ choice: MergeDocument.Choice) -> Bool {
        guard !savingEdits, !reloading, let change, document.changes.indices.contains(change) else { return false }
        let sides = writableSides
        switch choice {
        case .a: return sides[1]
        case .b: return sides[0]
        case .aThenB, .bThenA: return sides[0] && sides[1]
        case .base, .neither: return false
        }
    }

    private func stage(_ choice: MergeDocument.Choice?) {
        guard !savingEdits, !reloading, let change, choice.map(canStage) ?? true else { return }
        var next = edits.choices
        next[change] = next[change] == choice ? nil : choice
        updateEdits(next)
    }

    private func updateEdits(_ next: [Int: MergeDocument.Choice]) {
        edits.apply(next, selection: change)
        refreshStagedPreview()
    }

    private func undoEdits(redo: Bool) {
        guard !savingEdits, !reloading, let snapshot = edits.step(redo: redo, selection: change) else { return }
        refreshStagedPreview()
        if let selection = snapshot.selection { selectChange(selection) }
    }

    private func refreshStagedPreview() {
        stagedPreview = edits.choices.isEmpty ? nil : edits.preview(document.rows)
        expandedFolds = []
        selectedMatch = nil
        notice = nil
        if edits.choices.isEmpty, pendingRefresh { Task { await refreshFiles() } }
    }

    private func saveEdits() {
        guard !edits.choices.isEmpty, !savingEdits else { return }
        let source = document
        let choices = edits.choices
        savingEdits = true
        saving(true)
        notice = nil
        Task { @MainActor in
            defer { savingEdits = false; saving(false) }
            do {
                let count = try await Task.detached(priority: .userInitiated) {
                    try TextEdits.save(source, choices: choices)
                }.value
                edits = TextEdits()
                stagedPreview = nil
                pendingRefresh = false
                if inline { checkpoint(source.pair, options) }
                if didSave(source.pair) { return }
                do {
                    let next = try await Task.detached(priority: .userInitiated) {
                        try DiffDocument.compare(source.pair)
                    }.value
                    document = next
                    selectedChange = next.changes.isEmpty ? nil : min(selectedChange ?? 0, next.changes.count - 1)
                    selectedMatch = nil
                    if let change { selectChange(change) }
                    notice = count == 1 ? "Saved changes to one file." : "Saved changes to \(count) files."
                } catch {
                    notice = "Saved the changes, but couldn't refresh the comparison. \(error.localizedDescription)"
                }
            } catch { notice = error.localizedDescription }
        }
    }

    private func handle(_ action: WorkspaceShortcut.Action) {
        switch action {
        case .save: saveEdits()
        case .printComparison: printComparison()
        case .copyPatch: exportPatch(copy: true)
        case .savePatch: exportPatch(copy: false)
        case let .exportReport(html): exportReport(html: html)
        case let .mergeChoice(choice): if choice != .base && choice != .neither { stage(choice) }
        case .undo: undoEdits(redo: false)
        case .redo: undoEdits(redo: true)
        case .find: showFind = true; findFocusRequest += 1
        case let .findStep(direction): find(by: direction, in: currentFind?.matches ?? [])
        case let .change(direction): selectChange((change ?? 0) + direction)
        case let .layout(index):
            if TextLayout.allCases.indices.contains(index) { layout = TextLayout.allCases[index]; scrollRevision += 1 }
        case .dismiss:
            if showFind { showFind = false }
        case .showShelf:
            readerMode = false
            showShelf = true
        case .imageSide, .saveCopy, .pixelLock, .copyOutput, .folderMove, .folderSide, .folderOpen, .folderPreview, .folderProperties: break
        }
    }

    private var report: TextReport {
        TextReport(names: displayNames, rows: visibleRows, numbers: lineNumbers, wrap: wrap,
                   paper: reportPaper ?? .letter, landscape: reportLandscape, fontSize: reportFont ?? .nine)
    }

    private func editorPath(side: Int) -> String? {
        if document.textPaths.indices.contains(side), let path = document.textPaths[side] { return path }
        return document.pair.localPaths[side]
    }

    private var sourceEditor: (@MainActor @Sendable (Int, EditorLocation) -> Void)? {
        guard editorPath(side: 0) != nil || editorPath(side: 1) != nil else { return nil }
        return { side, location in
            if let path = editorPath(side: side) { openEditor(path, side: side, at: location) }
        }
    }

    private func openEditor(_ path: String, side: Int, at requested: EditorLocation? = nil, with choice: DesktopFiles.TextEditor? = nil) {
        let editor = choice ?? externalEditor
        let location: EditorLocation?
        if processing.isActive {
            location = nil
        } else if let requested {
            location = requested
        } else if let change, document.changes.indices.contains(change) {
            let hunk = document.changes[change]
            location = .init(line: (side == 0 ? hunk.left.start : hunk.right.start) + 1)
        } else { location = nil }
        Task { @MainActor in
            do { try await Task.detached(priority: .userInitiated) { try editor.open(path, location: location) }.value }
            catch { notice = error.localizedDescription }
        }
    }

    private func printComparison() {
        guard !exporting else { return }
        exporting = true
        defer { exporting = false }
        do { try report.printOrExport(nil, parent: reportWindow.pointer) }
        catch { notice = error.localizedDescription }
    }

    private func exportReport(html: Bool, email: Bool = false) {
        guard !exporting else { return }
        let report = report
        exporting = true
        Task { @MainActor in
            defer { exporting = false }
            let format = html ? "HTML" : "PDF"
            guard let url = await chooseFileSaveDestination(title: email ? "Save \(format) Attachment" : "Export \(format)",
                  defaultFileName: "Comparison.\(format.lowercased())") else { return }
            do {
                if html { try report.html().write(to: url, options: .atomic) }
                else { try report.printOrExport(url, parent: reportWindow.pointer) }
                notice = "Saved \(url.path)"
                if email {
                    try await Task.detached { try DesktopFiles.composeEmail(attaching: url) }.value
                }
            } catch { notice = error.localizedDescription }
        }
    }

    private func search(_ request: FindRequest?) async {
        guard let request else { findResult = nil; return }
        do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
        let rows = visibleRows
        let job = Task.detached(priority: .userInitiated) { FindResult(request: request, rows: rows) }
        let result = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        if !Task.isCancelled { findResult = result }
    }

    private func find(by direction: Int, in hits: [Int]) {
        guard !hits.isEmpty else { return }
        let fallback = direction > 0 ? -1 : 0
        let match = ((selectedMatch ?? fallback) + direction + hits.count) % hits.count
        selectedMatch = match
        move(to: max(0, hits[match] - 2))
    }

    private func selectChange(_ index: Int) {
        guard document.changes.indices.contains(index) else { return }
        selectedChange = index
        let row = stagedPreview?.firstIndex { $0.change == index } ?? document.changes[index].row
        move(to: max(0, row - 3))
    }

    private func move(to row: Int) {
        firstRow = row
        scrollRevision += 1
    }

    private func replace(side: Int, path: String) {
        assign(.file(path), side: side)
    }

    private func assign(_ source: SourceInput, side: Int) {
        guard let inputs = document.pair.sources else { return }
        let pair = inputs.assigningComparisonSide(source, to: side)
        load(.inputs(pair[0], pair[1]))
    }

    private func load(_ pair: ComparisonPair, processing next: TextProcessing? = nil) {
        guard !reloading else { return }
        guard canChangeInputs else {
            notice = "Save or reset the staged changes before updating this comparison."
            return
        }
        let settings = next ?? processing
        reloading = true
        notice = nil
        Task { @MainActor in
            do {
                let refreshed = try await Task.detached(priority: .userInitiated) {
                    try DiffDocument.compare(pair, processing: settings)
                }.value
                if let previous = document.pair.sources, let inputs = refreshed.pair.sources, previous != inputs {
                    shelfItems = ShelfItem.including(previous + inputs, in: shelfItems)
                }
                document = refreshed
                expandedFolds = []
                processing = settings
                edits = TextEdits()
                selectedChange = nil
                selectedMatch = nil
                move(to: 0)
            } catch {
                notice = error.localizedDescription
            }
            reloading = false
            if pendingRefresh { await refreshFiles() }
        }
    }

    private func refreshFiles() async {
        guard canChangeInputs else { pendingRefresh = true; return }
        let original = document
        let settings = processing
        do {
            let refreshed = try await Task.detached(priority: .utility) {
                try DiffDocument.compare(original.pair, processing: settings)
            }.value
            guard !Task.isCancelled, original.revision == document.revision else { return }
            guard canChangeInputs else { pendingRefresh = true; return }
            document = refreshed
            expandedFolds = []
            if original.textStamps != refreshed.textStamps { edits = TextEdits() }
            pendingRefresh = false
            firstRow = min(firstRow, max(0, refreshed.rows.count - 1))
            selectedChange = selectedChange.flatMap { refreshed.changes.isEmpty ? nil : min($0, refreshed.changes.count - 1) }
            selectedMatch = nil
            notice = nil
        } catch {
            if !Task.isCancelled, original.revision == document.revision { notice = error.localizedDescription }
        }
    }

    @MainActor
    private func loadSyntax(_ job: TextSyntaxJob?) async {
        guard let job, syntaxResponse?.job != job else { return }
        let source = document
        do {
            let response = try await Task.detached(priority: .utility) {
                try TextSyntaxColoring.load(source, job: job)
            }.value
            if !Task.isCancelled, active, syntaxJob == job { syntaxResponse = (job, response) }
        } catch {
            if !Task.isCancelled, active, syntaxJob == job, syntaxChoice.language != nil {
                notice = error.localizedDescription
            }
        }
    }

    @MainActor
    private func loadSyntaxCatalog() async {
        guard syntaxLanguages.isEmpty else { return }
        do {
            let languages = try await Task.detached(priority: .utility) { try TextSyntaxColoring.Catalog.load() }.value
            if !Task.isCancelled { syntaxLanguages = languages }
        } catch {
            if !Task.isCancelled { notice = error.localizedDescription }
        }
    }

    private func refreshFilters(_ filters: [TextProcessing.Filter]) {
        let available = TextProcessing.Filter.builtIn + filters
        var next = processing
        next.filters = processing.filters.compactMap { selected in available.first { $0.id == selected.id } }
        if next.filters != processing.filters { load(document.pair, processing: next) }
    }

    private func exportPatch(copy: Bool) {
        struct Patch: Decodable, Sendable { let text: String }
        guard !exporting else { return }
        let pair = document.pair
        exporting = true
        Task { @MainActor in
            defer { exporting = false }
            do {
                let patch = try await Task.detached(priority: .userInitiated) { () throws -> Patch in
                    try Core.call("patch", ["pair": pair])
                }.value
                if copy {
                    copyText(patch.text)
                    notice = "Patch copied to clipboard"
                } else if let url = await chooseFileSaveDestination(title: "Save Patch File", defaultFileName: "comparison.patch") {
                    try await Task.detached(priority: .userInitiated) {
                        try Core.save(patch.text, to: url.path)
                    }.value
                    notice = "Saved \(url.path)"
                }
            } catch { notice = error.localizedDescription }
        }
    }

    private func displayRows(_ rows: [DiffDocument.Row]) -> [DisplayRow] {
        var result: [DisplayRow] = []
        var index = 0
        let lastRow = rows.count
        while index < lastRow {
            let item = rows[index]
            if collapse, item.kind == .same {
                var end = index + 1
                while end < lastRow, rows[end].kind == .same { end += 1 }
                if expandedFolds.contains(index) {
                    for position in index..<end { result.append(DisplayRow(range: position..<(position + 1))) }
                    index = end
                    continue
                }
                if end - index > 8 {
                    for leading in index..<(index + 3) { result.append(DisplayRow(range: leading..<(leading + 1))) }
                    result.append(DisplayRow(range: (index + 3)..<(end - 3), omitted: true))
                    for trailing in (end - 3)..<end { result.append(DisplayRow(range: trailing..<(trailing + 1))) }
                    index = end
                    continue
                }
            }
            var end = index + 1
            if layout != .blocks, let hunk = item.change {
                while end < lastRow, rows[end].change == hunk { end += 1 }
            }
            result.append(DisplayRow(range: index..<end))
            index = end
        }
        return result
    }

    private func continuousLanes(_ presentation: DiffPresentation) -> [[ContinuousLine]] {
        let rows = visibleRows
        let highlights = presentation.query.isEmpty ? nil : currentFind?.highlights
        let palette = presentation.palette
        let unified = layout == .unified
        var lanes: [[ContinuousLine]] = unified ? [[]] : [[], []]
        for item in displayRows(rows) {
            let anchor = item.range.lowerBound
            let first = rows[anchor]
            let selected = first.change != nil && first.change == presentation.change
            if item.omitted {
                let fill: UInt32 = palette.dark ? 0x393939 : 0xf0f0f0
                let placeholder = ContinuousLine(text: "…   \(item.range.count) unchanged lines", anchor: anchor,
                                                 number: 0, background: fill, gutter: fill, synthetic: true)
                for index in lanes.indices { lanes[index].append(placeholder) }
            } else if unified, first.kind == .same {
                let side = presentation.searchScope == .b && !presentation.query.isEmpty ? 1 : 0
                let line = side == 0 ? first.left : first.right
                lanes[0].append(continuousLine(line, side: side, kind: .same, anchor: anchor, selected: false,
                                              highlights: line.flatMap { highlights?[side][$0.index] } ?? [],
                                              presentation: presentation))
            } else {
                for side in 0...1 {
                    let lines = rows[item.range].compactMap { side == 0 ? $0.left : $0.right }
                    let kind = unified ? (side == 0 ? DiffDocument.Row.Kind.removed : .added) : first.kind
                    let lane = unified ? 0 : side
                    if lines.isEmpty, !unified {
                        lanes[lane].append(continuousLine(nil, side: side, kind: kind, anchor: anchor,
                                                         selected: selected, change: first.change, presentation: presentation))
                    }
                    for (index, line) in lines.enumerated() {
                        lanes[lane].append(continuousLine(line, side: side, kind: kind, anchor: unified ? anchor : anchor + index,
                                                         selected: selected, change: first.change,
                                                         highlights: highlights?[side][line.index] ?? [], presentation: presentation))
                    }
                }
            }
        }
        return lanes
    }

    private func continuousLine(_ line: DiffDocument.Row.Line?, side: Int, kind: DiffDocument.Row.Kind,
                                anchor: Int, selected: Bool, change: Int? = nil, highlights: [DiffDocument.ByteRange] = [],
                                presentation: DiffPresentation) -> ContinuousLine {
        let text = line?.displayText ?? ""
        let palette = presentation.palette
        var spans = line?.emphasis.map { ContinuousLine.Span(range: $0, color: palette.emphasis(kind)) } ?? []
        if let line, let coloring = presentation.coloring {
            spans += coloring.foregrounds(side: side, line: line, text: text).map {
                ContinuousLine.Span(range: $0.range, color: $0.rgb, foreground: true)
            }
        }
        spans += highlights.map { .init(range: $0, color: palette.dark ? 0x77602d : 0xffe28a) }
        let markers = presentation.whitespace == .all || (presentation.whitespace == .changes && kind != .same)
        return ContinuousLine(text: text, anchor: anchor, number: line.map { $0.index + 1 } ?? 0,
                              background: palette.fillRGB(kind, selected: selected), gutter: palette.gutterRGB(kind),
                              spans: spans, markers: markers, endsLine: line?.hasLineEnding == true, synthetic: line == nil,
                              originalEnding: line?.text.last, source: side, change: change ?? -1,
                              ribbon: palette.gutterRGB(kind), selected: selected)
    }
}

@MainActor
private final class FindFocus: ObservableObject {
    private var applied = 0

    func apply(_ request: Int, to entry: Gtk.Entry) {
        guard applied != request else { return }
        applied = request
        Task { @MainActor in
            if gtk_widget_get_mapped(entry.widgetPointer) != 0 { gtk_widget_grab_focus(entry.widgetPointer) }
        }
    }
}

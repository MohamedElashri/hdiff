import AppKit
import CoreText
import SwiftUI
import UniformTypeIdentifiers

struct EditorPoint: Equatable {
    let line: Int
    var column: Int? = nil

    var address: String {
        column.map { "\(line):\($0)" } ?? String(line)
    }
}

struct EditorLocation: Equatable {
    let start: EditorPoint
    var end: EditorPoint? = nil

    var selection: String {
        end.map { start.address + "-" + $0.address } ?? start.address
    }
}

@MainActor
extension Workspace {
    func findText(in item: WorkspaceTab? = nil, backward: Bool) {
        let item = item ?? tab
        item.showSearch = true
        guard !item.search.isEmpty else { return }
        item.findBackward = backward
        item.find += 1
    }

    func printTextComparison(in item: WorkspaceTab? = nil) {
        let item = item ?? tab
        guard let output = TextPrintView(tab: item) else { return }
        let operation = NSPrintOperation(view: output, printInfo: TextPrintView.printInfo())
        operation.jobTitle = output.title
        operation.printPanel.options.formUnion([.showsPreview, .showsPageSetupAccessory])
        operation.printPanel.addAccessoryController(TextPrintOptions(output: output))
        if let window = NSApp.keyWindow {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }

    func exportTextPDF(in item: WorkspaceTab? = nil) {
        let item = item ?? tab
        guard let output = TextPrintView(tab: item) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = output.fileName
        let options = PDFOptions()
        panel.accessoryView = NSHostingView(rootView: PDFExportOptions(options: options))
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let info = TextPrintView.printInfo()
            info.paperSize = options.paper.size
            info.orientation = options.landscape ? .landscape : .portrait
            output.fontSize = CGFloat(options.fontSize)
            try output.writePDF(to: url, info: info)
            item.notice = "Saved \(url.lastPathComponent)."
        } catch { item.error = error.localizedDescription }
    }

    func copyTextPatch(in item: WorkspaceTab? = nil) {
        let item = item ?? tab
        guard !item.textProcessing.isActive, let pair = item.pair else { return }
        Task {
            do {
                let patch: TextResponse = try await Core.request("patch", ["pair": try Core.encoded(pair)])
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(patch.text, forType: .string)
                item.notice = "Copied patch to the clipboard."
            } catch { item.error = error.localizedDescription }
        }
    }

    func exportTextHTML(in item: WorkspaceTab? = nil) {
        let item = item ?? tab
        guard let export = TextHTMLExport(tab: item) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = "Comparison.html"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try export.document().write(to: url, options: .atomic)
                }.value
                item.notice = "Saved \(url.lastPathComponent)."
            } catch {
                item.error = error.localizedDescription
            }
        }
    }

    func openTextEditor(in item: WorkspaceTab, side: Int, line: Int? = nil, editor: TextEditorApp? = nil) {
        let location = line.map { EditorLocation(start: EditorPoint(line: $0)) }
        openTextEditor(in: item, side: side, location: location, editor: editor)
    }

    func openTextEditor(in item: WorkspaceTab, side: Int, location: EditorLocation?, editor: TextEditorApp? = nil) {
        guard let url = item.pair?.workingFile(side: side) else { return }
        let target = editor ?? TextEditorApp.preferred
        let location = item.textProcessing.isActive ? nil : location
        Task {
            do { try await target.open(url, location: location) }
            catch { item.error = error.localizedDescription }
        }
    }
}

extension Pair {
    func workingFile(side: Int) -> URL? {
        switch self {
        case let .inputs(a, b):
            return (side == 0 ? a : b).url
        case let .folder(roots, row):
            guard roots.indices.contains(side), (side == 0 ? row.left : row.right) == .file else { return nil }
            return URL(fileURLWithPath: roots[side]).appending(path: row.path)
        case let .git(repo, row):
            guard row.submodule == nil, let root = repo.workingCopyRoot(side: side),
                  let path = (side == 0 ? row.a : row.b) else { return nil }
            return URL(fileURLWithPath: root, isDirectory: true).appending(path: path)
        case .history:
            return nil
        }
    }
}

enum TextEditorApp: String, CaseIterable {
    case system, xcode, visualStudioCode, cursor, sublime, cotEditor, textMate

    var title: String {
        switch self {
        case .system: "TextEdit"
        case .xcode: "Xcode"
        case .visualStudioCode: "Visual Studio Code"
        case .cursor: "Cursor"
        case .sublime: "Sublime Text"
        case .cotEditor: "CotEditor"
        case .textMate: "TextMate"
        }
    }

    private var bundleID: String {
        switch self {
        case .system: "com.apple.TextEdit"
        case .xcode: "com.apple.dt.Xcode"
        case .visualStudioCode: "com.microsoft.VSCode"
        case .cursor: "com.todesktop.230313mzl4w4u92"
        case .sublime: "com.sublimetext.4"
        case .cotEditor: "com.coteditor.CotEditor"
        case .textMate: "com.macromates.TextMate"
        }
    }

    @MainActor private var application: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    @MainActor var available: Bool { application != nil }

    static var preferred: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: "preferredTextEditor") ?? "") ?? .system
    }

    func savePreference() {
        UserDefaults.standard.set(rawValue, forKey: "preferredTextEditor")
    }

    @MainActor func open(_ file: URL, line: Int?) async throws {
        try await open(file, location: line.map { EditorLocation(start: EditorPoint(line: $0)) })
    }

    @MainActor func open(_ file: URL, location: EditorLocation?) async throws {
        let target = available ? self : .system
        guard let app = target.application else {
            throw Core.Failure(message: "Could not find an editor for \(file.lastPathComponent).")
        }
        if let location, let command = target.command(app, file: file, location: location),
           let executable = command.executables.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            let process = Process()
            process.executableURL = executable
            process.arguments = command.arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        } else {
            _ = try await NSWorkspace.shared.open([file], withApplicationAt: app,
                                                  configuration: NSWorkspace.OpenConfiguration())
        }
    }

    func command(_ app: URL, file: URL, location: EditorLocation) -> (executables: [URL], arguments: [String])? {
        let point = location.start
        let address = file.path + ":" + point.address
        let cli = { (path: String) in URL(fileURLWithPath: path) }
        switch self {
        case .system: return nil
        case .xcode: return ([cli("/usr/bin/xed")], ["--line", String(point.line), file.path])
        case .visualStudioCode: return ([app.appending(path: "Contents/Resources/app/bin/code")], ["--goto", address])
        case .cursor: return ([app.appending(path: "Contents/Resources/app/bin/cursor")], ["--goto", address])
        case .sublime: return ([app.appending(path: "Contents/SharedSupport/bin/subl")], [address])
        case .cotEditor:
            var arguments = ["--line", String(point.line)]
            if let column = point.column { arguments += ["--column", String(column)] }
            return ([cli("/usr/local/bin/cot"), cli("/opt/homebrew/bin/cot")], arguments + [file.path])
        case .textMate:
            return ([app.appending(path: "Contents/Resources/mate"), cli("/usr/local/bin/mate")],
                    ["-l", location.selection, file.path])
        }
    }
}

struct TextShareButton: NSViewRepresentable {
    let workspace: Workspace
    let tab: WorkspaceTab

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "Share", target: context.coordinator, action: #selector(Coordinator.showMenu(_:)))
        if let image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil) {
            button.image = image
            button.imagePosition = .imageOnly
        }
        button.isBordered = false
        button.bezelStyle = .inline
        button.toolTip = "Share Comparison"
        button.setAccessibilityLabel("Share")
        return button
    }

    func updateNSView(_ view: NSButton, context: Context) {
        context.coordinator.workspace = workspace
        context.coordinator.tab = tab
    }
    func makeCoordinator() -> Coordinator { Coordinator(workspace: workspace, tab: tab) }

    @MainActor final class Coordinator: NSObject, @preconcurrency NSSharingServicePickerDelegate, NSSharingServiceDelegate {
        var tab: WorkspaceTab
        var workspace: Workspace
        private var picker: NSSharingServicePicker?
        private var document: URL?
        private weak var anchor: NSButton?

        init(workspace: Workspace, tab: WorkspaceTab) {
            self.workspace = workspace
            self.tab = tab
        }

        @objc func showMenu(_ sender: NSButton) {
            anchor = sender
            let menu = NSMenu()
            menu.autoenablesItems = false
            func add(_ title: String, action: Selector, enabled: Bool = true) {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                item.isEnabled = enabled
                menu.addItem(item)
            }
            let canPatch = tab.pair != nil && !tab.textProcessing.isActive
            add("Save Patch File…", action: #selector(exportPatch), enabled: canPatch)
            add("Copy Patch to Clipboard", action: #selector(copyPatch), enabled: canPatch)
            add("Export as PDF…", action: #selector(exportPDF))
            add("Export as HTML…", action: #selector(exportHTML))
            menu.addItem(.separator())
            add("Share HTML…", action: #selector(shareHTML))
            add("Share PDF…", action: #selector(sharePDF))
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY - 3), in: sender)
        }

        @objc private func exportPatch() { workspace.exportPatch(in: tab) }
        @objc private func copyPatch() { workspace.copyTextPatch(in: tab) }
        @objc private func exportPDF() { workspace.exportTextPDF(in: tab) }
        @objc private func exportHTML() { workspace.exportTextHTML(in: tab) }
        @objc private func shareHTML() {
            guard let export = TextHTMLExport(tab: tab) else { return }
            share(name: "Comparison.html") { url in try export.document().write(to: url, options: .atomic) }
        }
        @objc private func sharePDF() {
            guard let printout = TextPrintView(tab: tab) else { return }
            share(name: printout.fileName) { url in try printout.writePDF(to: url, info: TextPrintView.printInfo()) }
        }

        private func share(name: String, write: (URL) throws -> Void) {
            guard let anchor else { return }
            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                let url = directory.appending(path: name)
                try write(url)
                document = url
                let picker = NSSharingServicePicker(items: [url])
                picker.delegate = self
                self.picker = picker
                picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                tab.error = error.localizedDescription
            }
        }

        func sharingServicePicker(
            _ sharingServicePicker: NSSharingServicePicker, delegateFor sharingService: NSSharingService
        ) -> (any NSSharingServiceDelegate)? { self }

        func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
            if service == nil, let document { removeTemporaryDocument(document) }
            self.picker = nil
        }

        func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
            for case let document as URL in items { removeTemporaryDocument(document) }
        }

        func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
            for case let document as URL in items { removeTemporaryDocument(document) }
            tab.error = error.localizedDescription
        }

        private func removeTemporaryDocument(_ url: URL) {
            if document == url { document = nil }
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }
}

private enum PDFPaper: String, CaseIterable, Identifiable {
    case letter = "US Letter", a4 = "A4", legal = "US Legal"

    var id: Self { self }
    var size: NSSize {
        switch self {
        case .letter: NSSize(width: 612, height: 792)
        case .a4: NSSize(width: 595, height: 842)
        case .legal: NSSize(width: 612, height: 1008)
        }
    }
}

@MainActor @Observable
private final class PDFOptions {
    var paper = PDFPaper.letter
    var landscape = false
    var fontSize = 9
}

private struct PDFExportOptions: View {
    @Bindable var options: PDFOptions

    var body: some View {
        HStack(spacing: 16) {
            Picker("Paper", selection: $options.paper) {
                ForEach(PDFPaper.allCases) { Text($0.rawValue).tag($0) }
            }.fixedSize()
            Toggle("Landscape", isOn: $options.landscape)
            Picker("Text Size", selection: $options.fontSize) {
                ForEach(7...14, id: \.self) { Text("\($0) pt").tag($0) }
            }.fixedSize()
        }.padding(.vertical, 10).padding(.horizontal, 16)
    }
}

@MainActor
private final class TextPrintOptions: NSViewController, NSPrintPanelAccessorizing {
    private let output: TextPrintView
    @objc dynamic var fontSize = 9 {
        didSet { output.fontSize = CGFloat(fontSize) }
    }

    init(output: TextPrintView) {
        self.output = output
        super.init(nibName: nil, bundle: nil)
        title = "Text Comparison"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let picker = NSPopUpButton()
        for size in 7...14 {
            picker.addItem(withTitle: "\(size) pt")
            picker.lastItem?.tag = size
        }
        picker.selectItem(withTag: fontSize)
        picker.target = self
        picker.action = #selector(changeFontSize(_:))
        view = NSStackView(views: [NSTextField(labelWithString: "Text Size"), picker])
    }

    @objc private func changeFontSize(_ sender: NSPopUpButton) { fontSize = sender.selectedTag() }

    @objc dynamic func localizedSummaryItems() -> [[NSPrintPanel.AccessorySummaryKey: String]] {
        [[.itemName: "Text Size", .itemDescription: "\(fontSize) pt"]]
    }

    @objc class func keyPathsForValuesAffectingLocalizedSummaryItems() -> Set<String> { ["fontSize"] }
    func keyPathsForValuesAffectingPreview() -> Set<String> { ["fontSize"] }
}

@MainActor
final class TextPrintView: NSView {
    let title: String
    let fileName: String
    var fontSize: CGFloat = 9 {
        didSet { if fontSize != oldValue { pages.removeAll() } }
    }
    private let names: [String]
    private let lines: [[DisplayLine]]
    private let numbers: Bool
    private var paper = NSSize.zero
    private var pages: [[PrintRow]] = []

    private struct PrintCell {
        let text: NSAttributedString?
        let number: Int?
        let tone: NSColor?
    }

    private struct PrintRow {
        let left: PrintCell
        let right: PrintCell
    }

    init?(tab: WorkspaceTab) {
        guard let comparison = tab.comparison, comparison.kind == .text, let rows = comparison.rows else { return nil }
        names = comparison.names
        title = names.joined(separator: " ↔ ")
        let base = names.first ?? "Text Comparison"
        fileName = String(base.replacingOccurrences(of: "/", with: "-").prefix(90)) + " Comparison.pdf"
        numbers = tab.numbers
        lines = NativeDiffView.makeLines(rows, mode: .blocks, collapse: tab.collapse && !tab.viewport.expandedAllFolds,
                                         expandedFolds: tab.viewport.expandedFolds)
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    static func printInfo() -> NSPrintInfo {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.leftMargin = 36
        info.rightMargin = 36
        info.topMargin = 36
        info.bottomMargin = 36
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        return info
    }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        let info = NSPrintOperation.current?.printInfo ?? Self.printInfo()
        prepare(info: info)
        setFrameSize(NSSize(width: paper.width, height: paper.height * CGFloat(pages.count)))
        range.pointee = NSRange(location: 1, length: pages.count)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(page - 1) * paper.height, width: paper.width, height: paper.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard paper.height > 0 else { return }
        let start = max(0, Int(dirtyRect.minY / paper.height))
        let end = min(pages.count, Int(ceil(dirtyRect.maxY / paper.height)))
        guard start < end else { return }
        for index in start..<end {
            let rect = rectForPage(index + 1)
            drawPage(index, in: rect)
        }
    }

    func writePDF(to url: URL, info: NSPrintInfo) throws {
        prepare(info: info)
        var media = CGRect(origin: .zero, size: info.paperSize)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &media,
                                      [kCGPDFContextTitle as String: title] as CFDictionary) else {
            throw Core.Failure(message: "Could not create a PDF for this comparison.")
        }
        for index in pages.indices {
            context.beginPDFPage(nil)
            context.translateBy(x: info.leftMargin, y: info.paperSize.height - info.topMargin)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            drawPage(index, in: NSRect(origin: .zero, size: paper))
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        try (data as Data).write(to: url, options: .atomic)
    }

    private var numberWidth: CGFloat { numbers ? max(33, fontSize * 4) : 0 }
    private var rowHeight: CGFloat { ceil(fontSize * 1.48) }

    private func prepare(info: NSPrintInfo) {
        let size = NSSize(width: max(120, info.paperSize.width - info.leftMargin - info.rightMargin),
                          height: max(100, info.paperSize.height - info.topMargin - info.bottomMargin))
        guard paper != size || pages.isEmpty else { return }
        paper = size
        let width = paper.width / 2 - numberWidth - 15
        let pageSize = max(1, Int((paper.height - 47) / rowHeight))
        pages = [[]]
        for (left, right) in zip(lines[0], lines[1]) {
            let first = cells(left, width: width)
            let second = cells(right, width: width)
            for index in 0..<max(first.count, second.count) {
                let blank = PrintCell(text: nil, number: nil, tone: nil)
                let row = PrintRow(left: first.indices.contains(index) ? first[index] : blank,
                                   right: second.indices.contains(index) ? second[index] : blank)
                if pages[pages.count - 1].count == pageSize { pages.append([]) }
                pages[pages.count - 1].append(row)
            }
        }
    }

    private func cells(_ line: DisplayLine, width: CGFloat) -> [PrintCell] {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1),
        ]
        let hue = line.side == 0 ? NSColor(calibratedRed: 0.87, green: 0.32, blue: 0.30, alpha: 1)
                                 : NSColor(calibratedRed: 0.21, green: 0.62, blue: 0.33, alpha: 1)
        let tone = line.change != nil ? hue.withAlphaComponent(0.10)
            : line.number == nil && !line.text.isEmpty ? NSColor(calibratedWhite: 0.93, alpha: 1) : nil
        let text = NSMutableAttributedString(string: line.text, attributes: attributes)
        for span in line.emphasis {
            let bytes = line.text.utf8
            guard span.start >= 0, span.end <= bytes.count, span.end > span.start else { continue }
            let first = String(decoding: bytes.prefix(span.start), as: UTF8.self).utf16.count
            let last = String(decoding: bytes.prefix(span.end), as: UTF8.self).utf16.count
            text.addAttribute(.backgroundColor, value: hue.withAlphaComponent(0.24),
                              range: NSRange(location: first, length: last - first))
        }
        guard text.length > 0 else { return [PrintCell(text: text, number: line.number, tone: tone)] }
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        let source = line.text as NSString
        var parts: [PrintCell] = []
        var offset = 0
        while offset < text.length {
            let length = CTTypesetterSuggestLineBreak(typesetter, offset, Double(width))
            let count = length > 0 ? length : source.rangeOfComposedCharacterSequence(at: offset).length
            let fragment = text.attributedSubstring(from: NSRange(location: offset, length: count))
            parts.append(PrintCell(text: fragment, number: offset == 0 ? line.number : nil, tone: tone))
            offset += count
        }
        return parts
    }

    private func drawPage(_ index: Int, in rect: NSRect) {
        let middle = rect.midX
        let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        for (side, name) in names.prefix(2).enumerated() {
            let area = NSRect(x: rect.minX + CGFloat(side) * rect.width / 2 + 7,
                              y: rect.minY + 3, width: rect.width / 2 - 13, height: 17)
            drawClipped(NSAttributedString(string: name, attributes: [.font: font, .foregroundColor: NSColor.black]), in: area)
        }
        let start = rect.minY + 23
        for (offset, row) in pages[index].enumerated() {
            let y = start + CGFloat(offset) * rowHeight
            drawCell(row.left, in: NSRect(x: rect.minX, y: y, width: rect.width / 2, height: rowHeight))
            drawCell(row.right, in: NSRect(x: middle, y: y, width: rect.width / 2, height: rowHeight))
        }
        NSColor(calibratedWhite: 0.78, alpha: 1).setFill()
        NSRect(x: rect.minX, y: start - 1, width: rect.width, height: 0.5).fill()
        NSRect(x: middle, y: rect.minY, width: 0.5, height: 23 + CGFloat(pages[index].count) * rowHeight).fill()
        let footer = "\(index + 1) / \(pages.count)" as NSString
        let style: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular),
                                                    .foregroundColor: NSColor(calibratedWhite: 0.4, alpha: 1)]
        footer.draw(at: NSPoint(x: rect.maxX - footer.size(withAttributes: style).width,
                                y: rect.maxY - 14), withAttributes: style)
    }

    private func drawCell(_ cell: PrintCell, in rect: NSRect) {
        if let tone = cell.tone { tone.setFill(); rect.fill() }
        if numbers, let number = cell.number {
            let number = String(number) as NSString
            let style: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize - 1, weight: .regular),
                .foregroundColor: NSColor(calibratedWhite: 0.44, alpha: 1),
            ]
            number.draw(at: NSPoint(x: rect.minX + numberWidth - number.size(withAttributes: style).width - 3,
                                     y: rect.minY + 2), withAttributes: style)
        }
        if let text = cell.text {
            drawClipped(text, in: NSRect(x: rect.minX + numberWidth + 7, y: rect.minY + 1,
                                         width: rect.width - numberWidth - 15, height: rect.height - 1))
        }
    }

    private func drawClipped(_ text: NSAttributedString, in rect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        rect.clip()
        text.draw(at: rect.origin)
        NSGraphicsContext.restoreGraphicsState()
    }
}

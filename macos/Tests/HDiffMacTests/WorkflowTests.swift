import AppKit
import HDiffIntake
import Testing
@testable import HDiffCLI
@testable import HDiffMac

@Test func updateChecksOfferOnlyNewerBuildsAndHTTPSReleasePages() throws {
    let newer = Data(#"{"version":"1.4","build":12,"releasePage":"https://releases.example.invalid/hdiff/1.4"}"#.utf8)
    #expect(try AppRelease.available(in: newer, currentBuild: 11)?.version == "1.4")
    #expect(try AppRelease.available(in: newer, currentBuild: 12) == nil)
    #expect(try AppRelease.available(in: newer, currentBuild: 13) == nil)
    let insecure = Data(#"{"version":"1.5","build":13,"releasePage":"http://releases.example.invalid/hdiff/1.5"}"#.utf8)
    #expect(throws: (any Error).self) { try AppRelease.available(in: insecure, currentBuild: 12) }
}

@Test func commandLineSnapshotsAndGroupsTemporaries() throws {
    let directory = IntakeDirectory(id: UUID())
    let inputs = IntakeDirectory(id: UUID())
    try directory.create()
    try inputs.create()
    defer {
        directory.remove()
        inputs.remove()
    }
    let a = inputs.url.appendingPathComponent("A.txt")
    let b = inputs.url.appendingPathComponent("B.txt")
    try Data("original a".utf8).write(to: a)
    try Data("original b".utf8).write(to: b)
    let command = try Arguments([
        "--changeset", "--label", "Review", "--filelist", "--relative-path", "src/file.txt",
        a.path, "--snapshot", b.path, "--no-snapshot",
    ])
    let submitted = try command.request(in: directory)
    try directory.publish(submitted)
    #expect(directory.isPending)
    let received = try directory.consume()
    #expect(!directory.isPending)
    #expect(received.label == "Review")
    #expect(received.action == .changeset)
    #expect(received.entries.first?.title == "src/file.txt")
    #expect(received.wait == false)
    let files = try #require(received.entries.first?.files)
    #expect(files[0] != a.path)
    #expect(files[1] == b.path)
    try Data("rewritten".utf8).write(to: a)
    #expect(try String(contentsOfFile: files[0], encoding: .utf8) == "original a")
    #expect(throws: IntakeFailure.self) { try directory.consume() }
}

@Test @MainActor func gitChangesetCollectsFilesUntilFinalRequest() throws {
    let directory = IntakeDirectory(id: UUID())
    try directory.create()
    defer { directory.remove() }
    let a = directory.url.appendingPathComponent("A.txt")
    let b = directory.url.appendingPathComponent("B.txt")
    try Data("A".utf8).write(to: a)
    try Data("B".utf8).write(to: b)
    let workspace = Workspace()
    func request(_ name: String, complete: Bool) -> IntakeRequest {
        IntakeRequest(id: UUID(), action: .partialChangeset, label: "Git batch", wait: false,
                      group: "git-fixture", parentProcess: nil, files: [],
                      entries: [.init(path: name, files: [a.path, b.path])], base: nil,
                      output: nil, groupComplete: complete)
    }
    try workspace.receive(request("One.txt", complete: false))
    let tab = workspace.tab
    #expect(tab.incomingGroup == "git-fixture")
    try workspace.receive(request("Two.txt", complete: true))
    #expect(workspace.tab.id == tab.id)
    #expect(tab.externalChanges.map(\.title) == ["One.txt", "Two.txt"])
    #expect(tab.incomingGroup == nil)
    try workspace.receive(request("Separate.txt", complete: true))
    #expect(workspace.tab.id != tab.id)
}

@Test @MainActor func imageMergeSavesOriginalBytesAndCompletesOnlyOnClose() async throws {
    let directory = IntakeDirectory(id: UUID())
    try directory.create()
    defer { directory.remove() }
    let a = directory.url.appendingPathComponent("a.png")
    let b = directory.url.appendingPathComponent("b.tiff")
    let output = directory.url.appendingPathComponent("output.tiff")
    func image(_ color: NSColor, type: NSBitmapImageRep.FileType) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 1,
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                    isPlanar: false, colorSpaceName: .deviceRGB,
                                                    bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.setColor(color, atX: 0, y: 0)
        bitmap.setColor(color, atX: 1, y: 0)
        return try #require(bitmap.representation(using: type, properties: [:]))
    }
    try image(.red, type: .png).write(to: a)
    let original = try image(.blue, type: .tiff)
    try original.write(to: b)
    let request = IntakeRequest(id: directory.id, action: .merge, label: nil, wait: true,
                                group: nil, parentProcess: nil, files: [a.path, b.path], entries: [],
                                base: nil, output: output.path)
    let workspace = Workspace()
    try workspace.receive(request)
    let tab = workspace.tab
    for _ in 0..<100 where tab.comparison == nil && tab.error == nil {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(tab.imageConflict)
    #expect(tab.comparison?.kind == .image)
    #expect(!tab.canSaveMerge)
    tab.keepImage = 1
    #expect(tab.canSaveMerge)
    workspace.saveMerge()
    for _ in 0..<100 where tab.savedImage == nil && tab.error == nil {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(try Data(contentsOf: output) == original)
    #expect(directory.result() == nil)
    workspace.close(tab.id)
    #expect(directory.result() == 0)
}

@Test func folderScanExcludesHiddenAndNamedPatterns() async throws {
    let root = IntakeDirectory(id: UUID())
    try root.create()
    defer { root.remove() }
    let roots = [root.url.appendingPathComponent("A"), root.url.appendingPathComponent("B")]
    for folder in roots {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("ignored"), withIntermediateDirectories: true)
        try Data("visible".utf8).write(to: folder.appendingPathComponent("text.txt"))
        try Data("dot file".utf8).write(to: folder.appendingPathComponent(".hidden"))
        try Data("inner".utf8).write(to: folder.appendingPathComponent("ignored/inner.txt"))
    }
    var settings = FolderSettings()
    settings.rules = [.init(name: "Ignore fixture", pattern: #"^ignored$"#)]
    let options = try await settings.scan(roots: roots.map(\.path))
    #expect(options.ignored == 3)
    let snapshot: FolderSnapshot = try await Core.request("folders", options.fields)
    #expect(snapshot.rows.map(\.path) == ["text.txt"])
    #expect(snapshot.rows.first?.kind == .same)
}

@Test @MainActor func syntaxHighlightsOnlyTheLanguageOfEachSide() {
    let left = NSMutableAttributedString(string: "let value = 3 // tail\n")
    let right = NSMutableAttributedString(string: left.string)
    var leftState = TextHighlighter.State()
    var rightState = TextHighlighter.State()
    TextHighlighter(language: .plain, theme: .system).decorate(left, state: &leftState)
    TextHighlighter(language: .swift, theme: .system).decorate(right, state: &rightState)
    #expect(left.attribute(.foregroundColor, at: 0, effectiveRange: nil) == nil)
    #expect(right.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .systemPurple)
    #expect(right.attribute(.foregroundColor, at: 12, effectiveRange: nil) as? NSColor == .systemBlue)
    #expect(right.attribute(.foregroundColor, at: 14, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
}

@Test func sharedInboxCopiesPayloadAndDrainsOnce() throws {
    let root = IntakeDirectory(id: UUID())
    try root.create()
    defer { root.remove() }
    let inbox = SharedInbox(root: root.url.appendingPathComponent("Inbox", isDirectory: true))
    let source = root.url.appendingPathComponent("Shared.txt")
    try Data("file attachment".utf8).write(to: source)
    try inbox.enqueue([.file(source), .data("Capture.html", Data("<div>capture</div>".utf8))], label: "Shared capture")
    try FileManager.default.removeItem(at: source)
    let requests = inbox.importPending()
    let request = try #require(requests.first).get()
    defer { request.directory.remove() }
    #expect(request.label == "Shared capture")
    #expect(request.files.map(\.lastPathComponent) == ["Shared.txt", "Capture.html"])
    #expect(try String(contentsOf: request.files[0], encoding: .utf8) == "file attachment")
    #expect(try String(contentsOf: request.files[1], encoding: .utf8) == "<div>capture</div>")
    #expect(inbox.importPending().isEmpty)
}

@Test @MainActor func restoresFileTabsWithTheirChosenLayoutAndNames() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("hdiff-session-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let a = root.appendingPathComponent("A.txt")
    let b = root.appendingPathComponent("B.txt")
    try Data("original".utf8).write(to: a)
    try Data("updated".utf8).write(to: b)
    let name = "org.hdiff.fixture.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let before = Workspace()
    before.tab.a = .labeledFile(a, "Review A")
    before.tab.b = .file(b)
    before.tab.shelf = [try #require(before.tab.a), try #require(before.tab.b), .text("Clipboard", "temporary")]
    before.tab.layout = .fluid
    before.tab.syntaxLanguage = "JSON"
    before.tab.showShelf = true
    let transient = before.new()
    transient.a = .text("Clipboard", "temporary")
    WorkspacePersistence.save(before, defaults: defaults)
    let restored = Workspace()
    WorkspacePersistence.restore(restored, defaults: defaults)
    #expect(restored.tabs.count == 2)
    let original = try #require(restored.tabs.first)
    #expect(original.a?.name == "Review A")
    #expect(original.b?.path == b.path)
    #expect(original.shelf.count == 3)
    #expect(original.layout == .fluid)
    #expect(original.syntaxLanguage == "JSON")
    #expect(original.showShelf)
    #expect(restored.tab.a == .text("Clipboard", "temporary"))
}

@Test @MainActor func reopensAnEditedMergeAndValidatesRecoveredChoices() async throws {
    let domain = "org.hdiff.fixture.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    func finish(_ item: WorkspaceTab) async throws {
        for _ in 0..<100 {
            if !item.busy { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        Issue.record("Merge failed to finish")
    }
    let before = Workspace()
    let item = before.new(.merge)
    item.a = .text("A.txt", "header\nleft\nfooter\n")
    item.b = .text("B.txt", "header\nright\nfooter\n")
    before.refreshMerge(item)
    try await finish(item)
    let index = try #require(item.merge?.parts.first?.index)
    item.choices[index] = .b
    before.refreshMerge(item)
    try await finish(item)
    let exact = "header\nright\nmanual draft with no ending"
    item.merge?.draft.text = exact
    item.layout = .unified
    #expect(item.unsavedMerge)
    #expect(WorkspacePersistence.save(before, defaults: defaults))

    let reopened = Workspace()
    WorkspacePersistence.restore(reopened, defaults: defaults)
    try await finish(reopened.tab)
    #expect(reopened.tab.layout == .unified)
    #expect(reopened.tab.merge?.draft.text == exact)
    #expect(reopened.tab.merge?.draft.needsReview == false)
    #expect(reopened.tab.choices == [index: .b])
    #expect(reopened.tab.unsavedMerge)

    let recovery = MergeRecovery(item)
    let previous = try #require(item.merge?.parts.first)
    let shifted = MergePart(index: index + 2, a: previous.a, base: previous.base, b: previous.b)
    #expect(recovery.index(for: previous, among: [shifted]) == index + 2)
    let changed = MergePart(index: index, a: "different", base: previous.base, b: previous.b)
    #expect(recovery.index(for: previous, among: [changed]) == nil)
}

@Test @MainActor func intakeGroupsFoldersImagesAndOtherFiles() throws {
    let fixture = IntakeDirectory(id: UUID())
    try fixture.create()
    defer { fixture.remove() }
    let folder = fixture.url.appendingPathComponent("-folder", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let first = Input.text("Earlier", "a")
    let last = Input.text("Later", "b")
    let image = Input.image("Pasted PNG", Data())
    let workspace = Workspace()
    let original = workspace.tab
    workspace.offer([first, .file(folder), image, last], to: original)
    #expect(workspace.tabs.count == 3)
    let folderTab = try #require(workspace.tabs.dropFirst().first)
    let imageTab = try #require(workspace.tabs.dropFirst(2).first)
    #expect(original.shelf == [first, last])
    #expect(original.a == first && original.b == last)
    #expect(folderTab.mode == .folders && folderTab.a == .file(folder))
    #expect(imageTab.a == image)
}

@Test @MainActor func mixedIntakeWaitsForAllComparisonTabs() throws {
    let directory = IntakeDirectory(id: UUID())
    try directory.create()
    defer { directory.remove() }
    let file = directory.url.appending(path: "source.txt")
    let folder = directory.url.appending(path: "Folder", directoryHint: .isDirectory)
    try Data("sample".utf8).write(to: file)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let request = IntakeRequest(id: directory.id, action: .diff, label: nil, wait: true,
                                group: nil, parentProcess: nil, files: [file.path, folder.path],
                                entries: [], base: nil, output: nil, groupComplete: nil)
    let workspace = Workspace()
    try workspace.receive(request)
    let first = try #require(workspace.tabs.first)
    let last = try #require(workspace.tabs.dropFirst().first)
    workspace.close(first.id)
    #expect(directory.result() == nil)
    #expect(FileManager.default.fileExists(atPath: file.path))
    workspace.close(last.id)
    #expect(directory.result() == 0)
}

@Test func gitMergetoolMayOmitTheBasePath() throws {
    let directory = IntakeDirectory(id: UUID())
    try directory.create()
    defer { directory.remove() }
    let a = directory.url.appendingPathComponent("A.txt")
    let b = directory.url.appendingPathComponent("B.txt")
    try Data("local".utf8).write(to: a)
    try Data("incoming".utf8).write(to: b)
    let arguments = try Arguments(["--merge", "--base", "", "--output", b.path, a.path, b.path])
    let request = try arguments.request(in: directory)
    #expect(request.base == nil)
    #expect(request.wait)
}

@Test func gitDirectoryDiffRetainsBothSidesAfterGitRemovesItsTemporaryFolders() throws {
    let inputs = IntakeDirectory(id: UUID())
    let queue = IntakeDirectory(id: UUID())
    try inputs.create()
    try queue.create()
    defer {
        inputs.remove()
        queue.remove()
    }
    let a = inputs.url.appendingPathComponent("left", isDirectory: true)
    let b = inputs.url.appendingPathComponent("right", isDirectory: true)
    let manager = FileManager.default
    try manager.createDirectory(at: a, withIntermediateDirectories: false)
    try manager.createDirectory(at: b, withIntermediateDirectories: false)
    let working = inputs.url.appendingPathComponent("working.txt")
    try Data("committed".utf8).write(to: a.appendingPathComponent("file.txt"))
    try Data("working copy".utf8).write(to: working)
    try manager.createSymbolicLink(at: b.appendingPathComponent("file.txt"), withDestinationURL: working)
    let arguments = try Arguments(["--git-difftool", "--no-stdin", "--relative-path", "", a.path, b.path])
    let request = try arguments.request(in: queue)
    #expect(request.action == .diff)
    #expect(request.entries.isEmpty)
    inputs.remove()
    let copied = try request.files.map { path in
        try String(contentsOf: URL(fileURLWithPath: path).appendingPathComponent("file.txt"), encoding: .utf8)
    }
    #expect(copied == ["committed", "working copy"])
}

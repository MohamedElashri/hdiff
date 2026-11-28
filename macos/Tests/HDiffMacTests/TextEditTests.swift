import Darwin
import Foundation
import HDiffIntake
import Testing
@testable import HDiffMac

@Test func textChoicesStageExactChangesAndPreserveFileFormatOnSave() async throws {
    let fixture = IntakeDirectory(id: UUID())
    try fixture.create()
    defer { fixture.remove() }
    let a = fixture.url.appendingPathComponent("A.txt")
    let b = fixture.url.appendingPathComponent("B.txt")
    let originalA = "Intro\nLeft choice\nContext\nLeft ending"
    let originalB = "Intro\nRight choice\nContext\nRight ending"
    let bom = Data([0xff, 0xfe])
    try Data(originalA.utf8).write(to: a)
    try (bom + #require(originalB.data(using: .utf16LittleEndian))).write(to: b)
    try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: b.path)
    let attribute = "org.hdiff.fixture"
    let bytes = Array("preserved".utf8)
    #expect(setxattr(b.path, attribute, bytes, bytes.count, 0, 0) == 0)

    let pair = Pair.inputs(.file(a), .file(b))
    let comparison = try await TextProcessing.compare(pair, ignoreWhitespace: false, alignment: .center,
                                                       settings: TextProcessing())
    let stamps = try #require(comparison.textStamps)
    #expect(comparison.changes?.count == 2)
    let choices: [Int: MergeChoice] = [0: .a, 1: .bThenA]
    let plan = try await TextEditPlan.prepare(pair: pair, stamps: stamps, choices: choices, ignoreWhitespace: false)
    let preview = await NativeDiffView.previewing(try #require(comparison.rows), edits: choices)
    #expect(preview.filter { $0.change == 1 }.compactMap(\.right?.text) == ["Right ending", "Left ending"])
    #expect(try Data(contentsOf: b) == bom + #require(originalB.data(using: .utf16LittleEndian)))

    let outputA = "Intro\nLeft choice\nContext\nRight ending\nLeft ending"
    #expect(try plan.write(to: [a, b]) == 2)
    #expect(try String(contentsOf: a, encoding: .utf8) == outputA)
    #expect(try Data(contentsOf: b) == bom + #require(outputA.data(using: .utf16LittleEndian)))
    #expect(try FileTextProperties.read(Data(contentsOf: b)) ==
            FileTextProperties(encoding: "UTF-16 Little Endian", lineEndings: "LF"))
    #expect(FileTextProperties.read(bom + Data([0x41])) == nil)
    let attributes = try FileManager.default.attributesOfItem(atPath: b.path)
    #expect(attributes[.posixPermissions] as? NSNumber == 0o640)
    #expect(getxattr(b.path, attribute, nil, 0, 0, 0) == bytes.count)

    await #expect(throws: Core.Failure.self) {
        try await TextEditPlan.prepare(pair: pair, stamps: stamps, choices: choices, ignoreWhitespace: false)
    }
}

@Test func textSaveRechecksBothFilesBeforeReplacingEitherOne() throws {
    let fixture = IntakeDirectory(id: UUID())
    try fixture.create()
    defer { fixture.remove() }
    let a = fixture.url.appendingPathComponent("A.txt")
    let b = fixture.url.appendingPathComponent("B.txt")
    try Data("A".utf8).write(to: a)
    try Data("edited externally".utf8).write(to: b)
    let plan = TextEditPlan(originals: ["A", "B"], outputs: ["staged A", "staged B"])
    #expect(throws: Core.Failure.self) { try plan.write(to: [a, b]) }
    #expect(try String(contentsOf: a, encoding: .utf8) == "A")
    #expect(try String(contentsOf: b, encoding: .utf8) == "edited externally")
}

@Test(arguments: [false, true]) func textSaveRecoversAfterSecondReplacementFails(externalEdit: Bool) throws {
    let fixture = IntakeDirectory(id: UUID())
    try fixture.create()
    defer { fixture.remove() }
    let a = fixture.url.appendingPathComponent("A.txt")
    let b = fixture.url.appendingPathComponent("B.txt")
    try Data("A".utf8).write(to: a)
    try Data("B".utf8).write(to: b)
    let plan = TextEditPlan(originals: ["A", "B"], outputs: ["staged A", "staged B"])

    let failure = #expect(throws: Core.Failure.self) {
        try plan.write(to: [a, b]) { destination, replacement in
            if destination == b, replacement.lastPathComponent == "revised" {
                if externalEdit {
                    try Data("external edit".utf8).write(to: a)
                } else {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: replacement)
                }
                throw Core.Failure(message: "Simulated save failure")
            }
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: replacement)
        }
    }
    let recovery = try FileManager.default.contentsOfDirectory(at: fixture.url, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.hasPrefix(".hdiff-") }
    if externalEdit {
        #expect(recovery.count == 1)
        let original = try #require(recovery.first).appendingPathComponent("original")
        let path = try #require(failure?.message.split(separator: "\n").last)
        let reported = URL(fileURLWithPath: String(path))
        #expect(reported.resolvingSymlinksInPath().path == original.resolvingSymlinksInPath().path)
        #expect(try String(contentsOf: reported, encoding: .utf8) == "A")
        #expect(try String(contentsOf: a, encoding: .utf8) == "external edit")
    } else {
        #expect(recovery.isEmpty)
        #expect(try String(contentsOf: a, encoding: .utf8) == "A")
    }
    #expect(try String(contentsOf: b, encoding: .utf8) == "B")
}

@Test @MainActor func stagedEditsFollowNativeUndoAndRedoAfterDetaching() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let a = directory.appendingPathComponent("a.txt")
    let b = directory.appendingPathComponent("b.txt")
    try Data("local\n".utf8).write(to: a)
    try Data("remote\n".utf8).write(to: b)
    let windows = ComparisonWindows()
    let workspace = windows.primary
    let item = workspace.new()
    item.pair = .inputs(.file(a), .file(b))
    item.comparison = try await TextProcessing.compare(
        try #require(item.pair), ignoreWhitespace: false, alignment: .center, settings: TextProcessing()
    )
    workspace.chooseTextEdit(.a)
    #expect(item.textChoices == [0: .a])
    #expect(item.canUndoTextEdit)
    let detached = try #require(windows.detach(item, from: workspace))
    #expect(detached.tab === item)
    #expect(item.owner === detached)
    item.textUndoManager.undo()
    #expect(item.textChoices.isEmpty)
    #expect(item.canRedoTextEdit)
    item.textUndoManager.redo()
    #expect(item.textChoices == [0: .a])
    detached.resetTextEdits()
    #expect(item.textChoices.isEmpty)
    item.textUndoManager.undo()
    #expect(item.textChoices == [0: .a])
    #expect(try String(contentsOf: b, encoding: .utf8) == "remote\n")
}

@Test @MainActor func textEditsUseFolderFilesAndTheGitWorkingCopy() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let left = directory.appendingPathComponent("left")
    let right = directory.appendingPathComponent("right")
    try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let a = left.appendingPathComponent("file.txt")
    let b = right.appendingPathComponent("file.txt")
    try Data("committed\n".utf8).write(to: a)
    try Data("incoming\n".utf8).write(to: b)
    let rows: FolderSnapshot = try await Core.request("folders", ["roots": [left.path, right.path]])
    let folderRow = try #require(rows.rows.first { $0.path == "file.txt" })
    let workspace = Workspace()
    let folderTab = workspace.tab
    let pair = Pair.folder(rows.roots, folderRow)
    folderTab.pair = pair
    folderTab.comparison = try await TextProcessing.compare(
        pair, ignoreWhitespace: false, alignment: .center, settings: TextProcessing()
    )
    #expect(folderTab.allowsTextChoice(.aThenB))
    workspace.chooseTextEdit(.b)
    workspace.saveTextEdits()
    for _ in 0..<100 where folderTab.savingTextEdits {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(folderTab.error == nil)
    #expect(try String(contentsOf: a, encoding: .utf8) == "incoming\n")

    try Data("committed\n".utf8).write(to: a)
    try git(at: left, ["init", "-q"])
    try git(at: left, ["add", "--", "file.txt"])
    try git(at: left, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.test", "commit", "-qm", "fixture"])
    try Data("working copy\n".utf8).write(to: a)
    let snapshot: RepoSnapshot = try await Core.request("git", ["root": left.path, "a": "HEAD", "b": ""])
    let gitRow = try #require(snapshot.rows.first)
    let gitTab = workspace.new(.git)
    gitTab.gitRoot = left
    gitTab.repository = snapshot
    gitTab.selection = gitRow.id
    let gitPair = Pair.git(snapshot.reference, gitRow)
    gitTab.pair = gitPair
    gitTab.comparison = try await TextProcessing.compare(
        gitPair, ignoreWhitespace: false, alignment: .center, settings: TextProcessing()
    )
    #expect(gitTab.textEditDestinations[0] == nil)
    #expect(!gitTab.allowsTextChoice(.b))
    workspace.chooseTextEdit(.a)
    workspace.selectGitRow(nil, in: gitTab)
    #expect(gitTab.selection == gitRow.id)
    workspace.saveTextEdits()
    for _ in 0..<100 where gitTab.savingTextEdits || gitTab.busy {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(gitTab.error == nil)
    #expect(try String(contentsOf: a, encoding: .utf8) == "committed\n")
    #expect(gitTab.repository?.rows.isEmpty == true)
}

private func git(at directory: URL, _ arguments: [String]) throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    child.currentDirectoryURL = directory
    child.arguments = arguments
    var environment = ProcessInfo.processInfo.environment
    environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
    environment["GIT_CONFIG_NOSYSTEM"] = "1"
    child.environment = environment
    try child.run()
    child.waitUntilExit()
    if child.terminationStatus != 0 {
        throw Core.Failure(message: "Git fixture command failed.")
    }
}

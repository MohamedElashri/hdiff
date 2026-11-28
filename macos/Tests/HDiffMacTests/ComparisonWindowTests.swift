import Foundation
import HDiffIntake
import Testing
@testable import HDiffMac

@Test @MainActor func comparisonWindowsRestorePersistentTabsIndependently() throws {
    let suite = "org.hdiff.fixture.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
    let left = directory.appendingPathComponent("left.txt")
    let right = directory.appendingPathComponent("right.txt")
    try Data("left".utf8).write(to: left)
    try Data("right".utf8).write(to: right)
    let windows = ComparisonWindows()
    windows.primary.tab.a = .file(left)
    let pathTab = windows.primary.new(parent: windows.primary.tab.id)
    pathTab.label = "Detached"
    pathTab.b = .file(right)
    pathTab.layout = .fluid
    let detached = try #require(windows.detach(pathTab, from: windows.primary))
    #expect(detached.library === windows.primary.library)
    WorkspacePersistence.saveWindows(windows, defaults: defaults)

    let restored = ComparisonWindows()
    WorkspacePersistence.restore(restored.primary, defaults: defaults)
    #expect(WorkspacePersistence.restoreWindows(in: restored, defaults: defaults) == [detached.id])
    #expect(restored.primary.tab.a == .file(left))
    let other = try #require(restored.additional.first)
    #expect(other.tab.b == .file(right))
    #expect(other.tab.label == "Detached")
    #expect(other.tab.layout == .fluid)
    restored.mergeAll(into: restored.primary)
    #expect(restored.additional.isEmpty)
    #expect(restored.primary.tabs.count == 2)
    #expect(restored.primary.tabs.last?.owner === restored.primary)
}

@Test @MainActor func waitingRequestSurvivesMovingComparisonBetweenWindows() throws {
    let directory = IntakeDirectory(id: UUID())
    try directory.create()
    defer { directory.remove() }
    let first = directory.url.appendingPathComponent("A.txt")
    let second = directory.url.appendingPathComponent("B.txt")
    try Data("A".utf8).write(to: first)
    try Data("B".utf8).write(to: second)
    let windows = ComparisonWindows()
    let workspace = windows.primary
    workspace.tab.a = .text("first", "kept in the main window")
    let request = IntakeRequest(id: directory.id, action: .diff, label: "Waiting", wait: true,
                                group: nil, parentProcess: nil, files: [first.path, second.path], entries: [],
                                base: nil, output: nil)
    try workspace.receive(request)
    let tab = workspace.tab
    let detached = try #require(windows.detach(tab, from: workspace))
    #expect(directory.result() == nil)
    #expect(detached.tab.requests.first?.id == directory.id)
    windows.closed(detached)
    #expect(directory.result() == 0)
}

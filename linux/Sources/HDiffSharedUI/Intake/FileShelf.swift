import Foundation
import SwiftCrossUI

private struct ShelfOpenOtherInputs: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable ([SourceInput]) -> Void)? = nil
}

extension EnvironmentValues {
    var shelfOpenOtherInputs: (@MainActor @Sendable ([SourceInput]) -> Void)? {
        get { self[ShelfOpenOtherInputs.self] }
        set { self[ShelfOpenOtherInputs.self] = newValue }
    }
}

struct ShelfItem: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    let source: SourceInput
    var displayName: String? = nil

    var name: String { displayName ?? source.name ?? source.path.map(pathName) ?? "Text" }

    static func including(_ sources: [SourceInput], in items: [Self]) -> [Self] {
        var updated = items
        for source in sources where source.kind != "missing" && !updated.contains(where: { $0.source == source }) {
            updated.append(Self(source: source))
        }
        return updated
    }
}

struct FileShelf: View {
    @Binding var items: [ShelfItem]
    let sources: [SourceInput]
    let width: Double
    let palette: ComparisonPalette
    let type: String
    var directories = false
    var acceptsText = false
    let acceptsChanges: Bool
    let assign: @MainActor @Sendable (SourceInput, Int) -> Void
    let compare: @MainActor @Sendable (SourceInput, SourceInput) -> Void
    let history: (@MainActor @Sendable (String) -> Void)?
    let reportError: @MainActor @Sendable (String) -> Void
    @State private var selected: UUID?
    @State private var renaming = false
    @State private var pickingItems = false
    @State private var name = ""
    @State private var chooser: UUID?
    @State private var applications: [DesktopFiles.FileApplication] = []

    private struct CardDetails: Sendable {
        let subtitle: String?
        let thumbnail: Data?

        init(_ source: SourceInput) {
            guard let path = source.path else {
                subtitle = source.text.map { "\($0.utf8.count.formatted()) bytes · Text" }
                thumbnail = source.data.flatMap { $0.count <= 8 * 1024 * 1024 ? $0 : nil }
                return
            }
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            let kind = attributes?[.type] as? FileAttributeType
            let size = (attributes?[.size] as? NSNumber)?.intValue
            let date = (attributes?[.modificationDate] as? Date)?.formatted(date: .abbreviated, time: .omitted)
            subtitle = [kind == .typeDirectory ? "Folder" : size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }, date]
                .compactMap { $0 }.joined(separator: " · ")
            let imageExtensions = ["png", "jpg", "jpeg", "gif", "webp", "tif", "tiff", "bmp", "ico", "heic", "heif"]
            thumbnail = if kind == .typeRegular, let size, size <= 16 * 1024 * 1024,
                           imageExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased()) {
                FolderInspection.thumbnail(path, pixelSize: 48)
            } else { nil }
        }
    }

    @State private var details: [UUID: CardDetails] = [:]
    @Environment(\.chooseFileSaveDestination) private var saveDestination
    @Environment(\.shelfMove) private var moveToComparison
    @Environment(\.shelfRemove) private var removeAssigned
    @Environment(\.shelfOpenOtherInputs) private var openOtherInputs

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(items) { item in
                            card(item, width: max(210, min(398, (width - 119) / 2)))
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(height: 52)
                .onFileDrop { paths in
                    guard acceptsChanges, !paths.isEmpty else { return false }
                    add(paths)
                    return true
                }
                Button {
                    pickingItems = true
                    Task { @MainActor in
                        defer { pickingItems = false }
                        let paths = await chooseLocalFiles(title: directories ? "Add Folders to Shelf" : "Add Files to Shelf",
                                                           parent: WorkspaceMenu.activeWindow?.nativeWindow,
                                                           directories: directories)
                        if !paths.isEmpty { add(paths) }
                    }
                } label: {
                    Text("Add…").padding(5).background(palette.pill)
                }.buttonStyle(.plain).disabled(!acceptsChanges || pickingItems)
            }
            .padding(.horizontal, 8)
            if let selected, let index = items.firstIndex(where: { $0.id == selected }) {
                actions(items[index], index: index)
            }
        }
        .onAppear { includeSources() }
        .onChange(of: sources) { includeSources() }
        .task(id: items.map(\.id)) {
            let wanted = Set(items.map(\.id))
            details = details.filter { wanted.contains($0.key) }
            let missing = items.filter { details[$0.id] == nil }
            let loaded = await Task.detached(priority: .utility) {
                await withTaskGroup(of: (UUID, CardDetails).self) { group in
                    var result: [UUID: CardDetails] = [:]
                    // Keep file and image decoding off the GTK thread, with at most two workers.
                    for index in 0..<min(2, missing.count) {
                        group.addTask { (missing[index].id, CardDetails(missing[index].source)) }
                    }
                    var next = min(2, missing.count)
                    for await (source, info) in group {
                        result[source] = info
                        if next < missing.count {
                            let item = missing[next]
                            group.addTask { (item.id, CardDetails(item.source)) }
                            next += 1
                        }
                    }
                    return result
                }
            }.value
            if !Task.isCancelled { details.merge(loaded) { _, new in new } }
        }
    }

    private func card(_ item: ShelfItem, width: Double) -> some View {
        Button {
            selected = selected == item.id ? nil : item.id
            renaming = false
        } label: {
            HStack(spacing: 8) {
                VStack(spacing: 1) {
                    SideBadge(side: 0, palette: palette, active: sources.first == item.source)
                    SideBadge(side: 1, palette: palette, active: sources.last == item.source)
                }
                if let thumbnail = details[item.id]?.thumbnail {
                    FolderPreviewPicture(bytes: thumbnail).frame(width: 42, height: 32)
                } else {
                    ChromeIcon.file.outline(palette.muted).frame(width: 22, height: 20)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    Text(details[item.id]?.subtitle ?? (item.source.text != nil ? "Text" : (item.source.data != nil ? "Image" : type)))
                        .font(.system(size: 10)).foregroundColor(palette.muted)
                }
                Spacer(minLength: 3)
                ChromeIcon.down.outline(palette.muted)
            }
            .padding(.horizontal, 5)
            .frame(width: width, height: 40)
            .background(RoundedRectangle(cornerRadius: 5).fill(selected == item.id ? palette.selectedList : palette.card))
            .overlay { RoundedRectangle(cornerRadius: 5).chromeStroke(palette.cardBorder) }
        }
        .buttonStyle(.plain)
        .help("Actions for \(item.name)")
        .contextActions(contextActions(item))
        .shelfDrag(enabled: acceptsChanges) { distance, outside in
            if outside { remove(item) }
            else { reorder(item.id, by: Int((distance / (width + 7)).rounded())) }
        }
    }

    private func contextActions(_ item: ShelfItem) -> [ContextAction] {
        [
            .init(title: "Select as A", enabled: acceptsChanges && sources.first != item.source) { assign(item.source, 0) },
            .init(title: "Select as B", enabled: acceptsChanges && sources.last != item.source) { assign(item.source, 1) },
            .init(title: "Set Display Name…") {
                selected = item.id
                name = item.displayName ?? ""
                renaming = true
            },
            .init(title: "Move to New Comparison", enabled: acceptsChanges && moveToComparison != nil) {
                moveToComparison?(item)
            },
            .init(title: "Remove from Shelf", enabled: canRemove(item)) { remove(item) }
        ] + fileContext(item)
    }

    private func fileContext(_ item: ShelfItem) -> [ContextAction] {
        guard let path = item.source.path else { return [] }
        return [
            .init(title: "Open In…") { chooseApplication(item, path: path) },
            .init(title: "Copy File Contents", enabled: !directories) { copyFile(path) },
            .init(title: "Open Enclosing Folder in Terminal") {
                desktopAction { try DesktopFiles.openEnclosingTerminal(path) }
            },
        ]
    }

    private func canRemove(_ item: ShelfItem) -> Bool {
        !sources.contains(item.source) || (acceptsChanges && removeAssigned != nil)
    }

    private func remove(_ item: ShelfItem) {
        guard canRemove(item) else { return }
        if sources.contains(item.source) { removeAssigned?(item) }
        else { items.removeAll { $0.id == item.id } }
        if selected == item.id { selected = nil }
    }

    private func chooseApplication(_ item: ShelfItem, path: String) {
        selected = item.id
        chooser = item.id
        applications = []
        Task {
            let next = await Task.detached(priority: .utility) { DesktopFiles.applications(for: path) }.value
            guard chooser == item.id, selected == item.id else { return }
            applications = next
            if next.isEmpty {
                chooser = nil
                reportError("No associated applications are available for this file type.")
            }
        }
    }

    private func desktopAction(_ operation: @escaping @Sendable () throws -> Void) {
        Task {
            do { try await Task.detached(priority: .utility) { try operation() }.value }
            catch { reportError(error.localizedDescription) }
        }
    }

    private func copyFile(_ path: String) {
        Task {
            do {
                let text = try await Task.detached(priority: .utility) {
                    let attributes = try FileManager.default.attributesOfItem(atPath: path)
                    guard (attributes[.type] as? FileAttributeType) == .typeRegular else {
                        throw Core.Failure(message: "Choose a regular text file.")
                    }
                    let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
                    defer { try? file.close() }
                    let maximum = 8 * 1024 * 1024
                    let data = try file.read(upToCount: maximum + 1) ?? Data()
                    guard data.count <= maximum, let text = InspectedText(data) else {
                        throw Core.Failure(message: "Copy File Contents supports text files up to 8 MiB.")
                    }
                    return text.value
                }.value
                copyText(text)
            } catch { reportError(error.localizedDescription) }
        }
    }

    private func actions(_ item: ShelfItem, index: Int) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                Button("Select as A") { assign(item.source, 0) }.disabled(!acceptsChanges || sources.first == item.source)
                Button("Select as B") { assign(item.source, 1) }.disabled(!acceptsChanges || sources.last == item.source)
                Button("Set Display Name…") { name = item.displayName ?? ""; renaming.toggle() }
                Button("Move Left") { move(index, by: -1) }.disabled(index == 0)
                Button("Move Right") { move(index, by: 1) }.disabled(index == items.count - 1)
                Button("Remove from Shelf") { remove(item) }.disabled(!canRemove(item))
                Spacer(minLength: 0)
                Button("Close") { selected = nil }
            }
            if renaming {
                HStack(spacing: 5) {
                    TextField("Display name", text: $name).frame(width: 214)
                    Button("Apply Name") {
                        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
                        items[index].displayName = value.isEmpty ? nil : value
                        renaming = false
                    }
                    Spacer(minLength: 0)
                }
            }
            HStack(spacing: 5) {
                if let moveToComparison {
                    Button("Move to New Comparison") { moveToComparison(item) }.disabled(!acceptsChanges)
                }
                if let other = sources.first(where: { $0.kind != "missing" && $0 != item.source }) {
                    Button("Compare in New Tab") { compare(item.source, other) }
                }
                if let text = item.source.text {
                    Button("Copy Text") { copyText(text) }
                    Button("Save Content…") { save(text, named: item.name) }
                } else if let data = item.source.data {
                    Button("Save Content…") { save(data, named: item.name) }
                } else if let path = item.source.path {
                    DesktopFileButton(title: "Open", path: path, reveal: false, onError: reportError)
                    DesktopFileButton(title: "Show in File Manager", path: path, onError: reportError)
                    Button("Open In…") { chooseApplication(item, path: path) }
                    Button("Copy Path") { copyText(path) }
                    if let history { Button("Show File History") { history(path) } }
                }
                if acceptsText {
                    Button("Add Clipboard Text") {
                        Task { @MainActor in
                            guard let text = await readClipboardText() else {
                                reportError("The clipboard does not contain text.")
                                return
                            }
                            items = ShelfItem.including([.text("Clipboard Text", text)], in: items)
                        }
                    }.disabled(!acceptsChanges)
                }
                Spacer(minLength: 0)
            }
            if chooser == item.id, let path = item.source.path {
                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        ForEach(applications) { app in
                            Button(app.name) { chooser = nil; desktopAction { try DesktopFiles.open(path, in: app) } }
                        }
                        Button("Cancel") { chooser = nil }
                    }
                }.frame(height: 32)
            }
        }
        .padding(6)
        .background(palette.card)
    }

    private func add(_ paths: [String]) {
        guard paths.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) else {
            reportError("Some files could not be added to the shelf.")
            return
        }
        let incoming = paths.map(SourceInput.file)
        guard let openOtherInputs else {
            items = ShelfItem.including(incoming.filter { ($0.category == .folder) == directories }, in: items)
            return
        }
        let category = sources.first { $0.kind != "missing" }?.category ?? items.first?.source.category
            ?? incoming.first?.category
        items = ShelfItem.including(incoming.filter { $0.category == category }, in: items)
        let others = incoming.filter { $0.category != category }
        if !others.isEmpty { openOtherInputs(others) }
    }

    private func includeSources() {
        let updated = ShelfItem.including(sources, in: items)
        if updated != items { items = updated }
    }

    private func move(_ index: Int, by distance: Int) {
        guard items.indices.contains(index), items.indices.contains(index + distance) else { return }
        items.swapAt(index, index + distance)
    }

    private func reorder(_ source: UUID, by positions: Int) {
        guard positions != 0, let from = items.firstIndex(where: { $0.id == source }) else { return }
        let to = min(items.count - 1, max(0, from + positions))
        guard to != from else { return }
        var reordered = items
        let item = reordered.remove(at: from)
        reordered.insert(item, at: to)
        items = reordered
    }

    private func save(_ text: String, named name: String) {
        save(Data(text.utf8), named: name)
    }

    private func save(_ data: Data, named name: String) {
        Task { @MainActor in
            guard let url = await saveDestination(title: "Save Shelf Content", defaultFileName: name) else { return }
            do { try data.write(to: url, options: .atomic) }
            catch { reportError(error.localizedDescription) }
        }
    }
}

private struct ShelfMoveKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (ShelfItem) -> Void)? = nil
}

private struct ShelfRemoveKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (ShelfItem) -> Void)? = nil
}

extension EnvironmentValues {
    var shelfMove: (@MainActor @Sendable (ShelfItem) -> Void)? {
        get { self[ShelfMoveKey.self] }
        set { self[ShelfMoveKey.self] = newValue }
    }

    var shelfRemove: (@MainActor @Sendable (ShelfItem) -> Void)? {
        get { self[ShelfRemoveKey.self] }
        set { self[ShelfRemoveKey.self] = newValue }
    }
}

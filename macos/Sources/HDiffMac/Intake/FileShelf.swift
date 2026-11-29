import AppKit
import QuickLookThumbnailing
import SwiftUI

enum ShelfVisibility: String, CaseIterable, Identifiable {
    case automatic = "Automatic", visible = "Show", hidden = "Hide"
    static let key = "hdiff.fileShelf.visibility"
    static var current: Self {
        UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .automatic
    }
    var id: Self { self }
}

struct FileShelf: View {
    let workspace: Workspace
    let tab: WorkspaceTab
    @ViewState private var selected: Input?
    @ViewState private var rename: Input?
    @ViewState private var name = ""
    @ViewState private var leading: CGFloat = 0
    @GestureState private var dragging: DraggedCard?

    private let inset: CGFloat = 8
    private let spacing: CGFloat = 7
    private let cardHeight: CGFloat = 40
    private let shelfHeight: CGFloat = 52

    var body: some View {
        GeometryReader { geometry in
            let width = cardWidth(in: geometry.size.width)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: spacing) {
                        ForEach(tab.shelf, id: \.self) { input in
                            item(input, width: width, viewport: geometry.size.width)
                                .id(input)
                                .simultaneousGesture(dragGesture(for: input, width: width, viewport: geometry.size.width))
                        }
                        Color.clear
                            .frame(width: emptyWidth(in: geometry.size.width, cardWidth: width), height: cardHeight)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { workspace.chooseFiles() }
                            .contextMenu { Button("Add Files…") { workspace.chooseFiles() } }
                    }
                    .padding(.horizontal, inset)
                    .padding(.vertical, (shelfHeight - cardHeight) / 2)
                    .onGeometryChange(for: CGFloat.self) { geometry in
                        geometry.frame(in: .named(ShelfSpace.viewport)).minX
                    } action: { leading = $0 }
                }
                .scrollIndicators(.hidden)
                .onChange(of: selected) { _, value in
                    if let value { withAnimation(.easeInOut(duration: 0.15)) { proxy.scrollTo(value, anchor: .center) } }
                }
                .task(id: scrollDirection(in: geometry.size.width)) {
                    await scrollWhileDragging(proxy, viewport: geometry.size.width, cardWidth: width)
                }
            }
            .coordinateSpace(name: ShelfSpace.viewport)
        }
        .frame(height: shelfHeight)
        .comparisonBar()
        .accessibilityLabel("File Shelf")
        .focusable()
        .onKeyPress(.leftArrow) { select(by: -1); return .handled }
        .onKeyPress(.rightArrow) { select(by: 1); return .handled }
        .onKeyPress(characters: CharacterSet(charactersIn: "aAbB")) { press in
            guard let selected else { return .ignored }
            choose(selected, side: press.characters.lowercased() == "a" ? 0 : 1)
            return .handled
        }
        .alert("Set Display Name", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } })) {
            TextField("Name", text: $name)
            Button("Rename") {
                if let rename, let index = tab.shelf.firstIndex(of: rename) {
                    workspace.renameShelfInput(rename, name, in: tab)
                    if tab.shelf.indices.contains(index) { selected = tab.shelf[index] }
                }
                rename = nil
            }
            Button("Cancel", role: .cancel) { rename = nil }
        }
        .onChange(of: tab.shelf) { _, shelf in
            if let selected, !shelf.contains(selected) { self.selected = nil }
        }
    }

    private func cardWidth(in viewport: CGFloat) -> CGFloat {
        let count = CGFloat(min(max(tab.shelf.count, 1), 3))
        let free = viewport - 2 * inset - 42 - count * spacing
        return min(398, max(190, floor(free / count)))
    }

    private func emptyWidth(in viewport: CGFloat, cardWidth: CGFloat) -> CGFloat {
        max(42, viewport - 2 * inset - CGFloat(tab.shelf.count) * (cardWidth + spacing))
    }

    private func item(_ input: Input, width: CGFloat, viewport: CGFloat) -> some View {
        let current = input == tab.a || input == tab.b
        let dragSource = dragging?.input == input
        let drop = dragging.map { destination($0.start, $0.point, width: width, viewport: viewport) }
        let removed = dragSource && drop == .remove
        let receiving = drop.flatMap { placement in
            if case let .reorder(index) = placement, tab.shelf.indices.contains(index) { return tab.shelf[index] == input }
            return nil
        } ?? false
        return HStack(spacing: 7) {
            VStack(spacing: 1) {
                sideButton("A", input: input, side: 0, active: input == tab.a)
                sideButton("B", input: input, side: 1, active: input == tab.b)
            }
            FileShelfMetadata(input: input, current: current, revision: current ? tab.revision : nil,
                              onSelect: { selected = input },
                              selectAsB: { selectAsB(input) }, rename: { beginRename(input) })
                .frame(maxWidth: .infinity, alignment: .leading)
            Menu { actions(input) } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Actions for \(input.name)")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .frame(width: 25)
        }
        .padding(.leading, 5).padding(.trailing, 4)
        .frame(width: width, height: cardHeight)
        .background(cardBackground(input), in: RoundedRectangle(cornerRadius: 5))
        .overlay {
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(removed ? .red.opacity(0.75) :
                              receiving && !dragSource ? Color.comparisonAccent :
                              current ? Color.comparisonAccent.opacity(0.32) : .primary.opacity(0.11),
                              lineWidth: removed || receiving && !dragSource ? 1.4 : 0.75)
                .allowsHitTesting(false)
        }
        .opacity(dragSource && !removed ? 0.65 : 1)
        .contentShape(Rectangle())
        .onTapGesture { selected = input }
        .contextMenu { actions(input) }
        .help(input.path ?? input.name)
        .accessibilityAddTraits(selected == input ? .isSelected : [])
    }

    private func cardBackground(_ input: Input) -> Color {
        selected == input ? Color.comparisonAccent.opacity(0.16) : Color(nsColor: .labelColor).opacity(0.07)
    }

    private func beginRename(_ input: Input) {
        selected = input
        name = input.name
        rename = input
    }

    private func selectAsB(_ input: Input) {
        selected = input
        if input != tab.b { workspace.assign(input, side: 1) }
    }

    private func sideButton(_ name: String, input: Input, side: Int, active: Bool) -> some View {
        let marked = input == tab.a || input == tab.b
        return Button { choose(input, side: side) } label: {
            Text(name)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(active ? .white : Color.comparisonAccent)
                .frame(width: 16, height: 15)
                .background(Color.comparisonAccent.opacity(active ? 0.9 : 0.13), in: RoundedRectangle(cornerRadius: 3))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(marked && tab.a != nil && tab.b != nil ? "Swap A & B" : "Select as \(name)")
        .accessibilityLabel(marked && tab.a != nil && tab.b != nil ? "\(name), Swap A and B" : "Select \(input.name) as \(name)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private enum ShelfSpace { case viewport }

    private struct DraggedCard {
        let input: Input
        let start: CGPoint
        let point: CGPoint
    }

    private func dragGesture(for input: Input, width: CGFloat, viewport: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 7, coordinateSpace: .named(ShelfSpace.viewport))
            .updating($dragging) { value, state, _ in
                state = DraggedCard(input: input, start: value.startLocation, point: value.location)
            }
            .onEnded { value in
                guard let source = tab.shelf.firstIndex(of: input), !tab.copying else { return }
                switch destination(value.startLocation, value.location, width: width, viewport: viewport) {
                case .cancel:
                    break
                case .remove:
                    remove(input)
                case let .reorder(index):
                    if index != source {
                        tab.shelf.remove(at: source)
                        tab.shelf.insert(input, at: index)
                    }
                    selected = input
                }
            }
    }

    private func destination(_ start: CGPoint, _ point: CGPoint, width: CGFloat, viewport: CGFloat) -> ShelfDropPlacement {
        ShelfDropPlacement.resolve(start: start, end: point, viewport: CGSize(width: viewport, height: shelfHeight),
                                   count: tab.shelf.count,
                                   firstCenter: leading + inset + width / 2, stride: width + spacing)
    }

    private func scrollDirection(in viewport: CGFloat) -> Int {
        guard let dragging, abs(dragging.start.y - dragging.point.y) < shelfHeight / 2 else { return 0 }
        let movement = dragging.point.x - dragging.start.x
        if movement < -12, dragging.point.x < 28 { return -1 }
        if movement > 12, dragging.point.x > viewport - 28 { return 1 }
        return 0
    }

    private func scrollWhileDragging(_ proxy: ScrollViewProxy, viewport: CGFloat, cardWidth: CGFloat) async {
        while !Task.isCancelled {
            let direction = scrollDirection(in: viewport)
            guard direction != 0, let dragging else { return }
            let edge = CGPoint(x: direction < 0 ? 0 : viewport, y: dragging.start.y)
            guard case let .reorder(index) = destination(dragging.start, edge, width: cardWidth, viewport: viewport),
                  tab.shelf.indices.contains(index + direction) else { return }
            withAnimation(.easeOut(duration: 0.13)) {
                proxy.scrollTo(tab.shelf[index + direction], anchor: direction < 0 ? .leading : .trailing)
            }
            do { try await Task.sleep(for: .milliseconds(165)) } catch { return }
        }
    }

    private func select(by amount: Int) {
        guard !tab.shelf.isEmpty else { return }
        let index = selected.flatMap { tab.shelf.firstIndex(of: $0) } ?? (amount < 0 ? tab.shelf.count : -1)
        selected = tab.shelf[min(max(index + amount, 0), tab.shelf.count - 1)]
    }

    private func choose(_ input: Input, side: Int) {
        selected = input
        if tab.a != nil, tab.b != nil, input == tab.a || input == tab.b {
            workspace.swap()
        } else {
            workspace.assign(input, side: side)
        }
    }

    @ViewBuilder
    private func actions(_ input: Input) -> some View {
        Button("Select as A") { workspace.assign(input, side: 0) }
        Button("Select as B") { workspace.assign(input, side: 1) }
        Divider()
        Button("Set Display Name…") { beginRename(input) }
        Button("Move Left") { move(input, by: -1) }.disabled(tab.shelf.first == input)
        Button("Move Right") { move(input, by: 1) }.disabled(tab.shelf.last == input)
        Button("Move to New Comparison") {
            workspace.moveShelfInput(input, from: tab)
        }
        if let content = saveableContent(of: input) {
            Button("Save Content…") {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = content.name
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do { try content.data.write(to: url, options: .atomic) }
                catch { tab.error = error.localizedDescription }
            }
        }
        Button("Remove from Shelf") { remove(input) }
        Divider()
        PathActions(input: input)
    }

    private func remove(_ input: Input) {
        workspace.removeShelfInput(input, from: tab)
        if selected == input { selected = nil }
    }

    private func saveableContent(of input: Input) -> (name: String, data: Data)? {
        switch input {
        case let .text(name, text):
            return (name + ".txt", Data(text.utf8))
        case let .image(name, data):
            return (name, data)
        default:
            return nil
        }
    }

    private func move(_ input: Input, by offset: Int) {
        guard let index = tab.shelf.firstIndex(of: input), tab.shelf.indices.contains(index + offset) else { return }
        tab.shelf.swapAt(index, index + offset)
    }
}

enum ShelfDropPlacement: Equatable {
    case reorder(Int)
    case remove
    case cancel

    static func resolve(
        start: CGPoint, end: CGPoint, viewport: CGSize, count: Int, firstCenter: CGFloat, stride: CGFloat
    ) -> Self {
        if (end.y < -10 || end.y > viewport.height + 10),
           abs(end.y - start.y) > abs(end.x - start.x) {
            return .remove
        }
        guard count > 0, (0...viewport.width).contains(end.x), (0...viewport.height).contains(end.y) else {
            return .cancel
        }
        let index = Int(((end.x - firstCenter) / max(stride, 1)).rounded())
        return .reorder(min(max(0, index), count - 1))
    }
}

private struct FileShelfMetadata: View {
    let input: Input
    let current: Bool
    let revision: UUID?
    let onSelect: () -> Void
    let selectAsB: () -> Void
    let rename: () -> Void

    @Environment(\.displayScale) private var displayScale
    @ViewState private var modified: Date?
    @ViewState private var thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 7) {
            image
                .frame(width: 25, height: 29)
                .contentShape(Rectangle())
                .gesture(taps(double: selectAsB))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 0) {
                    Text(input.name)
                        .font(.system(size: 11, weight: current ? .semibold : .medium))
                        .lineLimit(1).truncationMode(.middle)
                        .contentShape(Rectangle())
                        .gesture(taps(double: rename))
                        .accessibilityAction(named: Text("Set Display Name"), rename)
                    Color.clear.frame(minWidth: 0, maxWidth: .infinity, maxHeight: 13)
                        .layoutPriority(-1)
                        .contentShape(Rectangle())
                        .gesture(taps(double: selectAsB))
                        .accessibilityHidden(true)
                }
                Text(subtitle)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(taps(double: selectAsB))
            }
        }
        .task(id: revision) {
            thumbnail = nil
            modified = nil
            if let url = input.url {
                thumbnail = NSWorkspace.shared.icon(forFile: url.path)
                let date = await Task.detached(priority: .utility) {
                    var file = url
                    file.removeCachedResourceValue(forKey: .contentModificationDateKey)
                    return try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                }.value
                guard !Task.isCancelled else { return }
                modified = date
                guard !url.hasDirectoryPath else { return }
                let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 25, height: 29),
                                                            scale: displayScale, representationTypes: .thumbnail)
                if let result = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request),
                   !Task.isCancelled { thumbnail = result.nsImage }
            } else if case let .image(_, data) = input {
                thumbnail = NSImage(data: data)
            }
        }
    }

    @ViewBuilder
    private var image: some View {
        if let icon = thumbnail {
            Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: input.shelfSymbol)
                .font(.system(size: 19, weight: .light)).foregroundStyle(.secondary)
        }
    }

    private func taps(double: @escaping () -> Void) -> some Gesture {
        TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { tap in
            switch tap {
            case .first: double()
            case .second: onSelect()
            }
        }
    }

    private var subtitle: String {
        if let modified { return "Modified \(modified.formatted(date: .abbreviated, time: .shortened))" }
        switch input {
        case .file, .labeledFile: return input.url?.hasDirectoryPath == true ? "Folder" : "File"
        case .text: return "Text"
        case .image: return "Image"
        case .missing: return "Missing File"
        }
    }
}

private extension Input {
    var shelfSymbol: String {
        switch self {
        case .file, .labeledFile: "doc"
        case .text: "doc.text"
        case .image: "photo"
        case .missing: "doc.questionmark"
        }
    }
}

struct PathActions: View {
    let input: Input

    @ViewBuilder
    var body: some View {
        if let url = input.url {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Open") { NSWorkspace.shared.open(url) }
            if !url.hasDirectoryPath {
                Menu("Open In") {
                    ForEach(NSWorkspace.shared.urlsForApplications(toOpen: url), id: \.self) { application in
                        Button(application.deletingPathExtension().lastPathComponent) {
                            NSWorkspace.shared.open([url], withApplicationAt: application,
                                                    configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
                        }
                    }
                }
            }
            Button("Open Enclosing Folder in Terminal") {
                let folder = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
                guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
                NSWorkspace.shared.open([folder], withApplicationAt: terminal,
                                        configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
            }
            Button("Copy Path") { copy(url.path) }
            if !url.hasDirectoryPath {
                Button("Copy File Contents") {
                    if let text = try? String(contentsOf: url, encoding: .utf8) { copy(text) }
                }
            }
            Menu("Enclosing Folders") {
                ForEach(parents(of: url), id: \.self) { parent in
                    Button(parent.path) { NSWorkspace.shared.open(parent) }
                }
            }
        } else if case let .text(_, text) = input {
            Button("Copy Text") { copy(text) }
        }
    }

    private func parents(of url: URL) -> [URL] {
        var parent = url.deletingLastPathComponent()
        var results: [URL] = []
        while parent.path != "/" && !parent.path.isEmpty {
            results.append(parent)
            parent.deleteLastPathComponent()
        }
        return results
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct RecentItems: View {
    let workspace: Workspace

    var body: some View {
        ForEach(workspace.recents.filter(\.favorite)) { recent in
            Button { workspace.openRecent(recent) } label: { Label(recent.title, systemImage: "star.fill") }
                .help(recent.paths.joined(separator: "\n"))
        }
        if workspace.recents.contains(where: \.favorite), workspace.recents.contains(where: { !$0.favorite }) {
            Divider()
        }
        ForEach(workspace.recents.filter { !$0.favorite }) { recent in
            Button(recent.title) { workspace.openRecent(recent) }
                .help(recent.paths.joined(separator: "\n"))
        }
    }
}

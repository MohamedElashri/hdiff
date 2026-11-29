import Foundation
import SwiftCrossUI

struct ExternalChangeset: Codable, Sendable {
    struct FilePair: Codable, Identifiable, Sendable {
        var id = UUID()
        let a: String
        let b: String
        var relativePath: String? = nil
        var name: String { relativePath ?? pathName(b == "/dev/null" ? a : b) }

        func comparison() throws -> WorkspaceContent {
            func source(_ path: String) -> SourceInput {
                path == "/dev/null" ? .missing("Missing") : .file(path)
            }
            return try .compareInputs(source(a), source(b))
        }
    }

    struct GitProcess: Codable, Hashable, Sendable {
        let pid: Int
        let start: UInt64
        let boot: String

        var running: Bool {
            guard let systemBoot = try? String(contentsOfFile: "/proc/sys/kernel/random/boot_id", encoding: .utf8),
                  systemBoot.trimmingCharacters(in: .whitespacesAndNewlines) == boot,
                  let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
                  let nameEnd = stat.lastIndex(of: ")") else { return false }
            let fields = stat[stat.index(after: nameEnd)...].split(whereSeparator: \.isWhitespace)
            return fields.count > 19 && fields[0] != "Z" && UInt64(fields[19]) == start
        }
    }

    let label: String
    var files: [FilePair]
    var externalID: String? = nil
    var complete: Bool? = nil
    var gitProcess: GitProcess? = nil

    init(label: String, paths: [String], externalID: String? = nil, complete: Bool? = nil,
         relativePath: String? = nil, gitProcess: GitProcess? = nil) throws {
        guard (!paths.isEmpty || (externalID != nil && complete == true)), paths.count.isMultiple(of: 2) else {
            throw Core.Failure(message: "A changeset needs at least one A/B file pair.")
        }
        self.label = label.isEmpty ? "External Changeset" : label
        self.externalID = externalID
        self.complete = complete
        self.gitProcess = gitProcess
        files = stride(from: 0, to: paths.count, by: 2).map {
            FilePair(a: URL(fileURLWithPath: paths[$0]).path, b: URL(fileURLWithPath: paths[$0 + 1]).path,
                     relativePath: paths.count == 2 ? relativePath : nil)
        }
    }

    mutating func append(_ update: Self) throws {
        guard update.externalID == externalID else { return }
        struct Endpoints: Hashable { let a: String; let b: String }
        var endpoints = Set(files.map { Endpoints(a: $0.a, b: $0.b) })
        var relativePaths = Set(files.compactMap(\.relativePath))
        let unseen = update.files.filter {
            if let relative = $0.relativePath { return relativePaths.insert(relative).inserted }
            return endpoints.insert(Endpoints(a: $0.a, b: $0.b)).inserted
        }
        guard complete != true || unseen.isEmpty else {
            throw Core.Failure(message: "This external changeset is complete. Use a new changeset ID.")
        }
        files.append(contentsOf: unseen)
        if update.complete == true { complete = true }
    }

    var status: String {
        let count = "\(files.count) file pairs"
        guard externalID != nil else { return count }
        return count + (complete == true ? " · Complete" : " · Receiving Files")
    }

}

struct ExternalChangesetScreen: View {
    let changeset: ExternalChangeset
    let width: Double
    let palette: ComparisonPalette
    let open: @MainActor @Sendable (WorkspaceContent) -> Void
    let finish: @MainActor @Sendable (String) -> Void
    let reviewActions: InlineReviewActions
    @Environment(\.workspaceTabOptions) private var tabOptions
    @State private var selection: ExternalChangeset.FilePair?
    @State private var preview: WorkspaceContent?
    @State private var loading = false
    @State private var notice: String?
    @State private var treeWidth = 220.0

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceHeading(title: changeset.label, detail: changeset.status, palette: palette) {}
            HStack(spacing: 0) {
                WorkspaceRows(rows: changeset.files, width: treeWidth, palette: palette, rowHeight: 28) { row, available in
                    Button { select(row) } label: {
                        Text(row.name).lineLimit(1).padding(.horizontal, 8)
                            .frame(width: max(0, available - 12), height: 28, alignment: .leading)
                            .background(selection?.id == row.id ? palette.selectedList : palette.canvas)
                    }.buttonStyle(.plain)
                }.frame(width: treeWidth)
                ResizeGrip { treeWidth = min(340, max(140, treeWidth + $0)) }
                SummaryPreview(title: loading ? "Loading File Comparison…" : selection?.name ?? "Select a file",
                               content: preview, width: width - treeWidth - ResizeGrip.thickness, palette: palette, open: open,
                               inline: selection.map { InlineReview(key: $0.id.uuidString, actions: reviewActions) })
            }
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
            if preview == nil, !loading, tabOptions?.wrappedValue.inlineText?.options.staged != nil {
                Button("Discard Staged Choices") { tabOptions?.wrappedValue.inlineText = nil }
                    .padding(8)
            }
        }
        .onAppear {
            if selection == nil {
                let previous = tabOptions?.wrappedValue.inlineText?.key ?? tabOptions?.wrappedValue.inlineImage?.key
                selection = changeset.files.first(where: { $0.id.uuidString == previous }) ?? changeset.files.first
            }
        }
        .onChange(of: changeset.files.first?.id) { if selection == nil { selection = changeset.files.first } }
        .task(id: changeset.complete == true ? nil : changeset.gitProcess) {
            guard changeset.complete != true, let process = changeset.gitProcess, let id = changeset.externalID else { return }
            while process.running {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            if !Task.isCancelled { finish(id) }
        }
        .task(id: selection?.id) {
            guard let selection else { return }
            loading = true
            preview = nil
            defer { if !Task.isCancelled { loading = false } }
            do {
                let content = try await Task.detached(priority: .userInitiated) { try selection.comparison() }.value
                if !Task.isCancelled {
                    if case .image = content {} else { tabOptions?.wrappedValue.inlineImage = nil }
                    preview = content
                    notice = nil
                }
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    private func select(_ pair: ExternalChangeset.FilePair) {
        guard selection?.id != pair.id else { return }
        guard tabOptions?.wrappedValue.inlineText?.options.staged == nil else {
            notice = "Save or reset the staged choices before selecting another file."
            return
        }
        tabOptions?.wrappedValue.inlineText = nil
        tabOptions?.wrappedValue.inlineImage = nil
        selection = pair
    }
}

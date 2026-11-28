import AppKit
import SwiftUI

struct GitSubmoduleRevision: Codable, Sendable {
    let commit: String
    let dirty: Bool
}

struct GitSubmoduleChange: Codable, Sendable {
    let a: GitSubmoduleRevision?
    let b: GitSubmoduleRevision?
    let checkout: String?
}

struct ChangesetFileList: View {
    @Bindable var tab: WorkspaceTab
    let rows: [GitRow]
    let select: (String?) -> Void
    let showHistory: (GitRow) -> Void
    let openSubmodule: (GitSubmoduleChange) -> Void

    @Environment(\.comparisonPalette) private var palette
    @ViewState private var collapsed: Set<String> = []
    @ViewState private var kind: ChangeKind?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .foregroundStyle(Color.comparisonAccent)
                Text("\(rows.count.formatted()) Files via Git").fontWeight(.medium).lineLimit(1)
                Spacer(minLength: 2)
                Menu {
                    Button("Expand All") { collapsed.removeAll() }
                    Button("Collapse All") { collapsed = tree.directories }
                    Divider()
                    Button("All Changes") { kind = nil }
                    ForEach([ChangeKind.modified, .added, .removed], id: \.self) { value in
                        Button(value.title) { kind = value }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal").accessibilityLabel("File List Options")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .font(.system(size: 11))
            .padding(.horizontal, 8).frame(height: 27)
            Divider()
            List(selection: Binding(get: { tab.selection }, set: select)) {
                ForEach(tree.entries(collapse: tab.filter.isEmpty && kind == nil ? collapsed : [])) { entry in
                    if let row = entry.file {
                        fileRow(row, indent: entry.depth)
                            .tag(row.id)
                            .contextMenu {
                                if let submodule = row.submodule {
                                    Button("Open Submodule Changes") { openSubmodule(submodule) }
                                        .disabled(submodule.checkout == nil)
                                }
                                Button("Show File History") { showHistory(row) }
                                Button("Copy Path") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(row.id, forType: .string)
                                }
                            }
                    } else {
                        Button {
                            if !collapsed.insert(entry.id).inserted { collapsed.remove(entry.id) }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: collapsed.contains(entry.id) ? "chevron.right" : "chevron.down")
                                    .font(.system(size: 7, weight: .semibold)).frame(width: 8)
                                Image(systemName: "folder.fill").imageScale(.small)
                                    .foregroundStyle(Color(nsColor: .systemBlue).opacity(0.7))
                                Text(entry.name).lineLimit(1)
                                Spacer(minLength: 1)
                            }
                            .padding(.leading, CGFloat(entry.depth * 10))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(entry.name)
                        .accessibilityValue(collapsed.contains(entry.id) ? "Collapsed" : "Expanded")
                        .disabled(!tab.filter.isEmpty || kind != nil)
                    }
                }
                .listRowSeparator(.hidden)
            }
            .listStyle(.sidebar)
            .environment(\.defaultMinListRowHeight, 20)
            .font(.system(size: 11))
            Divider()
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter File Name", text: $tab.filter).textFieldStyle(.plain)
                ForEach([ChangeKind.modified, .added, .removed], id: \.self) { value in
                    Button {
                        kind = kind == value ? nil : value
                    } label: {
                        Circle().fill(Color(nsColor: palette.color(value)))
                            .frame(width: 7, height: 7)
                            .padding(2)
                            .opacity(kind == nil || kind == value ? 1 : 0.3)
                    }
                    .buttonStyle(.plain).help(value.title)
                    .accessibilityLabel("Filter \(value.title) Files")
                }
            }
            .padding(.horizontal, 8).frame(height: 27)
        }
        .comparisonBar()
    }

    private var tree: ChangesetTree {
        var result = ChangesetTree()
        for row in rows where kind == nil || row.kind == kind {
            if !tab.filter.isEmpty, !row.id.localizedCaseInsensitiveContains(tab.filter),
               row.a?.localizedCaseInsensitiveContains(tab.filter) != true { continue }
            result.add(row, components: row.id.split(separator: "/")[...])
        }
        return result
    }

    private func fileRow(_ row: GitRow, indent: Int) -> some View {
        HStack(spacing: 4) {
            Image(systemName: row.submodule != nil ? "square.stack" : row.renamed ? "arrow.right.doc.on.clipboard" : "doc.text")
                .imageScale(.small).foregroundStyle(.secondary)
            Text(row.id.split(separator: "/").last.map(String.init) ?? row.id)
                .truncationMode(.middle).lineLimit(1)
            Spacer(minLength: 2)
            if row.kind != .same {
                Circle().fill(Color(nsColor: palette.color(row.kind))).frame(width: 5, height: 5)
                    .accessibilityLabel(row.kind.title)
            }
        }
        .padding(.leading, CGFloat(indent * 10 + 12))
        .help(row.submodule != nil ? "Submodule: \(row.id)" : row.renamed ? "Renamed from \(row.a ?? "")" : row.id)
    }
}

private struct ChangesetTree {
    struct Entry: Identifiable {
        let id: String
        let name: String
        let depth: Int
        let file: GitRow?
    }

    var folders: [String: ChangesetTree] = [:]
    var files: [GitRow] = []

    mutating func add(_ file: GitRow, components: ArraySlice<Substring>) {
        guard components.count > 1, let first = components.first else {
            files.append(file)
            return
        }
        folders[String(first), default: ChangesetTree()].add(file, components: components.dropFirst())
    }

    var directories: Set<String> {
        Set(entries().filter { $0.file == nil }.map(\.id))
    }

    func entries(collapse: Set<String> = [], path: String = "", depth: Int = 0) -> [Entry] {
        var entries: [Entry] = []
        for name in folders.keys.sorted() {
            let fullPath = path.isEmpty ? name : path + "/" + name
            entries.append(Entry(id: fullPath, name: name, depth: depth, file: nil))
            if !collapse.contains(fullPath), let folder = folders[name] {
                entries += folder.entries(collapse: collapse, path: fullPath, depth: depth + 1)
            }
        }
        entries += files.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }.map {
            Entry(id: $0.id, name: $0.id, depth: depth, file: $0)
        }
        return entries
    }
}

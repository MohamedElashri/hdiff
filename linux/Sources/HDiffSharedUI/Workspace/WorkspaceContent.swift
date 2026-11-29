import Foundation

enum WorkspaceContent: Sendable {
    case text(DiffDocument)
    case image(ImageDocument)
    case binary(ComparisonResponse, ComparisonPair, FileSnapshot?)
    case folders(FolderSnapshot)
    case git(RepositorySnapshot, String, String)
    case fileHistory(GitFileHistory)
    case pending(PendingComparison)
    case external(ExternalChangeset)
    case merge(MergeSources, MergeDocument)
    case imageMerge(MergeSources, ImageDocument)
    case draft(DetachedMergeDraft)

    var title: String {
        switch self {
        case let .text(document): return document.names.joined(separator: " | ")
        case let .image(document): return document.names.joined(separator: " | ")
        case let .binary(document, _, _): return document.names.joined(separator: " | ")
        case let .folders(snapshot): return snapshot.roots.map(pathName).joined(separator: " | ")
        case let .git(snapshot, _, _): return pathName(snapshot.reference.root)
        case let .fileHistory(history): return "History · \(history.title)"
        case let .pending(batch): return batch.title
        case let .external(changeset): return changeset.label
        case let .merge(sources, _), let .imageMerge(sources, _): return sources.names.joined(separator: " | ")
        case let .draft(draft): return draft.title
        }
    }

    var summary: String {
        switch self {
        case let .text(document):
            return "\(document.rows.count) rows, \(document.changes.count) changes, +\(document.inserted) −\(document.deleted)"
        case let .image(document):
            return "Image: " + document.dimensions.map { "\($0[0]) × \($0[1])" }.joined(separator: " | ")
        case let .binary(document, _, _):
            return document.equal == true ? "Binary inputs are identical" : "Binary inputs differ at byte \(document.firstDifference ?? 0)"
        case let .folders(snapshot):
            return "\(snapshot.rows.count) items, \(snapshot.rows.filter { $0.kind != .same }.count) changes"
        case let .git(snapshot, _, _):
            return "\(snapshot.rows.count) changed files"
        case let .fileHistory(history):
            return "\(history.revisions.count) revisions for \(history.title)"
        case let .pending(batch): return "\(batch.inputs.count) inputs"
        case let .external(changeset): return "\(changeset.files.count) file pairs"
        case .imageMerge: return "Image merge"
        case .draft: return "Recovered merge draft"
        case let .merge(_, document):
            return "\(document.parts.count) conflicts, \(document.unresolved) unresolved"
        }
    }

    static func open(_ a: String, _ b: String) throws -> Self {
        let first = URL(fileURLWithPath: a)
        let second = URL(fileURLWithPath: b)
        if (try first.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true,
           (try second.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true {
            return .folders(try .compare([a, b]))
        }
        return try compare(.inputs(.file(a), .file(b)))
    }

    static func compare(_ pair: ComparisonPair, autoRegisterImages: Bool? = nil) throws -> Self {
        let files = FileSnapshot(pair)
        let response: ComparisonResponse = try Core.call("compare", ["pair": pair, "image_metadata": true])
        switch response.kind {
        case "text": return .text(try response.text(pair, files: files))
        case "image": return .image(try ImageDocument(response, pair: pair, files: files, autoRegister: autoRegisterImages))
        case "binary": return .binary(response, pair, files)
        default: throw Core.Failure(message: "The engine returned an unsupported comparison.")
        }
    }

    static func merge(_ sources: MergeSources) throws -> Self {
        switch try MergeDocument.response(sources) {
        case let .text(document): return .merge(sources, document)
        case .image:
            guard case let .image(document) = try compare(.inputs(sources.a, sources.b)) else {
                throw Core.Failure(message: "Choose two images to merge.")
            }
            return .imageMerge(sources, document)
        }
    }

    static func compareInputs(_ a: SourceInput, _ b: SourceInput) throws -> Self {
        if let left = a.path, let right = b.path { return try .open(left, right) }
        return try .compare(.inputs(a, b))
    }

    var shelfSources: [SourceInput]? {
        switch self {
        case let .text(document): return document.pair.sources
        case let .image(document): return document.pair.sources
        case let .binary(_, pair, _): return pair.sources
        case let .folders(snapshot): return snapshot.roots.map(SourceInput.file)
        case let .pending(batch): return batch.inputs
        default: return nil
        }
    }

}

struct WorkspaceTab: Identifiable, Sendable {
    var id = UUID()
    let content: WorkspaceContent
    let restored: WorkspaceRecord?
    var parent: UUID? = nil
    var restoredShelf: [ShelfItem]? = nil
    var label: String? = nil
    var restoredView: WorkspaceTabOptions? = nil
}

extension WorkspaceTab {
    var textOptions: TextTabOptions? {
        if case let .comparison(_, text, _) = restored { return text }
        return nil
    }

    var imageLayout: ImageLayout? {
        if case let .comparison(_, _, image) = restored { return image }
        return nil
    }

    var mergeRecovery: MergeTabRecovery? {
        if case let .merge(_, recovery) = restored { return recovery }
        return nil
    }

    var imageRecovery: ImageMergeRecovery? {
        if case let .imageMerge(_, recovery) = restored { return recovery }
        return nil
    }
}

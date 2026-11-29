import Foundation
import UniformTypeIdentifiers

struct ImagePreviewKey: Hashable {
    struct File: Hashable {
        let path: String
        let name: String
        let bytes: Int
        let modified: Date
        let inode: UInt64

        init?(_ input: Input) {
            guard let url = input.url,
                  let properties = try? url.resourceValues(forKeys: [.contentTypeKey]),
                  properties.contentType?.conforms(to: .image) == true,
                  let metadata = try? FileManager.default.attributesOfItem(atPath: url.path),
                  metadata[.type] as? FileAttributeType == .typeRegular,
                  let size = metadata[.size] as? NSNumber, let date = metadata[.modificationDate] as? Date,
                  let number = metadata[.systemFileNumber] as? NSNumber else { return nil }
            path = url.path
            name = input.name
            bytes = size.intValue
            modified = date
            inode = number.uint64Value
        }
    }

    let a: File
    let b: File
    let alignment: ImageAlignment

    init?(_ pair: Pair, alignment: ImageAlignment) {
        guard case let .inputs(a, b) = pair, let first = File(a), let second = File(b) else { return nil }
        self.a = first
        self.b = second
        self.alignment = alignment
    }

    static let enabledKey = "hdiff.preloadShelfImages"
    static let maximumBytes = 64 * 1024 * 1024
}

@MainActor
extension Workspace {
    func preloadShelfImages(_ item: WorkspaceTab, comparison: Comparison) {
        item.imagePreload?.cancel()
        guard UserDefaults.standard.bool(forKey: ImagePreviewKey.enabledKey), comparison.kind == .image,
              item.mode == .files, let a = item.a, let b = item.b, item.shelf.count > 2 else {
            item.preloadedImages.removeAll()
            return
        }
        var probes: [(ImagePreviewKey, Pair)] = []
        for (side, input) in [a, b].enumerated() {
            guard let index = item.shelf.firstIndex(of: input) else { continue }
            for adjacent in [index + 1, index - 1] where item.shelf.indices.contains(adjacent) {
                let neighbor = item.shelf[adjacent]
                guard neighbor != a && neighbor != b else { continue }
                let pair = side == 0 ? Pair.inputs(neighbor, b) : Pair.inputs(a, neighbor)
                guard let key = ImagePreviewKey(pair, alignment: item.alignment),
                      key.a.bytes + key.b.bytes <= ImagePreviewKey.maximumBytes,
                      !probes.contains(where: { $0.0 == key }) else { continue }
                probes.append((key, pair))
            }
        }
        let expected = Set(probes.prefix(2).map { $0.0 })
        item.preloadedImages = item.preloadedImages.filter { expected.contains($0.key) }
        let jobs = probes.prefix(2).filter { item.preloadedImages[$0.0] == nil }
        guard !jobs.isEmpty else { return }
        let revision = item.revision
        item.imagePreload = Task(priority: .utility) { [weak item] in
            for (key, pair) in jobs {
                guard !Task.isCancelled, let item, item.revision == revision else { return }
                guard let preview = try? await TextProcessing.compare(pair, ignoreWhitespace: false,
                                                                      alignment: key.alignment, settings: TextProcessing()),
                      preview.kind == .image, item.revision == revision, !Task.isCancelled,
                      UserDefaults.standard.bool(forKey: ImagePreviewKey.enabledKey),
                      ImagePreviewKey(pair, alignment: key.alignment) == key else { continue }
                let memory = item.preloadedImages.values.reduce(0) { bytes, value in
                    bytes + (value.images?.reduce(0) { $0 + $1.count } ?? 0)
                }
                let extra = preview.images?.reduce(0) { $0 + $1.count } ?? 0
                if memory + extra <= ImagePreviewKey.maximumBytes { item.preloadedImages[key] = preview }
            }
        }
    }
}

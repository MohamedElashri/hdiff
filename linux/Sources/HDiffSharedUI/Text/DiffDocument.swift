import Foundation

struct DiffDocument: Sendable {
    let revision = UUID()
    struct Row: Decodable, Sendable {
        enum Kind: String, Codable, Sendable {
            case same = "Same"
            case modified = "Modified"
            case removed = "Removed"
            case added = "Added"
        }

        struct Line: Decodable, Sendable {
            let index: Int
            let text: String
            let emphasis: [ByteRange]

            var hasLineEnding: Bool { text.last?.isNewline == true }

            var displayText: String {
                // Remove one line terminator, preserving spaces and tabs in the diff.
                hasLineEnding ? String(text.dropLast()) : text
            }
        }

        let left: Line?
        let right: Line?
        let kind: Kind
        let change: Int?
    }

    struct ByteRange: Decodable, Equatable, Sendable {
        let start: Int
        let end: Int
    }

    struct Hunk: Decodable, Sendable {
        let row: Int
        let kind: Row.Kind
        let left: ByteRange
        let right: ByteRange

        var lineNumber: Int { (left.start == left.end ? right.start : left.start) + 1 }
    }

    let names: [String]
    let pair: ComparisonPair
    let rows: [Row]
    let changes: [Hunk]
    let inserted: Int
    let deleted: Int
    let textSizes: [Int]
    let textStamps: [String]
    let textPaths: [String?]
    let files: FileSnapshot?

    private struct TextSources: Decodable {
        let names: [String]
        let texts: [String]?
    }

    static func compare(_ pair: ComparisonPair, processing: TextProcessing = .init()) throws -> Self {
        var effectivePair = pair
        if processing.normalizeJSON || !processing.filters.isEmpty {
            let sources: TextSources = try Core.call("text_sources", [
                "pair": pair, "normalize_json": processing.normalizeJSON
            ])
            if let texts = sources.texts, texts.count == 2, sources.names.count == 2 {
                let filtered = try processing.apply(to: texts)
                effectivePair = .inputs(.text(sources.names[0], filtered[0]), .text(sources.names[1], filtered[1]))
            }
        }
        let response: ComparisonResponse = try Core.call("compare", [
            "pair": effectivePair, "ignore_line_edges": processing.ignoreWhitespace
        ])
        return try response.text(pair, files: FileSnapshot(pair))
    }

    static func sample() throws -> Self {
        let header = ["# Release notes", "", "## Changes"]
        let shared = ["", "## Validation", "Run the comparison against the fixture.", ""]
        let old = header + [
            "Use a single scrolling pane.",
            "Keep the previous file format.",
            "Review the previous layout and its scrolling behavior.",
        ] + shared + (1...38).map { "Validation step \($0)" }
        let new = header + [
            "Use one viewport for both sides so the corresponding rows stay together. A long description on this side wraps across several visual lines at a narrow window width, while the shorter line on the left stays at the top of the same row.",
            "Keep the previous file format.",
            "Review the shared comparison layout.",
            "Check Unicode in filenames and text such as café, 日本語 and 🌱.",
        ] + shared + (1...38).map { $0 == 31 ? "Verify synchronized scrolling." : "Validation step \($0)" }
        return try .compare(.inputs(.text("Release Notes A.md", old.joined(separator: "\n") + "\n"),
                                    .text("Release Notes B.md", new.joined(separator: "\n") + "\n")))
    }
}

struct ComparisonResponse: Decodable, Sendable {
    let kind: String
    let names: [String]
    let rows: [DiffDocument.Row]?
    let changes: [DiffDocument.Hunk]?
    let inserted: Int?
    let deleted: Int?
    let textSizes: [Int]?
    let textStamps: [String]?
    let textPaths: [String?]?
    let images: [Data]?
    let extendedRange: [Bool]?
    let hdrPreviews: [Data]?
    let dimensions: [[Int]]?
    let size: [Int]?
    let offsets: [[Int]]?
    let samples: [String]?
    let sizes: [Int]?
    let equal: Bool?
    let firstDifference: Int?

    func text(_ pair: ComparisonPair, files: FileSnapshot? = nil) throws -> DiffDocument {
        guard kind == "text", names.count == 2, let rows, let changes, let inserted, let deleted else {
            throw Core.Failure(message: "Choose two text files.")
        }
        let paths = textPaths ?? []
        return DiffDocument(names: names, pair: pair, rows: rows, changes: changes, inserted: inserted,
                            deleted: deleted, textSizes: textSizes ?? [], textStamps: textStamps ?? [],
                            textPaths: paths, files: files ?? (paths.compactMap { $0 }.isEmpty
                                ? nil : FileSnapshot(paths: paths.compactMap { $0 })))
    }
}

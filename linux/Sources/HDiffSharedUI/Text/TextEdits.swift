import Foundation

struct StagedTextRecovery: Codable, Equatable, Sendable {
    let stamps: [String]
    let choices: [Int: MergeDocument.Choice]
}

struct TextEdits {
    struct Snapshot {
        var choices: [Int: MergeDocument.Choice] = [:]
        var selection: Int?
    }

    private(set) var choices: [Int: MergeDocument.Choice]
    private(set) var undoHistory: [Snapshot] = []
    private(set) var redoHistory: [Snapshot] = []

    init(choices: [Int: MergeDocument.Choice] = [:]) { self.choices = choices }

    mutating func apply(_ next: [Int: MergeDocument.Choice], selection: Int?) {
        guard choices != next else { return }
        undoHistory.append(Snapshot(choices: choices, selection: selection))
        redoHistory.removeAll()
        choices = next
    }

    mutating func step(redo: Bool, selection: Int?) -> Snapshot? {
        let previous = redo ? redoHistory.popLast() : undoHistory.popLast()
        guard let previous else { return nil }
        let current = Snapshot(choices: choices, selection: selection)
        if redo { undoHistory.append(current) } else { redoHistory.append(current) }
        choices = previous.choices
        return previous
    }

    static func save(_ document: DiffDocument, choices: [Int: MergeDocument.Choice]) throws -> Int {
        let paths = document.textPaths
        let writesA = choices.values.contains { $0 != .a }
        let writesB = choices.values.contains { $0 != .b }
        for (side, writesSide) in [writesA, writesB].enumerated() where writesSide && paths.indices.contains(side) {
            if let path = paths[side], WorkspaceStore.isManagedSnapshot(path) {
                throw Core.Failure(message: "Snapshot inputs are read-only. Reset the staged choices and stage edits to the original files.")
            }
        }
        struct Saved: Decodable { let written: Int }
        let picks = choices.map { MergeDocument.Pick(index: $0.key, choice: $0.value) }
        let result: Saved = try Core.call("text_edits", ["pair": document.pair, "stamps": document.textStamps,
            "choices": picks, "ignore_line_edges": false, "save": true])
        return result.written
    }

    func preview(_ rows: [DiffDocument.Row]) -> [DiffDocument.Row] {
        guard !choices.isEmpty else { return rows }
        var result: [DiffDocument.Row] = []
        var lineNumbers = [0, 0]
        func renumber(_ line: DiffDocument.Row.Line?, side: Int, staged: Bool) -> DiffDocument.Row.Line? {
            guard let line else { return nil }
            defer { lineNumbers[side] += 1 }
            return .init(index: lineNumbers[side], text: line.text, emphasis: staged ? [] : line.emphasis)
        }
        var index = 0
        while index < rows.count {
            let row = rows[index]
            guard let change = row.change, let choice = choices[change] else {
                result.append(.init(left: renumber(row.left, side: 0, staged: false),
                                    right: renumber(row.right, side: 1, staged: false), kind: row.kind, change: row.change))
                index += 1
                continue
            }
            let start = index
            repeat { index += 1 } while index < rows.count && rows[index].change == change
            let a = rows[start..<index].compactMap(\.left)
            let b = rows[start..<index].compactMap(\.right)
            let accepted: [DiffDocument.Row.Line] = switch choice {
            case .a: a
            case .b: b
            case .aThenB: a + b
            case .bThenA: b + a
            case .base, .neither: []
            }
            // An accepted deletion needs an anchor for navigation and Reset Choice.
            for offset in 0..<max(1, accepted.count) {
                let line = accepted.indices.contains(offset) ? accepted[offset] : nil
                result.append(.init(left: renumber(line, side: 0, staged: true),
                                    right: renumber(line, side: 1, staged: true), kind: row.kind, change: change))
            }
        }
        return result
    }
}

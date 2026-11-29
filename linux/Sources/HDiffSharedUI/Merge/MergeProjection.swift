import Foundation

struct MergeProjection {
    struct Line: Identifiable {
        let text: String
        let number: Int
        let source: Int
        var id: Int { number * 3 + source }
    }

    struct Band: Identifiable {
        let id: Int
        let conflict: Int?
        let unresolved: Bool
        let tones: [DiffDocument.Row.Kind]
        let columns: [[Line]]

        var height: Int { columns.map(\.count).max() ?? 0 }
    }

    let pages: [[Band]]

    init(regions: [MergeDocument.Region], choices: [Int: MergeDocument.Choice], layout: TextLayout) {
        let pageSize = 64
        var pages: [[Band]] = [[]]
        var used = 0
        var bandID = 0
        var starts = [0, 0, 0]
        for region in regions {
            let choice = region.index.flatMap { choices[$0] }
            let tones = Self.tones(region, choice: choice)
            let contents = [region.a, region.output, region.b]
            var columns = contents.enumerated().map { side, text in
                let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                let visible = text.isEmpty || text.last?.isNewline == true ? lines.dropLast() : lines[...]
                let start = starts[side]
                starts[side] += visible.count
                return visible.enumerated().map { Line(text: String($0.element), number: start + $0.offset + 1, source: side) }
            }

            if layout == .unified {
                let alternatives = region.a == region.b ? columns[0] : columns[0] + columns[2]
                columns = [alternatives, columns[1]]
            }
            let height = columns.map(\.count).max() ?? 0
            var offset = 0
            while offset < height {
                if used == pageSize {
                    pages.append([])
                    used = 0
                }
                let end = min(height, offset + pageSize - used)
                let slice = columns.map { Array($0.dropFirst(offset).prefix(end - offset)) }
                pages[pages.count - 1].append(Band(id: bandID, conflict: region.index,
                                                   unresolved: region.index != nil && choice == nil,
                                                   tones: tones, columns: slice))
                bandID += 1
                used += end - offset
                offset = end
            }
        }
        self.pages = pages
    }

    func page(containing conflict: Int) -> Int? {
        pages.firstIndex { page in page.contains { $0.conflict == conflict } }
    }

    private static func tones(_ region: MergeDocument.Region, choice: MergeDocument.Choice?) -> [DiffDocument.Row.Kind] {
        let values = [region.a, region.output, region.b]
        if region.a == region.b && region.b == region.output { return [.same, .same, .same] }
        if let choice {
            return values.enumerated().map { side, text in
                guard !text.isEmpty else { return .same }
                if side == 1 { return .added }
                let kept = choice == .aThenB || choice == .bThenA || (side == 0 ? choice == .a : choice == .b)
                return kept ? .added : .removed
            }
        }
        return values.enumerated().map { side, text in
            let other = side == 0 ? region.b : region.a
            if side == 1 { return text.isEmpty ? .same : (region.a.isEmpty || region.b.isEmpty ? .added : .modified) }
            if text.isEmpty || text == other { return .same }
            if region.output == text { return other.isEmpty ? .added : .modified }
            return region.output.isEmpty ? .removed : .modified
        }
    }
}

import Foundation

struct WorkspaceTabOrder {
    let ids: [UUID]

    func restore(_ saved: UUID?) -> UUID? {
        // A nil selection represents the Welcome screen.
        saved.flatMap { ids.contains($0) ? $0 : ids.last }
    }

    func afterClosing(_ closed: UUID, at index: Int, selection: UUID?) -> UUID? {
        guard selection == closed else { return selection }
        return ids.isEmpty ? nil : ids[min(index, ids.count - 1)]
    }

    func adjacent(to selected: UUID?, forward: Bool) -> UUID? {
        guard !ids.isEmpty else { return nil }
        guard let selected, let index = ids.firstIndex(of: selected) else {
            return forward ? ids.first : ids.last
        }
        let delta = forward ? 1 : -1
        return ids[(index + delta + ids.count) % ids.count]
    }
}

import SwiftCrossUI

struct TextChangeList: View {
    let changes: [DiffDocument.Hunk]
    let change: Int?
    let staged: Set<Int>
    let width: Double
    let palette: ComparisonPalette
    let select: @MainActor @Sendable (Int) -> Void

    private struct ChangeListEntry: Identifiable {
        let id: Int
        let hunk: DiffDocument.Hunk
    }

    var body: some View {
        HStack(spacing: 0) {
            palette.rule.frame(width: 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("Changes").font(.system(size: 13, weight: .bold))
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                if changes.isEmpty {
                    Text("No Differences")
                        .font(.system(size: 12))
                        .foregroundColor(palette.muted)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                    Spacer(minLength: 0)
                } else {
                    let entries = changes.enumerated().map { ChangeListEntry(id: $0.offset, hunk: $0.element) }
                    WorkspaceRows(rows: entries, width: width - 17, palette: palette, rowHeight: 28,
                                  reveal: change) { entry, _ in
                        changeButton(entry.id, hunk: entry.hunk)
                    }.padding(.horizontal, 8)
                }
            }
            .frame(width: width - 1, alignment: .topLeading)
        }
        .frame(width: width)
        .background(palette.canvas)
    }

    private func changeButton(_ index: Int, hunk: DiffDocument.Hunk) -> some View {
        Button {
            select(index)
        } label: {
            HStack(spacing: 8) {
                Circle().fill(palette.accent(for: hunk.kind)).frame(width: 6, height: 6)
                Text(hunk.kind.rawValue).foregroundColor(palette.text)
                if staged.contains(index) {
                    Text("Staged").font(.system(size: 10)).foregroundColor(palette.muted)
                }
                Spacer(minLength: 0)
                Text(String(hunk.lineNumber))
                    .untruncatedLabel()
                    .foregroundColor(palette.muted)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background {
                RoundedRectangle(cornerRadius: 4)
                    .fill(index == change ? palette.selectedList : Color.clear)
            }
        }
        .buttonStyle(.plain)
        .help("\(hunk.kind.rawValue) at line \(hunk.lineNumber)")
    }
}

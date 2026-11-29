import Foundation
import SwiftCrossUI

extension Workspace {
    @ViewBuilder
    func tabContent(_ tab: WorkspaceTab, width: Double) -> some View {
        switch tab.content {
        case let .text(document):
            let actions = inlineActions(for: tab)
            ComparisonScreen(document: document, active: actions.active,
                             options: tab.textOptions ?? comparisonDefaults.textOptions, shelfItems: shelf(for: tab),
                             compareFromShelf: { a, b in compareShelf(a, b, from: tab.id) },
                             fileHistory: actions.history, saving: actions.saving, didSave: actions.saved,
                             openMerge: actions.merge) { pair, options in
                update(tab.id, .comparison(pair, text: options))
            }
        case let .image(document):
            ImageScreen(document: document, width: width, palette: palette,
                        active: selection == tab.id && !showingTextSettings,
                        watching: selection == tab.id && !showingTextSettings, initialLayout: tab.imageLayout,
                        shelfItems: shelf(for: tab), compareFromShelf: { a, b in compareShelf(a, b, from: tab.id) },
                        fileHistory: { openFileHistory($0, from: tab.id) },
                        onComparison: { pair, layout in update(tab.id, .comparison(pair, image: layout)) })
        case let .binary(document, pair, files):
            BinaryScreen(document: document, pair: pair, files: files, width: width, palette: palette,
                         watching: selection == tab.id && !showingTextSettings, shelfItems: shelf(for: tab),
                         compareFromShelf: { a, b in compareShelf(a, b, from: tab.id) },
                         fileHistory: { openFileHistory($0, from: tab.id) },
                         onComparison: { update(tab.id, .comparison($0)) })
        case let .folders(snapshot):
            FolderScreen(snapshot: snapshot, width: width, palette: palette, active: selection == tab.id && !showingTextSettings,
                         shelfItems: shelf(for: tab), compareFromShelf: { a, b in compareShelf(a, b, from: tab.id) },
                         open: { open($0, from: tab.id) },
                         onWriting: { setSaving($0, for: tab.id) },
                         onRefresh: { update(tab.id, WorkspaceRecord(.folders($0))) })
        case let .git(snapshot, a, b):
            GitScreen(snapshot: snapshot, a: a, b: b, width: width, palette: palette,
                      active: selection == tab.id && !showingTextSettings,
                      textEditRevision: gitTextEdits[snapshot.reference.root, default: 0],
                      reviewActions: inlineActions(for: tab), open: { open($0, from: tab.id) },
                      onRefresh: { update(tab.id, .git($0, a: $1, b: $2)) })
        case let .fileHistory(history):
            GitFileHistoryScreen(history: history, width: width, palette: palette, open: { open($0, from: tab.id) })
        case let .pending(batch):
            PendingComparisonScreen(batch: batch, width: width, palette: palette, shelfItems: shelf(for: tab)) { a, b in
                finishPending(tab, a: a, b: b)
            }
        case let .external(changeset):
            ExternalChangesetScreen(changeset: changeset, width: width, palette: palette, open: { open($0, from: tab.id) },
                                    finish: { id in
                if let url = URL(string: "hdiff://changeset?id=\(id)&done=1") { receiveURL(url) }
            }, reviewActions: inlineActions(for: tab))
        case let .merge(sources, document):
            MergeScreen(sources: sources, document: document, workspaceWidth: width, palette: palette,
                        recovery: tab.mergeRecovery, baseComparison: { base, branch in
                compareShelf(base, branch, from: tab.id)
            }, openMerge: { open(.merge($0, $1), from: tab.id) }, checkpoint: {
                update(tab.id, .merge($0.sources, recovery: $0))
            }, openCommit: { root, commit in openGitCommit(root, commit, from: tab.id) })
        case let .imageMerge(sources, document):
            ImageScreen(document: document, width: width, palette: palette,
                        active: selection == tab.id && !showingTextSettings, mergeSources: sources,
                        recovery: tab.imageRecovery, onKeep: {
                update(tab.id, .imageMerge(sources, recovery: $0))
            }, openCommit: { root, commit in openGitCommit(root, commit, from: tab.id) })
        case let .draft(draft):
            RecoveredDraftScreen(draft: draft, palette: palette) { update(tab.id, .draft($0)) }
        }
    }

    private func openGitCommit(_ root: String, _ commit: String, from parent: UUID?) {
        loadComparison({ try GitCommitLookup.changeset(root, commit) }) { open($0, from: parent) }
    }
}

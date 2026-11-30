import CGtk
import Foundation
import Gtk
@_spi(Backends) import SwiftCrossUI

/// A screen that fills its allocation can answer size probes without laying out its contents.
struct AllocatedGeometry<Content: View>: View {
    private let content: (ViewSize) -> Content

    init(@ViewBuilder _ content: @escaping (ViewSize) -> Content) { self.content = content }

    fileprivate init(screen: @escaping () -> Content) {
        content = { _ in screen() }
    }

    var body: some View { EmptyView() }

    func children<Backend: BaseAppBackend>(backend: Backend, snapshots: [ViewGraphSnapshotter.NodeSnapshot]?,
                                            environment: EnvironmentValues) -> any ViewGraphNodeChildren {
        Children(snapshot: snapshots?.first)
    }

    func asWidget<Backend: BaseAppBackend>(_ children: any ViewGraphNodeChildren, backend: Backend) -> Backend.Widget {
        backend.createContainer()
    }

    func computeLayout<Backend: BaseAppBackend>(_ widget: Backend.Widget, children: any ViewGraphNodeChildren,
                                                 proposedSize: ProposedViewSize, environment: EnvironmentValues,
                                                 backend: Backend) -> ViewLayoutResult {
        ViewLayoutResult(size: proposedSize.replacingUnspecifiedDimensions(by: ViewSize(10, 10)), childResults: [])
    }

    func commit<Backend: BaseAppBackend>(_ widget: Backend.Widget, children: any ViewGraphNodeChildren,
                                          layout: ViewLayoutResult, environment: EnvironmentValues, backend: Backend) {
        let state = children as! Children
        var childEnvironment = environment
        childEnvironment.layoutAlignment = .leading
        childEnvironment.onResize = { [weak state] _ in
            // The content was already measured against this allocation by its own state update.
            _ = state?.node?.commit()
        }
        let view = SizedContent(size: layout.size, content: content)
        let node: AnyViewGraphNode<SizedContent>
        if let mounted = state.node {
            node = mounted
        } else {
            node = AnyViewGraphNode(for: view, backend: backend, snapshot: state.snapshot, environment: childEnvironment)
            state.node = node
            state.snapshot = nil
            backend.insert(node.widget.into(), into: widget, at: 0)
            backend.setPosition(ofChildAt: 0, in: widget, to: .zero)
        }
        _ = node.computeLayout(with: view, proposedSize: ProposedViewSize(layout.size), environment: childEnvironment)
        _ = node.commit()
        backend.setSize(of: widget, to: layout.size.vector)
    }

    private struct SizedContent: View {
        let size: ViewSize
        let content: (ViewSize) -> Content

        // Evaluate the screen inside its own graph node so observable reads are tracked.
        var body: Content { return content(size) }
    }

    private final class Children: ViewGraphNodeChildren {
        var snapshot: ViewGraphSnapshotter.NodeSnapshot?
        var node: AnyViewGraphNode<SizedContent>?

        init(snapshot: ViewGraphSnapshotter.NodeSnapshot?) { self.snapshot = snapshot }
        var widgets: [AnyWidget] { node.map { [$0.widget] } ?? [] }
        var erasedNodes: [ErasedViewGraphNode] { node.map { [ErasedViewGraphNode(wrapping: $0)] } ?? [] }
    }
}

/// Preserves a page's native widgets and view state while it is off screen.
struct WorkspacePage<Page: View>: View {
    let visible: Bool
    private let page: AllocatedGeometry<Page>

    init(visible: Bool, @ViewBuilder page: @escaping () -> Page) {
        self.visible = visible
        self.page = AllocatedGeometry(screen: page)
    }

    var body: some View { EmptyView() }

    func children<Backend: BaseAppBackend>(backend: Backend, snapshots: [ViewGraphSnapshotter.NodeSnapshot]?,
                                            environment: EnvironmentValues) -> any ViewGraphNodeChildren {
        PageNode(snapshot: snapshots?.first)
    }

    func asWidget<Backend: BaseAppBackend>(_ children: any ViewGraphNodeChildren, backend: Backend) -> Backend.Widget {
        backend.createContainer()
    }

    func computeLayout<Backend: BaseAppBackend>(_ widget: Backend.Widget, children: any ViewGraphNodeChildren,
                                                 proposedSize: ProposedViewSize, environment: EnvironmentValues,
                                                 backend: Backend) -> ViewLayoutResult {
        let state = children as! PageNode
        if visible {
            var pageEnvironment = environment
            pageEnvironment.workspaceTasks = state.tasks
            if state.node == nil {
                state.node = AnyViewGraphNode(for: page, backend: backend, snapshot: state.snapshot, environment: pageEnvironment)
                state.snapshot = nil
            }
            return state.node!.computeLayout(with: page, proposedSize: proposedSize, environment: pageEnvironment)
        }
        return ViewLayoutResult(size: .zero, childResults: [], participateInStackLayoutsWhenEmpty: false)
    }

    func commit<Backend: BaseAppBackend>(_ widget: Backend.Widget, children: any ViewGraphNodeChildren,
                                          layout: ViewLayoutResult, environment: EnvironmentValues, backend: Backend) {
        let state = children as! PageNode
        if state.committedVisibility != visible {
            state.committedVisibility = visible
            state.tasks.setVisible(visible)
            if let container = widget as? Gtk.Widget {
                gtk_widget_set_visible(container.widgetPointer, visible ? 1 : 0)
                gtk_widget_set_can_target(container.widgetPointer, visible ? 1 : 0)
            }
        } else if !visible {
            return
        }
        if visible, let node = state.node {
            if !state.inserted {
                backend.insert(node.widget.into(), into: widget, at: 0)
                backend.setPosition(ofChildAt: 0, in: widget, to: .zero)
                state.inserted = true
            }
            _ = node.commit()
        }
        backend.setSize(of: widget, to: layout.size.vector)
    }

    private final class PageNode: ViewGraphNodeChildren {
        var snapshot: ViewGraphSnapshotter.NodeSnapshot?
        var node: AnyViewGraphNode<AllocatedGeometry<Page>>?
        let tasks = WorkspacePageTasks()
        var committedVisibility: Bool?
        var inserted = false

        init(snapshot: ViewGraphSnapshotter.NodeSnapshot?) { self.snapshot = snapshot }
        deinit {
            let tasks = tasks
            Task { @MainActor in tasks.setVisible(false) }
        }
        var widgets: [AnyWidget] { node.map { [$0.widget] } ?? [] }
        var erasedNodes: [ErasedViewGraphNode] { node.map { [ErasedViewGraphNode(wrapping: $0)] } ?? [] }
    }
}

/// A hidden page keeps its view state. Its live jobs can stop without another layout pass.
@MainActor
private final class WorkspacePageTasks {
    private(set) var generation = 0
    private var visible = false
    private var running: [UUID: Task<Void, Never>] = [:]

    func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        if !visible {
            generation &+= 1
            for task in running.values { task.cancel() }
            running.removeAll()
        }
    }

    func run(generation: Int, _ action: @escaping @MainActor @Sendable () async -> Void) async {
        guard visible, generation == self.generation, !Task.isCancelled else { return }
        let id = UUID()
        let task = Task { @MainActor in
            if !Task.isCancelled { await action() }
        }
        running[id] = task
        defer { running.removeValue(forKey: id) }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}

private struct WorkspacePageTasksKey: EnvironmentKey {
    static let defaultValue: WorkspacePageTasks? = nil
}

private extension EnvironmentValues {
    var workspaceTasks: WorkspacePageTasks? {
        get { self[WorkspacePageTasksKey.self] }
        set { self[WorkspacePageTasksKey.self] = newValue }
    }
}

extension View {
    func taskWhilePageVisible<ID: Equatable>(id: ID, _ action: @escaping @MainActor @Sendable () async -> Void) -> some View {
        WorkspacePageTask(content: self, id: id, action: action)
    }
}

private struct WorkspacePageTask<Content: View, ID: Equatable>: View {
    let content: Content
    let id: ID
    let action: @MainActor @Sendable () async -> Void
    @Environment(\.workspaceTasks) private var scope

    private struct TaskID: Equatable {
        let id: ID
        let generation: Int?
    }

    var body: some View {
        let generation = scope?.generation
        return content.task(id: TaskID(id: id, generation: generation)) {
            if let scope, let generation { await scope.run(generation: generation, action) }
            else { await action() }
        }
    }
}

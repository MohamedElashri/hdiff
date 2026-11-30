import Foundation
import Glibc
import GtkBackend
import HDiffGtkSnapshot
import SwiftCrossUI

struct ContextAction {
    let title: String
    var enabled = true
    let run: @MainActor @Sendable () -> Void
}

extension View {
    func accessibleName(_ name: String) -> some View {
        inspect(.afterUpdate) { widget in
            hdiff_accessible_label(UnsafeMutableRawPointer(widget.widgetPointer), name)
        }
    }

    func contextActions(_ actions: [ContextAction]) -> some View {
        contextActions { actions }
    }

    func contextActions(_ actions: @escaping @MainActor @Sendable () -> [ContextAction]) -> some View {
        ContextActionAnchor(content: self, actions: actions)
    }

    func altClick(_ action: @escaping @MainActor @Sendable () -> Bool) -> some View {
        ModifierClickAnchor(content: self, doubleClick: false, action: action)
    }

    func doubleClick(_ action: @escaping @MainActor @Sendable () -> Void) -> some View {
        ModifierClickAnchor(content: self, doubleClick: true) { action(); return true }
    }

    func shelfDrag(enabled: Bool, move: @escaping @MainActor @Sendable (Double, Bool) -> Void) -> some View {
        ShelfDragAnchor(content: self, enabled: enabled, move: move)
    }
}

final class ModifierClickHandler: ObservableObject {
    var action: (@MainActor @Sendable () -> Bool)?

    func attach(to widget: UnsafeMutableRawPointer, doubleClick: Bool) {
        hdiff_modifier_click(widget, doubleClick ? 1 : 0, { data in
            guard let data else { return 0 }
            return MainActor.assumeIsolated {
                Unmanaged<ModifierClickHandler>.fromOpaque(data).takeUnretainedValue().action?() == true ? 1 : 0
            }
        }, Unmanaged.passRetained(self).toOpaque(), { data in
            if let data { Unmanaged<ModifierClickHandler>.fromOpaque(data).release() }
        })
    }
}

private struct ModifierClickAnchor<Content: View>: View {
    let content: Content
    let doubleClick: Bool
    let action: @MainActor @Sendable () -> Bool
    @State private var handler = ModifierClickHandler()

    var body: some View {
        content.inspect(.onCreate) { widget in
            handler.attach(to: UnsafeMutableRawPointer(widget.widgetPointer), doubleClick: doubleClick)
        }.inspect(.beforeUpdate) { _ in handler.action = action }
    }
}

private struct ContextActionAnchor<Content: View>: View {
    let content: Content
    let actions: @MainActor @Sendable () -> [ContextAction]
    @State private var anchor = NativeContextAnchor()

    var body: some View {
        content.inspect(.onCreate) { widget in
            anchor.attach(to: UnsafeMutableRawPointer(widget.widgetPointer))
        }.inspect(.beforeUpdate) { _ in anchor.actions = actions }
    }
}

final class NativeContextAnchor: ObservableObject {
    private var widget: UnsafeMutableRawPointer?
    var actions: (@MainActor @Sendable () -> [ContextAction])?

    func attach(to widget: UnsafeMutableRawPointer) {
        self.widget = widget
        hdiff_context_click(widget, showNativeContext, Unmanaged.passRetained(self).toOpaque(), releaseNativeContext)
    }

    @MainActor
    func show(_ x: Double, _ y: Double) {
        if let widget, let actions { _ = presentContextActions(actions(), on: widget, x: x, y: y) }
    }
}

@MainActor
@discardableResult
func presentContextActions(_ actions: [ContextAction], on widget: UnsafeMutableRawPointer, x: Double, y: Double) -> Bool {
    guard !actions.isEmpty else { return false }
    let labels = actions.map { strdup($0.title) }
    defer { for label in labels { free(label) } }
    guard labels.allSatisfy({ $0 != nil }) else { return false }
    let pointers = labels.map { $0.map { UnsafePointer($0) } }
    let enabled = actions.map { Int32($0.enabled ? 1 : 0) }
    let selection = NativeContextSelection(actions)
    hdiff_context_menu(widget, x, y, pointers, enabled, Int32(actions.count), { index, data in
        guard let data else { return }
        MainActor.assumeIsolated {
            let selection = Unmanaged<NativeContextSelection>.fromOpaque(data).takeUnretainedValue()
            selection.actions[Int(index)].run()
        }
    }, Unmanaged.passRetained(selection).toOpaque(), { data in
        if let data { Unmanaged<NativeContextSelection>.fromOpaque(data).release() }
    })
    return true
}

private final class NativeContextSelection {
    let actions: [ContextAction]
    init(_ actions: [ContextAction]) { self.actions = actions }
}

private struct ShelfDragAnchor<Content: View>: View {
    let content: Content
    let enabled: Bool
    let move: @MainActor @Sendable (Double, Bool) -> Void
    @State private var handler = NativeShelfDrag()

    var body: some View {
        content.inspect(.onCreate) { widget in
            hdiff_shelf_drag(UnsafeMutableRawPointer(widget.widgetPointer), moveNativeShelf,
                             Unmanaged.passRetained(handler).toOpaque(), releaseNativeShelfDrag)
        }.inspect(.beforeUpdate) { _ in handler.move = enabled ? move : nil }
    }
}

private final class NativeShelfDrag: ObservableObject {
    var move: (@MainActor @Sendable (Double, Bool) -> Void)?
}

private let showNativeContext: @convention(c) (Double, Double, UnsafeMutableRawPointer?) -> Void = { x, y, data in
    guard let data else { return }
    MainActor.assumeIsolated { Unmanaged<NativeContextAnchor>.fromOpaque(data).takeUnretainedValue().show(x, y) }
}

private let releaseNativeContext: @convention(c) (UnsafeMutableRawPointer?) -> Void = { data in
    if let data { Unmanaged<NativeContextAnchor>.fromOpaque(data).release() }
}

private let moveNativeShelf: @convention(c) (Double, Int32, UnsafeMutableRawPointer?) -> Void = { distance, outside, data in
    guard let data else { return }
    MainActor.assumeIsolated { Unmanaged<NativeShelfDrag>.fromOpaque(data).takeUnretainedValue().move?(distance, outside != 0) }
}

private let releaseNativeShelfDrag: @convention(c) (UnsafeMutableRawPointer?) -> Void = { data in
    if let data { Unmanaged<NativeShelfDrag>.fromOpaque(data).release() }
}

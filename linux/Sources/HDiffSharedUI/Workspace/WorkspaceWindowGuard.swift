import CGtk
import Foundation
import Gtk
import HDiffGtkSnapshot
import SwiftCrossUI

@MainActor
final class WorkspaceWindowGuard: ObservableObject {
    private var window: UnsafeMutablePointer<GtkWidget>?
    private var intercept: (@MainActor () -> Bool)?
    var keyHandler: (@MainActor (WindowKey) -> Bool)?
    var commandHandler: (@MainActor (WorkspaceMenu.Command) -> Void)?
    var incomingURL: (@MainActor (URL) -> Void)?
    var hasChangeset: (@MainActor (String) -> Bool)?
    var checkpointForRestart: (@MainActor () throws -> Void)?
    var viewCheckpoint: Task<Void, Never>?
    var tabBarFocus: Gtk.Widget?
    var nativeWindow: UnsafeMutablePointer<GtkWindow>? {
        window.map { UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkWindow.self) }
    }

    func clearHandlers() {
        keyHandler = nil
        commandHandler = nil
        incomingURL = nil
        hasChangeset = nil
        checkpointForRestart = nil
        viewCheckpoint?.cancel()
        viewCheckpoint = nil
        intercept = nil
    }

    func attach(_ window: UnsafeMutablePointer<GtkWidget>, keyHandler: @escaping @MainActor (WindowKey) -> Bool,
                intercept: @escaping @MainActor () -> Bool) {
        self.intercept = intercept
        self.keyHandler = keyHandler
        guard self.window != window else { return }
        self.window = window
        g_object_set_data(UnsafeMutableRawPointer(window).assumingMemoryBound(to: GObject.self),
                          "hdiff-workspace-key-handler", Unmanaged.passUnretained(self).toOpaque())
        hdiff_window_on_key(window, { key, modifiers, editing, data in
            guard let data else { return 0 }
            return MainActor.assumeIsolated {
                let state = Unmanaged<WorkspaceWindowGuard>.fromOpaque(data).takeUnretainedValue()
                let event = WindowKey(key: Int32(bitPattern: key), modifiers: modifiers, editing: editing != 0)
                return state.keyHandler?(event) == true ? 1 : 0
            }
        }, Unmanaged.passRetained(self).toOpaque(), { data in
            if let data { Unmanaged<WorkspaceWindowGuard>.fromOpaque(data).release() }
        })
        let focusChanged: @convention(c) (UnsafeMutableRawPointer?, OpaquePointer?, UnsafeMutableRawPointer?) -> Void = { data, _, _ in
            guard let data else { return }
            let window = data.assumingMemoryBound(to: GtkWindow.self)
            guard gtk_window_is_active(window) != 0, gtk_window_get_focus(window) == nil else { return }
            MainActor.assumeIsolated { WorkspaceWindowGuard.keepKeyboardFocus(data) }
        }
        g_signal_connect_data(window, "notify::focus-widget", unsafeBitCast(focusChanged, to: GCallback.self),
                              nil, nil, GConnectFlags(rawValue: 0))
        let callback: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Int32 = { _, data in
            guard let data else { return 0 }
            return MainActor.assumeIsolated {
                let guardState = Unmanaged<WorkspaceWindowGuard>.fromOpaque(data).takeUnretainedValue()
                return guardState.intercept?() == true ? 1 : 0
            }
        }
        g_signal_connect_data(window, "close-request", unsafeBitCast(callback, to: GCallback.self),
                              Unmanaged.passRetained(self).toOpaque(), { data, _ in
            if let data { Unmanaged<WorkspaceWindowGuard>.fromOpaque(data).release() }
        }, GConnectFlags(rawValue: 0))
    }

    func close() {
        if let window { gtk_window_close(UnsafeMutableRawPointer(window).assumingMemoryBound(to: GtkWindow.self)) }
    }

    func keepKeyboardFocus() {
        if let window { Self.keepKeyboardFocus(UnsafeMutableRawPointer(window)) }
    }

    func focusTabBar() {
        guard let anchor = tabBarFocus?.widgetPointer, gtk_widget_get_mapped(anchor) != 0 else { return }
        // Move focus before hiding the currently focused control.
        if gtk_widget_grab_focus(anchor) == 0 { gtk_widget_child_focus(anchor, GTK_DIR_TAB_FORWARD) }
    }

    private static func keepKeyboardFocus(_ window: UnsafeMutableRawPointer) {
        // Wait for GTK to finish hiding the previous focus widget.
        g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, { data in
            guard let data else { return 0 }
            let widget = data.assumingMemoryBound(to: GtkWidget.self)
            let window = data.assumingMemoryBound(to: GtkWindow.self)
            guard gtk_widget_get_mapped(widget) != 0, gtk_window_is_active(window) != 0,
                  gtk_window_get_focus(window).map({ gtk_widget_get_mapped($0) != 0 }) != true else { return 0 }
            gtk_widget_child_focus(widget, GTK_DIR_TAB_FORWARD)
            return 0
        }, g_object_ref(window), { data in if let data { g_object_unref(data) } })
    }
}

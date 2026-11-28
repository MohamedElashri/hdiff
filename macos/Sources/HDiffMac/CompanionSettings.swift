import AppKit
import ServiceManagement
import SwiftUI

struct CompanionSettings: View {
    @ViewState private var status = SMAppService.Status.notRegistered
    @ViewState private var message: String?
    private let identifier = "org.hdiff.companion"

    private var service: SMAppService { .loginItem(identifier: identifier) }
    private var bundle: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/hdiff Companion.app", isDirectory: true)
    }

    var body: some View {
        Section("Menu Bar Companion") {
            Button("Open Companion") {
                Task {
                    do {
                        let configuration = NSWorkspace.OpenConfiguration()
                        configuration.activates = false
                        _ = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
                    } catch {
                        message = error.localizedDescription
                    }
                }
            }
            Toggle("Launch Companion at Login", isOn: Binding(
                get: { status == .enabled || status == .requiresApproval },
                set: setLogin
            ))
            if status == .requiresApproval {
                Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .onAppear { status = service.status }
    }

    private func setLogin(_ enabled: Bool) {
        message = nil
        Task {
            do {
                if enabled { try service.register() }
                else { try await service.unregister() }
            } catch {
                message = error.localizedDescription
            }
            status = service.status
        }
    }
}

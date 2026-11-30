import CGtk
import Foundation
import GtkBackend
import HDiffReleaseSupport
import SwiftCrossUI

@MainActor
final class LinuxUpdates: ObservableObject {
    let installation: LinuxInstallation
    @Published var message = "Check GitHub for the latest stable release."
    @Published private(set) var busy = false
    @Published private(set) var release: GitHubRelease?
    @Published private(set) var downloaded: (file: URL, checksum: String)?
    @Published private(set) var installedExecutable: URL?

    init(installation: LinuxInstallation) {
        self.installation = installation
    }

    func check() async {
        guard !busy, installedExecutable == nil else { return }
        busy = true
        defer { busy = false }
        release = nil
        downloaded = nil
        message = "Checking GitHub for updates…"
        let version = installation.version
        do {
            switch try await Task.detached { try await GitHubRelease.latest(newerThan: version) }.value {
            case .noRelease: message = "There are no published releases yet."
            case .upToDate: message = "You’re running the latest version of hdiff."
            case .available(let available):
                release = available
                message = "hdiff \(available.version) is available."
                if installation.method == .source { message += " " + installation.method.instructions }
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func download() async {
        guard !busy, let release, let format = installation.method.releaseFormat else { return }
        busy = true
        defer { busy = false }
        message = "Downloading and verifying the update…"
        do {
            let downloads = g_get_user_special_dir(G_USER_DIRECTORY_DOWNLOAD)
                .map { URL(fileURLWithPath: String(cString: $0), isDirectory: true) } ??
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
            let asset = try release.asset(for: format)
            let file = try await Task.detached {
                let file = try await asset.save(in: downloads)
                if format == .appImage {
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
                }
                return file
            }.value
            downloaded = (file, asset.checksum)
            message = installation.method.instructions
        } catch {
            message = error.localizedDescription
        }
    }

    func install() async {
        guard !busy, installedExecutable == nil, let downloaded, let version = release?.version else { return }
        busy = true
        defer { busy = false }
        message = "Installing the verified update…"
        let current = installation
        do {
            let executable = try await Task.detached {
                try current.install(downloaded.file, checksum: downloaded.checksum)
                guard let executable = current.updatedExecutable(version: version) else {
                    throw Core.Failure(message: "Couldn’t locate the updated hdiff executable.")
                }
                return executable
            }.value
            installedExecutable = executable
            message = "hdiff \(version) is installed. Restart to use it."
        } catch {
            message = error.localizedDescription
        }
    }

    func detectPackageInstall() {
        guard !busy, installedExecutable == nil, downloaded != nil, let version = release?.version,
              [.deb, .rpm].contains(installation.method),
              let executable = installation.updatedExecutable(version: version) else { return }
        installedExecutable = executable
        message = "hdiff \(version) is installed. Restart to use it."
    }

    func restart() {
        guard let installedExecutable else { return }
        do { try WorkspaceMenu.restart(using: installedExecutable) }
        catch { message = error.localizedDescription }
    }
}

@MainActor
struct LinuxAbout: View {
    @State private var updates: LinuxUpdates
    @AppStorage("linuxDarkAppearance") private var dark = false
    @AppStorage("linuxFollowDesktopAppearance") private var followDesktop = false
    private let workspacePalette: ComparisonPalette?
    private var palette: ComparisonPalette {
        workspacePalette ?? ComparisonPalette(dark: followDesktop ? desktopUsesDarkAppearance() : dark)
    }

    init(updates: LinuxUpdates, palette: ComparisonPalette? = nil) {
        _updates = State(wrappedValue: updates)
        workspacePalette = palette
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        if FileManager.default.fileExists(atPath: updates.installation.icon.path) {
                            Image(updates.installation.icon).resizable().frame(width: 54, height: 54)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("hdiff").font(.system(size: 26, weight: .bold))
                            Text(updates.installation.version.map { "Version \($0)" } ?? "Development build")
                                .font(.system(size: 13, weight: .semibold))
                            Text(updates.installation.method.label).font(.system(size: 12)).foregroundColor(palette.muted)
                        }
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Software Updates").font(.system(size: 14, weight: .semibold))
                        Text(updates.message).foregroundColor(palette.muted)
                        if let release = updates.release {
                            webButton("Release Notes", release.page)
                        }
                        if let package = updates.downloaded, updates.installedExecutable == nil,
                           [.deb, .rpm].contains(updates.installation.method) {
                            DesktopFileButton(title: "Show in Files", path: package.file.path) { updates.message = $0 }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(palette.card)
                    Text(HdiffProject.description)
                    Text("Developed by \(HdiffProject.author)").font(.system(size: 12)).foregroundColor(palette.muted)
                    HStack(spacing: 12) {
                        webButton("GitHub Repository", HdiffProject.repository)
                        webButton("Licence · GPL-3.0-only", HdiffProject.license)
                    }
                }
                .frame(maxWidth: 540, alignment: .leading)
                .padding(16)
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            palette.rule.frame(height: 1)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if updates.release != nil, updates.installation.method.releaseFormat != nil,
                   updates.installedExecutable == nil {
                    Button("Check Again") { Task { await updates.check() } }
                }
                primaryAction
            }
            .disabled(updates.busy)
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(palette.chrome)
        }
        .foregroundColor(palette.text)
        .background(palette.canvas)
        .task(id: updates.downloaded?.file) {
            guard updates.downloaded != nil, [.deb, .rpm].contains(updates.installation.method) else { return }
            while updates.installedExecutable == nil {
                updates.detectPackageInstall()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    @ViewBuilder
    private var primaryAction: some View {
        if updates.installedExecutable != nil {
            primaryButton("Restart hdiff") { updates.restart() }
        } else if let downloaded = updates.downloaded {
            let path = downloaded.file.path
            switch updates.installation.method {
            case .installer: primaryButton("Install Update") { Task { await updates.install() } }
            case .deb, .rpm:
                DesktopFileButton(title: "Open Package", path: path, reveal: false) { updates.message = $0 }
            case .appimage, .portable:
                DesktopFileButton(title: "Show in Files", path: path) { updates.message = $0 }
            case .source: EmptyView()
            }
        } else if updates.release != nil, updates.installation.method.releaseFormat != nil {
            primaryButton("Download Update") { Task { await updates.download() } }
        } else {
            primaryButton("Check for Updates") { Task { await updates.check() } }
        }
    }

    private func primaryButton(_ title: String, action: @escaping @MainActor @Sendable () -> Void) -> some View {
        Button(title, action: action)
            .inspect { gtk_widget_add_css_class($0.widgetPointer, "suggested-action") }
    }

    private func webButton(_ title: String, _ url: URL) -> some View {
        Button(title) {
            Task {
                do { try await Task.detached { try DesktopFiles.openWeb(url) }.value }
                catch { updates.message = error.localizedDescription }
            }
        }
        .buttonStyle(.plain)
    }
}

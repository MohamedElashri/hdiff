import CGtk
import Foundation
import HDiffReleaseSupport
import SwiftCrossUI

@MainActor
struct LinuxAbout: View {
    private let installation = LinuxInstallation.current()
    @State private var message = "Check GitHub for the latest stable release."
    @State private var busy = false
    @State private var release: GitHubRelease?
    @State private var downloaded: (file: URL, checksum: String)?
    @State private var installed = false

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                if FileManager.default.fileExists(atPath: installation.icon.path) {
                    Image(installation.icon).resizable().frame(width: 80, height: 80)
                }
                Text("hdiff").font(.system(size: 30, weight: .bold))
                Text(installation.version.map { "Version \($0)" } ?? "Development build")
                Text(installation.method.label)
                Text(HdiffProject.description).multilineTextAlignment(.center)
            }
            Text("Developed by \(HdiffProject.author)")
            HStack(spacing: 8) {
                webButton("GitHub Repository", HdiffProject.repository)
                webButton("Licence · GPL-3.0-only", HdiffProject.license)
            }
            Divider()
            VStack(spacing: 8) {
                Text("Software Updates").font(.system(size: 16, weight: .semibold))
                Text(message).multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    Button("Check for Updates") { Task { await check() } }
                    if let downloaded {
                        packageActions(downloaded)
                    } else if let release, let format = installation.method.releaseFormat {
                        Button("Download Update") { Task { await download(release, format: format) } }
                    }
                }
                .disabled(busy || installed)
                if let release {
                    webButton("Release Notes", release.page)
                }
            }
        }
        .padding(22)
        .frame(minWidth: 430)
    }

    @ViewBuilder
    private func packageActions(_ package: (file: URL, checksum: String)) -> some View {
        switch installation.method {
        case .installer:
            Button("Install Update") {
                Task { await install(package.file, checksum: package.checksum) }
            }
        case .deb, .rpm:
            DesktopFileButton(title: "Open Package", path: package.file.path, reveal: false) { message = $0 }
            DesktopFileButton(title: "Show in Files", path: package.file.path) { message = $0 }
        case .appimage, .portable:
            DesktopFileButton(title: "Show in Files", path: package.file.path) { message = $0 }
        case .source: EmptyView()
        }
    }

    private func webButton(_ title: String, _ url: URL) -> some View {
        Button(title) {
            Task { @MainActor in
                do {
                    try await Task.detached { try DesktopFiles.openWeb(url) }.value
                } catch {
                    message = error.localizedDescription
                }
            }
        }
    }

    private func check() async {
        guard !busy, !installed else { return }
        busy = true
        defer { busy = false }
        release = nil
        downloaded = nil
        message = "Checking GitHub for updates…"
        do {
            switch try await GitHubRelease.latest(newerThan: installation.version) {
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

    private func download(_ release: GitHubRelease, format: ReleaseFormat) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        message = "Downloading and verifying the update…"
        do {
            let downloads = g_get_user_special_dir(G_USER_DIRECTORY_DOWNLOAD)
                .map { URL(fileURLWithPath: String(cString: $0), isDirectory: true) } ??
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
            let asset = try release.asset(for: format)
            let file = try await asset.save(in: downloads)
            if format == .appImage {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            }
            downloaded = (file, asset.checksum)
            message = installation.method.instructions
        } catch {
            message = error.localizedDescription
        }
    }

    private func install(_ package: URL, checksum: String) async {
        guard !busy, !installed else { return }
        busy = true
        defer { busy = false }
        message = "Installing the verified update…"
        let current = installation
        do {
            try await Task.detached { try current.install(package, checksum: checksum) }.value
            installed = true
            message = "Update installed. Quit and reopen hdiff to use the new version."
        } catch {
            message = error.localizedDescription
        }
    }
}

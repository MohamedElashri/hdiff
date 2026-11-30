import AppKit
import HDiffReleaseSupport
import SwiftUI

@MainActor @Observable
final class MacUpdates {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath()
    var message = "Check GitHub for the latest stable release."
    private(set) var busy = false
    private(set) var release: GitHubRelease?
    private(set) var downloaded: (file: URL, asset: ReleaseDownload)?
    private(set) var installed = false

    var preferredFormat: ReleaseFormat {
        version != nil && MacUpdateInstallation.canInstall(in: bundle) ? .macOSZip : .dmg
    }

    func check() async {
        guard !busy, !installed else { return }
        busy = true
        defer { busy = false }
        release = nil
        downloaded = nil
        message = "Checking GitHub for updates…"
        do {
            switch try await GitHubRelease.latest(newerThan: version) {
            case .noRelease: message = "There are no published releases yet."
            case .upToDate: message = "You’re running the latest version of hdiff."
            case .available(let available):
                release = available
                message = "hdiff \(available.version) is available."
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func download(format: ReleaseFormat) async {
        guard !busy, !installed, let release else { return }
        busy = true
        defer { busy = false }
        message = "Downloading and verifying the update…"
        do {
            let downloads = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true)
            let asset = try release.asset(for: format)
            let file = try await Task.detached { try await asset.save(in: downloads) }.value
            downloaded = (file, asset)
            if format == .dmg {
                let location = (bundle.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
                message = "Disk image verified. Quit hdiff before replacing the app in \(location)."
            } else {
                message = "hdiff \(release.version) is verified and ready to install."
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func install() async {
        guard !busy, !installed, let downloaded, downloaded.asset.format == .macOSZip else { return }
        busy = true
        defer { busy = false }
        message = "Installing the verified update…"
        let bundle = bundle, version = version
        do {
            try await Task.detached {
                try MacUpdateInstallation.install(downloaded.file, asset: downloaded.asset, at: bundle, replacing: version)
            }.value
            installed = true
            message = "hdiff \(downloaded.asset.version) is installed. Restart to use it."
        } catch {
            message = error.localizedDescription
        }
    }
}

@MainActor
struct AboutHDiff: View {
    let updates: MacUpdates
    let restart: @MainActor (URL) throws -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Image(nsImage: NSApplication.shared.applicationIconImage)
                            .resizable().interpolation(.high).frame(width: 54, height: 54)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("hdiff").font(.system(size: 26, weight: .bold))
                            Text(updates.version.map { "Version \($0)" + (updates.build.map { " (\($0))" } ?? "") } ?? "Development build")
                                .foregroundStyle(.secondary)
                        }
                    }
                    GroupBox("Software Updates") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(updates.message)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let release = updates.release {
                                Link("Release Notes", destination: release.page)
                                if !updates.installed, updates.preferredFormat == .macOSZip,
                                   updates.downloaded?.asset.format != .dmg {
                                    Button("Download Disk Image") { Task { await updates.download(format: .dmg) } }
                                        .buttonStyle(.link)
                                        .disabled(updates.busy)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                    }
                    Text(HdiffProject.description)
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Developed by \(HdiffProject.author)").foregroundStyle(.secondary)
                        HStack(spacing: 13) {
                            Link("GitHub Repository", destination: HdiffProject.repository)
                            Link("Licence · GPL-3.0-only", destination: HdiffProject.license)
                        }
                    }
                    .font(.callout)
                }
                .frame(maxWidth: 540, alignment: .leading)
                .padding(18)
                .frame(maxWidth: .infinity)
            }
            Divider()
            HStack(spacing: 9) {
                Spacer(minLength: 0)
                if updates.release != nil, !updates.installed {
                    Button("Check Again") { Task { await updates.check() } }
                }
                primaryAction.buttonStyle(.borderedProminent)
            }
            .disabled(updates.busy)
            .padding(12)
        }
    }

    @ViewBuilder
    private var primaryAction: some View {
        if updates.installed {
            Button("Restart hdiff") {
                do { try restart(updates.bundle) }
                catch { updates.message = error.localizedDescription }
            }
        } else if let downloaded = updates.downloaded {
            if downloaded.asset.format == .macOSZip {
                Button("Install Update") { Task { await updates.install() } }
            } else {
                Button("Open Disk Image") {
                    if !NSWorkspace.shared.open(downloaded.file) { updates.message = "Finder couldn’t open the disk image." }
                }
            }
        } else if updates.release != nil {
            Button("Download Update") { Task { await updates.download(format: updates.preferredFormat) } }
        } else {
            Button("Check for Updates") { Task { await updates.check() } }
        }
    }
}

import AppKit
import HDiffReleaseSupport
import SwiftUI

@MainActor
struct AboutHDiff: View {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    @ViewState private var message = "Check GitHub for the latest stable release."
    @ViewState private var busy = false
    @ViewState private var release: GitHubRelease?
    @ViewState private var downloaded: URL?

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().interpolation(.high).frame(width: 80, height: 80)
                    .accessibilityHidden(true)
                Text("hdiff").font(.largeTitle.bold())
                Text(version.map { "Version \($0)" + (build.map { " (\($0))" } ?? "") } ?? "Development build")
                    .foregroundStyle(.secondary)
                Text(HdiffProject.description).multilineTextAlignment(.center)
            }
            Text("Developed by \(HdiffProject.author)")
            HStack(spacing: 16) {
                Link("GitHub Repository", destination: HdiffProject.repository)
                Link("Licence · GPL-3.0-only", destination: HdiffProject.license)
            }
            GroupBox("Software Updates") {
                VStack(alignment: .leading, spacing: 11) {
                    Text(message)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button("Check for Updates") { Task { await check() } }
                        if let downloaded {
                            Button("Open Disk Image") {
                                if !NSWorkspace.shared.open(downloaded) { message = "Finder couldn’t open the disk image." }
                            }
                        } else if let release {
                            Button("Download Update") { Task { await download(release) } }
                        }
                        Spacer(minLength: 0)
                        if let release { Link("Release Notes", destination: release.page) }
                    }
                    .disabled(busy)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(5)
            }
        }
        .padding(24)
        .frame(width: 455)
    }

    private func check() async {
        guard !busy else { return }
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

    private func download(_ release: GitHubRelease) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        message = "Downloading and verifying the disk image…"
        do {
            let downloads = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true)
            downloaded = try await release.asset(for: .dmg).save(in: downloads)
            let folder = Bundle.main.bundleURL.deletingLastPathComponent().path
            let location = (folder as NSString).abbreviatingWithTildeInPath
            message = "Disk image verified. Quit hdiff before replacing the app in \(location)."
        } catch {
            message = error.localizedDescription
        }
    }
}

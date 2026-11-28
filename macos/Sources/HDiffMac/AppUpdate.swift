import AppKit
import Foundation

struct AppRelease: Decodable, Equatable {
    let version: String
    let build: Int
    let releasePage: URL

    static func available(in data: Data, currentBuild: Int) throws -> Self? {
        let release = try JSONDecoder().decode(Self.self, from: data)
        guard release.build > 0, !release.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              isHTTPS(release.releasePage) else { throw AppUpdateError.invalidRelease }
        return release.build > currentBuild ? release : nil
    }

    static func isHTTPS(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }
}

private enum AppUpdateError: LocalizedError {
    case invalidRelease, unableToCheck

    var errorDescription: String? {
        switch self {
        case .invalidRelease: "The release information is invalid."
        case .unableToCheck: "The update source didn’t return release information."
        }
    }
}

@MainActor
enum AppUpdate {
    static func check(bundle: Bundle = .main) async {
        let alert = NSAlert()
        guard let address = bundle.object(forInfoDictionaryKey: "HDiffUpdateFeedURL") as? String,
              let url = URL(string: address), AppRelease.isHTTPS(url),
              let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let current = Int(build) else {
            alert.messageText = "Update Source Unavailable"
            alert.informativeText = "This build has no configured update source."
            alert.runModal()
            return
        }

        do {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(from: url)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  let endpoint = response.url, AppRelease.isHTTPS(endpoint) else { throw AppUpdateError.unableToCheck }
            if let release = try AppRelease.available(in: data, currentBuild: current) {
                alert.messageText = "hdiff \(release.version) Is Available"
                alert.informativeText = "Open the release page to download this version."
                alert.addButton(withTitle: "Open Release Page")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.releasePage) }
            } else {
                alert.messageText = "hdiff Is Up to Date"
                alert.runModal()
            }
        } catch {
            alert.messageText = "Couldn’t Check for Updates"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}

import Foundation

struct WorkspaceLink {
    let action: String
    let fields: [URLQueryItem]
    let paths: [String]

    init(_ url: URL) throws {
        guard url.scheme == "hdiff", url.user == nil, url.password == nil, let action = url.host,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw Core.Failure(message: "The hdiff link is invalid.")
        }
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        let fields = components.queryItems ?? []
        let paths = fields.filter { $0.name == "path" || $0.name == "file" }.compactMap(\.value)
        guard paths.allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }) else {
            throw Core.Failure(message: "hdiff links must use absolute local paths.")
        }
        self.action = action.lowercased()
        self.fields = fields
        self.paths = paths
    }

    var label: String? {
        value("label").flatMap { $0.isEmpty ? nil : $0 }
    }

    func value(_ key: String) -> String? {
        fields.first { $0.name == key }?.value
    }
}

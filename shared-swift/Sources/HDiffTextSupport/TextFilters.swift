import Foundation

/// Both apps persist the filter definitions themselves. This module owns the
/// built-in rules and their Foundation regular expression semantics.
public enum TextFilters {
    public struct Rule: Sendable {
        public let id: String
        public let name: String
        public let pattern: String
        public let replacement: String
    }

    public static let builtIn = [
        Rule(id: "timestamps", name: "Timestamps",
             pattern: #"\b\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:Z|[+-]\d{2}:?\d{2})?"#,
             replacement: "<timestamp>"),
        Rule(id: "addresses", name: "Hex Addresses", pattern: #"\b0[xX][0-9A-Fa-f]+\b"#,
             replacement: "<address>"),
        Rule(id: "uuids", name: "UUIDs", pattern: #"(?i)\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b"#,
             replacement: "<uuid>"),
    ]

    public static func expression(_ pattern: String) throws -> NSRegularExpression {
        try NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
    }

    public static func apply(_ rules: [(pattern: String, replacement: String)], to texts: [String]) throws -> [String] {
        let compiled = try rules.map { (try expression($0.pattern), $0.replacement) }
        return texts.map { input in
            compiled.reduce(input) { text, rule in
                rule.0.stringByReplacingMatches(
                    in: text, range: NSRange(text.startIndex..., in: text), withTemplate: rule.1
                )
            }
        }
    }
}

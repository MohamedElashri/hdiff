import Foundation
import SwiftCrossUI

struct FolderAppearance: Equatable, Codable {
    static let confirmCopiesKey = "linuxConfirmFolderCopies"
    enum Expansion: String, Codable, CaseIterable, CustomStringConvertible {
        case all = "All", changed = "Changed Only", none = "None"
        var description: String { rawValue }
    }
    var largeRows = false
    var alternateRows = true
    var dates = true
    var expansion = Expansion.all
}

struct FolderIgnoreRule: Codable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var pattern: String
    var enabled = true

    private static let key = "folderIgnoreRules"
    static let defaults = [
        Self(name: "Git metadata", pattern: #"(^|/)\.git(/|$)"#, enabled: false),
        Self(name: "Build directories", pattern: #"(^|/)(target|build|node_modules)(/|$)"#, enabled: false),
        Self(name: "Finder metadata", pattern: #"(^|/)\.DS_Store$"#, enabled: false),
    ]

    static func load() -> [Self] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let rules = try? JSONDecoder().decode([Self].self, from: data) else { return defaults }
        return rules
    }

    static func save(_ rules: [Self]) {
        if let data = try? JSONEncoder().encode(rules) {
            UserDefaults.standard.set(data, forKey: key)
            // Foundation on Linux requires an explicit flush, including before a quick exit.
            UserDefaults.standard.synchronize()
        }
    }
}

struct FolderOptions: View {
    @State private var rules: [FolderIgnoreRule]
    @State private var name = ""
    @State private var pattern = ""
    @State private var editing: UUID?
    @State private var notice: String?
    @State private var quickCompare: Bool
    @State private var threshold: String
    let palette: ComparisonPalette
    let close: @MainActor @Sendable () -> Void
    let apply: @MainActor @Sendable ([FolderIgnoreRule], UInt64?) -> Void

    init(rules: [FolderIgnoreRule], skipAbove: UInt64?, palette: ComparisonPalette,
         close: @escaping @MainActor @Sendable () -> Void,
         apply: @escaping @MainActor @Sendable ([FolderIgnoreRule], UInt64?) -> Void) {
        _rules = State(wrappedValue: rules)
        _quickCompare = State(wrappedValue: skipAbove != nil)
        _threshold = State(wrappedValue: String((skipAbove ?? 524_288_000) / 1_048_576))
        self.palette = palette
        self.close = close
        self.apply = apply
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Ignore Patterns").font(.system(size: 13, weight: .semibold))
            HStack {
                Toggle("Quick Compare", isOn: $quickCompare)
                if quickCompare {
                    Text("Compare size only above")
                    TextField("MiB", text: $threshold).frame(width: 75)
                    Text("MiB")
                }
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rules, id: \.id) { rule in
                        HStack(spacing: 7) {
                            Button(rule.enabled ? "Enabled" : "Disabled") {
                                guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
                                rules[index].enabled.toggle()
                            }
                            Text(rule.name).font(.system(size: 12))
                            Text(rule.pattern).font(comparisonCodeFont).lineLimit(1)
                            Spacer(minLength: 2)
                            Button("Edit") { editing = rule.id; name = rule.name; pattern = rule.pattern; notice = nil }
                            Button("Remove") {
                                rules.removeAll { $0.id == rule.id }
                                if editing == rule.id { clearEditor() }
                            }
                        }
                    }
                }
            }
            .frame(height: Double(min(4, max(1, rules.count)) * 37))
            HStack(spacing: 7) {
                TextField("Pattern name", text: $name).frame(width: 145)
                TextField("Regular expression", text: $pattern).frame(width: 230)
                Button(editing == nil ? "Add Pattern" : "Update Pattern") { savePattern() }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pattern.isEmpty)
                if editing != nil { Button("Cancel Edit") { clearEditor() } }
                Spacer(minLength: 2)
                Button("Cancel", action: close)
                Button("Apply Folder Options") {
                    let size = UInt64(threshold).flatMap { (1...1_000_000).contains($0) ? $0 * 1_048_576 : nil }
                    if quickCompare && size == nil { notice = "Enter a positive file-size threshold in MiB."; return }
                    apply(rules, quickCompare ? size : nil)
                }
                    .disabled(editing != nil || !name.isEmpty || !pattern.isEmpty)
            }
            if let notice { WorkspaceNotice(message: notice, palette: palette) { self.notice = nil } }
        }
        .padding(8)
    }

    private func savePattern() {
        do { _ = try NSRegularExpression(pattern: pattern) }
        catch { notice = "Enter a valid regular expression."; return }
        if let editing, let index = rules.firstIndex(where: { $0.id == editing }) {
            rules[index].name = name
            rules[index].pattern = pattern
        } else {
            rules.append(FolderIgnoreRule(name: name, pattern: pattern))
        }
        clearEditor()
    }

    private func clearEditor() {
        editing = nil
        name = ""
        pattern = ""
        notice = nil
    }
}

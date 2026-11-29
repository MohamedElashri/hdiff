import Foundation

struct MergeGitCommit: Equatable, Sendable {
    let id: String
    let name: String
    let author: String
    let email: String
    let date: Date?
    let subject: String
    let message: String
}

struct MergeGitContext: Equatable, Sendable {
    let repository: URL
    let path: String
    let operation: String
    let left: MergeGitCommit?
    let right: MergeGitCommit?

    var summary: String {
        if let left, let right { return "\(left.name) · \(right.name)" }
        return path
    }

    static func read(output: URL) -> Self? {
        guard let location = try? GitWorkingPath(file: output.path) else { return nil }
        let repository = location.root
        let path = location.relative
        guard let index = LocalGit.run(["ls-files", "--unmerged", "-z", "--", path], in: repository) else { return nil }
        var stages = stageEntries(index)
        guard stages[path]?.isEmpty == false else { return nil }

        let operations = [
            ("REBASE_HEAD", "Conflict During Rebase"),
            ("CHERRY_PICK_HEAD", "Conflict During Cherry-Pick"),
            ("MERGE_HEAD", "Conflict During Merge"),
            ("REVERT_HEAD", "Conflict During Revert"),
        ]
        let active = operations.lazy.compactMap { marker, name in
            revision(marker, in: repository).map { (marker, name, $0) }
        }.first
        let head = revision("HEAD", in: repository)
        let branch = LocalGit.run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: repository)?.withoutFinalNewline

        let incoming: String?
        if let active, active.0 == "REVERT_HEAD" {
            incoming = revision("\(active.2)^", in: repository)
        } else {
            incoming = active?.2
        }
        func verifiedCommit(_ id: String?, stage: Int, preferredName: String?, paths: [String]) -> MergeGitCommit? {
            guard let id, paths.contains(where: { candidate in
                guard let expected = stages[candidate]?[stage] else { return false }
                return revision("\(id):\(candidate)", in: repository) == expected
            }) else { return nil }
            return commit(id, preferredName: preferredName, in: repository)
        }

        var left = verifiedCommit(head, stage: 2, preferredName: branch, paths: [path])
        var right = verifiedCommit(incoming, stage: 3, preferredName: nil, paths: [path])
        if (left == nil || right == nil), let head, let incoming,
           let base = LocalGit.run(["merge-base", head, incoming], in: repository)?.withoutFinalNewline {
            let oldNames = renames(from: base, to: head, in: repository)
            let newNames = renames(from: base, to: incoming, in: repository)
            let names = Set(oldNames.keys).union(newNames.keys)
            if let original = names.filter({ $0 == path || oldNames[$0] == path || newNames[$0] == path }).only,
               let allStages = LocalGit.run(["ls-files", "--unmerged", "-z"], in: repository) {
                stages = stageEntries(allStages)
                left = left ?? verifiedCommit(head, stage: 2, preferredName: branch, paths: [oldNames[original] ?? original, path])
                right = right ?? verifiedCommit(incoming, stage: 3, preferredName: nil, paths: [newNames[original] ?? original, path])
            }
        }
        return Self(repository: repository, path: path, operation: active?.1 ?? "Git Conflict", left: left, right: right)
    }

    private static func stageEntries(_ output: String) -> [String: [Int: String]] {
        var stages: [String: [Int: String]] = [:]
        for record in output.split(separator: "\0") {
            guard let tab = record.firstIndex(of: "\t") else { continue }
            let keys = record[..<tab].split(separator: " ")
            guard keys.count == 3, let stage = Int(keys[2]) else { continue }
            let path = String(record[record.index(after: tab)...])
            stages[path, default: [:]][stage] = String(keys[1])
        }
        return stages
    }

    private static func renames(from base: String, to commit: String, in directory: URL) -> [String: String] {
        guard let output = LocalGit.run(["diff", "--no-ext-diff", "--no-textconv", "--find-renames",
                                "--name-status", "--diff-filter=R", "-z", base, commit, "--"], in: directory)
        else { return [:] }
        var fields = output.split(separator: "\0").makeIterator()
        var names: [String: String] = [:]
        while let status = fields.next(), status.hasPrefix("R"),
              let original = fields.next(), let destination = fields.next() {
            names[String(original)] = String(destination)
        }
        return names
    }

    private static func revision(_ ref: String, in directory: URL) -> String? {
        guard let output = LocalGit.run(["rev-parse", "--verify", "--end-of-options", ref], in: directory)?.withoutFinalNewline,
              output.count == 40 || output.count == 64, output.allSatisfy(\.isHexDigit) else { return nil }
        return output
    }

    private static func commit(_ id: String, preferredName: String?, in directory: URL) -> MergeGitCommit? {
        let format = "%an%x00%ae%x00%aI%x00%s%x00%B"
        guard let output = LocalGit.run(["show", "--no-patch", "--no-show-signature", "--format=format:\(format)", id], in: directory)
        else { return nil }
        let fields = output.split(separator: "\0", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 5 else { return nil }
        let tag = LocalGit.run(["name-rev", "--name-only", "--no-undefined", id], in: directory)?.withoutFinalNewline
        let name = [preferredName, tag].compactMap { $0 }.first { !$0.isEmpty } ?? String(id.prefix(8))
        return MergeGitCommit(id: id, name: name, author: fields[0], email: fields[1],
                              date: ISO8601DateFormatter().date(from: fields[2]), subject: fields[3],
                              message: fields[4].trimmingCharacters(in: .newlines))
    }
}

enum LocalGit {
    static func run(_ arguments: [String], in directory: URL) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "--no-pager", "--literal-pathspecs"] + arguments
        process.standardInput = FileHandle.nullDevice
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    static func root(containing directory: URL) -> URL? {
        struct Root: Decodable { let root: String }
        let result: Root? = try? Core.call("repository_root", ["root": directory.path])
        return result.map { URL(fileURLWithPath: $0.root, isDirectory: true).resolvingSymlinksInPath() }
    }
}

private extension Collection {
    var only: Element? { count == 1 ? first : nil }
}

private extension String {
    var withoutFinalNewline: String {
        hasSuffix("\n") ? String(dropLast()) : self
    }
}

import SwiftCrossUI

struct MergeGitContextBar: View {
    let context: MergeGitContext
    @Binding var details: MergeGitCommit?
    let palette: ComparisonPalette
    let open: @MainActor @Sendable (String, String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            palette.rule.frame(height: 1)
            HStack(spacing: 12) {
                side(context.left, label: "A")
                Spacer(minLength: 8)
                VStack(spacing: 2) {
                    Text(context.operation).font(.system(size: 12, weight: .semibold)).foregroundColor(palette.accent)
                    Text(context.summary).font(.system(size: 11)).foregroundColor(palette.muted).lineLimit(1)
                }
                Spacer(minLength: 8)
                side(context.right, label: "B")
            }.padding(6)
            if let details {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(details.subject).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text([details.author, details.email, details.date?.formatted()].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11)).foregroundColor(palette.muted).lineLimit(1)
                        if details.message != details.subject {
                            Text(details.message).font(.system(size: 12)).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 4)
                    Button("Open Changeset") { open(context.repository.path, details.id) }
                    Button("Close") { self.details = nil }
                }.padding(8).background(palette.card)
            }
        }
    }

    @ViewBuilder
    private func side(_ commit: MergeGitCommit?, label: String) -> some View {
        if let commit {
            Button("\(label) · \(commit.name) · \(commit.id.prefix(8))") {
                details = details == commit ? nil : commit
            }
            .help(commit.subject)
        } else {
            Text("Version \(label)").foregroundColor(palette.muted).font(.system(size: 11))
        }
    }
}

import Darwin
import Foundation
import HDiffIntake

struct Arguments {
    struct File {
        var path: String
        var snapshot: Bool?
    }

    struct Change {
        var path: String?
        var files: [File] = []
    }

    var action = IntakeRequest.Action.diff
    var label: String?
    var wait: Bool?
    var group: String?
    var gitBatch = false
    var base: String?
    var output: String?
    var noStdin = false
    var files: [File] = []
    var entries: [Change] = []
    var relativePath: String?

    init(_ arguments: [String]) throws {
        var arguments = ArraySlice(arguments)
        var positional = false
        func value(_ option: String, allowEmpty: Bool = false) throws -> String {
            guard let value = arguments.popFirst(), allowEmpty || !value.isEmpty else {
                throw IntakeFailure("Missing value for \(option).")
            }
            return value
        }

        while let argument = arguments.popFirst() {
            switch positional ? "" : argument {
            case "--": positional = true
            case "--diff": action = .diff
            case "--merge": action = .merge
            case "--changeset": action = .changeset
            case "--partial-changeset": action = .partialChangeset
            case "--git-difftool":
                gitBatch = true
                action = .partialChangeset
            case "--mark-changeset-as-closed":
                action = .finishChangeset
                group = try value(argument)
            case "--UUID", "--uuid": group = try value(argument)
            case "-w", "--wait": wait = true
            case "-W", "--no-wait": wait = false
            case "-l", "--label": label = try value(argument)
            case "--base":
                let path = try value(argument, allowEmpty: true)
                base = path.isEmpty ? nil : path
            case "--output": output = try value(argument)
            case "--no-stdin": noStdin = true
            case "--filelist": entries.append(Change())
            case "--relative-path":
                let path = try value(argument, allowEmpty: true)
                if entries.isEmpty { relativePath = path }
                else { entries[entries.count - 1].path = path }
            case "-s", "--snapshot", "-S", "--no-snapshot":
                let enabled = argument == "-s" || argument == "--snapshot"
                if entries.isEmpty {
                    guard !files.isEmpty else { throw IntakeFailure("\(argument) must follow a file.") }
                    files[files.count - 1].snapshot = enabled
                } else {
                    let index = entries.count - 1
                    guard !entries[index].files.isEmpty else { throw IntakeFailure("\(argument) must follow a file.") }
                    entries[index].files[entries[index].files.count - 1].snapshot = enabled
                }
            default:
                if !positional, argument.hasPrefix("-"), argument != "-" {
                    throw IntakeFailure("Unknown option \(argument). Use -- before a path that begins with a dash.")
                }
                let file = File(path: argument)
                if entries.isEmpty { files.append(file) }
                else { entries[entries.count - 1].files.append(file) }
            }
        }
    }

    func request(in directory: IntakeDirectory) throws -> IntakeRequest {
        var files = files
        var entries = entries
        var action = action
        var parent: Int32?
        var group = group
        var complete: Bool?
        let waiting = wait ?? (action == .merge)
        let gitFolders = gitBatch && files.count == 2 && files.allSatisfy { file in
            var folder: ObjCBool = false
            return FileManager.default.fileExists(atPath: file.path, isDirectory: &folder) && folder.boolValue
        }
        if gitFolders {
            action = .diff
            files = files.map { File(path: $0.path, snapshot: $0.snapshot ?? true) }
        }
        switch action {
        case .diff, .addToFront:
            if !noStdin, !gitBatch, !files.contains(where: { $0.path == "-" }), Self.stdinHasDataSource {
                files.insert(File(path: "-"), at: 0)
            }
            guard !files.isEmpty, entries.isEmpty else { throw IntakeFailure("Provide at least one comparison input.") }
        case .merge:
            guard files.count == 2, entries.isEmpty, output != nil else {
                throw IntakeFailure("Use --merge [--base BASE] --output OUTPUT A B.")
            }
        case .changeset:
            guard files.isEmpty, !entries.isEmpty, entries.allSatisfy({ $0.files.count == 2 }) else {
                throw IntakeFailure("Use --changeset --filelist [--relative-path PATH] A B for each file pair.")
            }
        case .partialChangeset:
            guard entries.isEmpty, files.count == 2 else {
                throw IntakeFailure("Use --partial-changeset [--UUID UUID] [--relative-path PATH] A B.")
            }
            if group == nil {
                if gitBatch {
                    parent = Self.gitAncestor()
                    group = "git-\(parent ?? getpgrp())"
                } else {
                    parent = getppid()
                    if let parent { group = "process-\(parent)" }
                }
            }
            if gitBatch {
                let env = ProcessInfo.processInfo.environment
                if let position = env["GIT_DIFF_PATH_COUNTER"].flatMap(Int.init),
                   let total = env["GIT_DIFF_PATH_TOTAL"].flatMap(Int.init) {
                    complete = total > 0 && position == total
                }
            }
            entries = [Change(path: relativePath, files: files)]
            files = []
        case .finishChangeset:
            guard group != nil, entries.isEmpty, files.isEmpty else {
                throw IntakeFailure("Use --mark-changeset-as-closed UUID.")
            }
        }

        let stdinCount = (files + entries.flatMap(\.files)).filter { $0.path == "-" }.count
        guard stdinCount <= 1, !noStdin || stdinCount == 0 else {
            throw IntakeFailure("Standard input may be read once and requires stdin to be enabled.")
        }
        let resolved = try files.map { try resolve($0, directory, materializeFileLinks: gitFolders) }
        let resolvedEntries = try entries.map { item in
            IntakeRequest.Entry(path: item.path, files: try item.files.map { try resolve($0, directory) })
        }
        return IntakeRequest(id: directory.id, action: action, label: label, wait: waiting, group: group,
                             parentProcess: parent, files: resolved, entries: resolvedEntries,
                             base: try base.map { try resolve(File(path: $0), directory) },
                             output: output.map { URL(fileURLWithPath: $0).standardizedFileURL.path },
                             groupComplete: complete)
    }

    private static func gitAncestor() -> Int32? {
        var process = getppid()
        var parent: Int32?
        for _ in 0..<12 where process > 1 {
            var details = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(process, PROC_PIDTBSDINFO, 0, &details, size) == size else { break }
            let name = withUnsafeBytes(of: details.pbi_comm) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            if name == "git" || name.hasPrefix("git-difftool") { parent = process }
            let next = Int32(details.pbi_ppid)
            guard next != process else { break }
            process = next
        }
        return parent
    }

    static var stdinHasDataSource: Bool {
        var info = stat()
        guard fstat(STDIN_FILENO, &info) == 0 else { return false }
        let type = info.st_mode & S_IFMT
        return type == S_IFIFO || type == S_IFREG || type == S_IFSOCK
    }

    private func resolve(_ file: File, _ directory: IntakeDirectory, materializeFileLinks: Bool = false) throws -> String {
        let fm = FileManager.default
        if file.path == "-" {
            guard !noStdin else { throw IntakeFailure("Standard input has been disabled.") }
            let destination = directory.url.appendingPathComponent("Standard Input")
            try FileHandle.standardInput.readToEnd()?.write(to: destination, options: .atomic)
            if !fm.fileExists(atPath: destination.path) { try Data().write(to: destination, options: .atomic) }
            return destination.path
        }
        let source = URL(fileURLWithPath: file.path).standardizedFileURL
        if source.path == "/dev/null" { return source.path }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
            throw IntakeFailure("No such file or directory: \(file.path)")
        }
        let temporaryRoot = fm.temporaryDirectory.resolvingSymlinksInPath().path
        let sourcePath = source.resolvingSymlinksInPath().path
        let temporary = [temporaryRoot, "/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp"].contains { root in
            sourcePath.hasPrefix(root.hasSuffix("/") ? root : root + "/")
        }
        guard file.snapshot ?? (temporary && !isDirectory.boolValue) else { return source.path }
        let folder = directory.url.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let destination = folder.appendingPathComponent(source.lastPathComponent, isDirectory: isDirectory.boolValue)
        if materializeFileLinks {
            try copyGitDirectory(from: source, to: destination)
        } else {
            try fm.copyItem(at: source.resolvingSymlinksInPath(), to: destination)
        }
        return destination.path
    }

    private func copyGitDirectory(from source: URL, to destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: false)
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey]
        for item in try manager.contentsOfDirectory(at: source, includingPropertiesForKeys: Array(keys)) {
            let values = try item.resourceValues(forKeys: keys)
            let target = destination.appendingPathComponent(item.lastPathComponent)
            if values.isSymbolicLink == true {
                var bytes = [CChar](repeating: 0, count: Int(PATH_MAX))
                if realpath(item.path, &bytes) != nil {
                    let file = URL(fileURLWithFileSystemRepresentation: bytes, isDirectory: false, relativeTo: nil)
                    if (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                        try manager.copyItem(at: file, to: target)
                        continue
                    }
                }
                try manager.copyItem(at: item, to: target)
            } else if values.isDirectory == true {
                try copyGitDirectory(from: item, to: target)
            } else {
                try manager.copyItem(at: item, to: target)
            }
        }
    }
}

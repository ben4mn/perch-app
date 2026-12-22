#if os(macOS)
import Foundation

/// Syncs a normal Git clone with the system `git`, so it works with your existing setup and credentials.
/// A notebook cloned from GitHub through Perch's sign-in passes a token instead: see `invocation`.
public actor GitCLISync: SyncEngine {
    private let root: URL
    private let vault: Vault
    private let gitPath: String
    private let remote = "origin"
    private let tokenProvider: (@Sendable () async throws -> String)?
    /// The token for the sync under way, fetched once at its start.
    private var token: String?

    public init(root: URL, gitPath: String = "/usr/bin/git", token: (@Sendable () async throws -> String)? = nil) {
        self.root = root
        vault = Vault(root: root)
        self.gitPath = gitPath
        tokenProvider = token
    }

    public func isRepository() -> Bool {
        (try? git(["rev-parse", "--is-inside-work-tree"])) == "true"
    }

    public func sync() async throws -> SyncResult {
        token = try await tokenProvider?()
        defer { token = nil }
        do {
            return try await syncNow()
        } catch let SyncError.failed(message) where tokenProvider != nil && Self.isAuthenticationFailure(message) {
            throw SyncError.authentication
        }
    }

    private func syncNow() async throws -> SyncResult {
        var result = SyncResult()
        guard isRepository() else { throw SyncError.notConfigured }
        guard (try? git(["symbolic-ref", "--short", "HEAD"])) != nil else {
            throw SyncError.failed("The notebook isn't on a branch.")
        }
        let branch = try git(["symbolic-ref", "--short", "HEAD"])
        // A previous interrupted merge must be finished before anything else runs.
        if vault.exists(".git/MERGE_HEAD") {
            result.conflicts = try resolveMerge(date: today())
            try keepEditsOutOfTheTrash()
        }

        let pending = try changedFiles()
        if !pending.isEmpty {
            _ = try git(["add", "-A"])
            _ = try git(["commit", "-m", commitMessage(for: pending)])
            result.pushed = pending.count
        }

        let hasRemote = (try? git(["remote", "get-url", remote])) != nil
        guard hasRemote else { return result }
        _ = try git(["fetch", remote])
        guard (try? git(["rev-parse", "--verify", "\(remote)/\(branch)"])) != nil else {
            _ = try git(["push", "-u", remote, branch])
            return result
        }

        // A brand-new clone has no commits of its own yet, so it just takes the remote's.
        guard (try? git(["rev-parse", "--verify", "HEAD"])) != nil else {
            _ = try git(["checkout", "-B", branch, "\(remote)/\(branch)"])
            result.pulled = Int(try git(["rev-list", "--count", "HEAD"])) ?? 0
            return result
        }

        let behind = Int(try git(["rev-list", "--count", "HEAD..\(remote)/\(branch)"])) ?? 0
        if behind > 0 {
            result.pulled = behind
            do {
                _ = try git(["merge", "--no-edit", "\(remote)/\(branch)"])
            } catch {
                result.conflicts += try resolveMerge(date: today())
            }
            try keepEditsOutOfTheTrash()
        }

        let ahead = Int(try git(["rev-list", "--count", "\(remote)/\(branch)..HEAD"])) ?? 0
        if ahead > 0 { _ = try git(["push", remote, branch]) }
        return result
    }

    /// Each file's created and last edited dates, and the files with changes not committed yet.
    /// Reading the whole history takes a moment, so it is skipped when HEAD is still `knownHead`
    /// (then `dates` is nil and the caller keeps what it has).
    public func fileHistory(knownHead: String?) -> (head: String, dates: [String: FileDates]?, uncommitted: Set<String>)? {
        guard let head = try? git(["rev-parse", "HEAD"]), !head.isEmpty else { return nil }
        var dates: [String: FileDates]?
        if head != knownHead {
            guard let log = try? git(FileHistory.logArguments, trim: false) else { return nil }
            dates = FileHistory.parse(log)
        }
        var uncommitted: Set<String> = []
        if let status = try? git(["-c", "core.quotepath=off", "status", "--porcelain", "-z", "--untracked-files=no"], trim: false) {
            // Entries are "XY path", NUL-separated; a rename's old path follows as its own entry.
            var entries = status.split(separator: "\0", omittingEmptySubsequences: true).makeIterator()
            while let entry = entries.next() {
                guard entry.count > 3 else { continue }
                uncommitted.insert(String(entry.dropFirst(3)))
                if entry.first == "R" || entry.first == "C" { _ = entries.next() }
            }
        }
        return (head, dates, uncommitted)
    }

    /// Git's history for one file, or all files, for the activity view.
    public func log(path: String? = nil, limit: Int = 100) -> [GitLogEntry] {
        var arguments = ["log", "-n", String(limit), "--date=iso-strict", "--format=%H%x1f%an%x1f%ae%x1f%ad%x1f%s"]
        if let path { arguments += ["--", path] }
        guard let output = try? git(arguments), !output.isEmpty else { return [] }
        return output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 5 else { return nil }
            return GitLogEntry(hash: parts[0], author: parts[1], email: parts[2], date: parts[3], subject: parts[4])
        }
    }

    private func resolveMerge(date: String) throws -> [String] {
        let output = try git(["-c", "core.quotepath=off", "diff", "--name-only", "--diff-filter=U", "-z"], trim: false)
        let paths = output.split(separator: "\0").map(String.init)
        let moves = mergeMoves(paths)
        var conflicted: [String] = []
        for path in paths {
            if let move = moves[path] {
                if try follow(move, date: date) { conflicted.append(move.target) }
                continue
            }
            conflicted.append(path)
            if MergePolicy.usesCopy(path) || !vault.exists(path) {
                // Keep the incoming version in place and save this device's version beside it.
                let copy = MergePolicy.conflictCopyPath(path, date: date)
                if let mine = try? git(["show", ":2:\(path)"], trim: false) { try vault.write(mine, to: copy) }
                if (try? git(["checkout", "--theirs", "--", path])) == nil, vault.exists(path) { try vault.delete(path) }
            } else {
                let merged = ConflictBlocks.fromGitMarkers(try vault.read(path))
                try vault.write(merged, to: path)
            }
        }
        _ = try git(["add", "-A"])
        let message = conflicted.isEmpty
            ? "Merge from \(remote), following \(moves.count) moved file(s)"
            : "Merge from \(remote), keeping both versions of \(conflicted.count) file(s)"
        _ = try git(["commit", "--no-edit", "-m", message])
        return conflicted
    }

    // MARK: Moves git's rename detection missed

    /// A file moved on one side of a merge and edited on the other.
    struct MergeMove: Equatable {
        var path: String
        var target: String
        /// True when this device moved it and the remote edited it; false the other way round.
        var movedHere: Bool
    }

    /// Git follows a move by itself when the moved copy is at least half the same as before. Moving a
    /// short note can rewrite its own links, which leaves less than that, and then git stops on "edited
    /// here, deleted there" and the note would end up twice. For each such path this asks git for the
    /// other side's renames at a low threshold, and takes one only when it keeps the name or the folder
    /// (and the format), and isn't a move into the trash: deleted there but edited here keeps the edit.
    private func mergeMoves(_ paths: [String]) -> [String: MergeMove] {
        guard let base = try? git(["merge-base", "HEAD", "MERGE_HEAD"]), !base.isEmpty else { return [:] }
        let unmerged = Set(paths)
        var renames: [String: [String: String]] = [:]
        var result: [String: MergeMove] = [:]
        for path in paths {
            let stages = self.stages(of: path)
            guard stages.contains(1) else { continue }
            let movedHere: Bool
            if stages.contains(2), !stages.contains(3) { movedHere = false } else if stages.contains(3), !stages.contains(2) { movedHere = true } else { continue }
            let side = movedHere ? "HEAD" : "MERGE_HEAD"
            if renames[side] == nil { renames[side] = renamePairs(from: base, to: side) }
            guard let target = renames[side]?[path], !unmerged.contains(target), vault.exists(target),
                  Self.isLikelyMove(path, to: target) else { continue }
            result[path] = MergeMove(path: path, target: target, movedHere: movedHere)
        }
        return result
    }

    /// Whether a rename git found at a low threshold is one to trust: same format, not hidden, and the
    /// same name (moved to another folder) or the same folder (renamed).
    static func isLikelyMove(_ path: String, to target: String) -> Bool {
        guard !HiddenPaths.contains(target), !FolderMarker.isMarker(target) else { return false }
        let old = VaultFile(path: path), new = VaultFile(path: target)
        let oldSuffix = old.name.dropFirst(old.title.count).lowercased()
        let newSuffix = new.name.dropFirst(new.title.count).lowercased()
        return oldSuffix == newSuffix && (old.name == new.name || old.folder == new.folder)
    }

    /// A note deleted to the trash on one Mac and edited on the other: git follows the trashed copy as a
    /// rename, so the merge put the edit in the trash. Right after a merge, this keeps the edit at the
    /// note's own path and puts the trashed copy back as it was deleted, in one more commit, so that
    /// deleted elsewhere but edited here keeps the edit (the iPhone's rule too).
    private func keepEditsOutOfTheTrash() throws {
        guard (try? git(["rev-parse", "-q", "--verify", "HEAD^2"])) != nil,
              let base = try? git(["merge-base", "HEAD^1", "HEAD^2"]), !base.isEmpty else { return }
        var kept: [String] = []
        for (trashing, editing) in [("HEAD^1", "HEAD^2"), ("HEAD^2", "HEAD^1")] {
            for (path, trashed) in renamePairs(from: base, to: trashing, threshold: 50) {
                let parts = trashed.split(separator: "/", maxSplits: 2).map(String.init)
                guard parts.count == 3, parts[0] == HiddenPaths.trash, parts[2] == path, !vault.exists(path),
                      let before = try? git(["rev-parse", "\(base):\(path)"]),
                      let edited = try? git(["rev-parse", "\(editing):\(path)"]), edited != before,
                      let merged = try? vault.readData(trashed), String(data: merged, encoding: .utf8) != nil,
                      let asDeleted = try? git(["show", "\(trashing):\(trashed)"], trim: false) else { continue }
                try vault.writeData(merged, to: path)
                try vault.write(asDeleted, to: trashed)
                kept.append(path)
            }
        }
        guard !kept.isEmpty else { return }
        _ = try git(["add", "-A"])
        _ = try git(["commit", "-m", kept.count == 1
            ? "Keep \(VaultFile(path: kept[0]).name), edited after it was deleted on another device"
            : "Keep \(kept.count) files edited after they were deleted on another device"])
    }

    /// The renames git finds between two commits, old path to new. A low threshold finds moves whose
    /// copy changed a lot; see `mergeMoves` for how those are checked.
    private func renamePairs(from base: String, to side: String, threshold: Int = 10) -> [String: String] {
        guard let output = try? git(["-c", "core.quotepath=off", "diff", "--name-status", "-z", "--find-renames=\(threshold)%", base, side], trim: false) else { return [:] }
        let fields = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var pairs: [String: String] = [:]
        var index = 0
        while index < fields.count {
            let status = fields[index]
            if (status.hasPrefix("R") || status.hasPrefix("C")), index + 2 < fields.count {
                if status.hasPrefix("R") { pairs[fields[index + 1]] = fields[index + 2] }
                index += 3
            } else {
                index += 2
            }
        }
        return pairs
    }

    /// The index stages an unmerged path has: 1 the base, 2 this device's, 3 the remote's.
    private func stages(of path: String) -> Set<Int> {
        guard let output = try? git(["ls-files", "-u", "-z", "--", path], trim: false) else { return [] }
        var stages: Set<Int> = []
        for entry in output.split(separator: "\0") {
            let meta = entry.split(separator: "\t", maxSplits: 1).first ?? ""
            if let stage = meta.split(separator: " ").last.flatMap({ Int($0) }) { stages.insert(stage) }
        }
        return stages
    }

    /// Carries the edit to the moved copy with a three-way merge, and removes the old path. Returns
    /// whether both sides changed the same lines (then the note holds both, as in any conflict).
    private func follow(_ move: MergeMove, date: String) throws -> Bool {
        let base = try git(["show", ":1:\(move.path)"], trim: false)
        let edited = try git(["show", move.movedHere ? ":3:\(move.path)" : ":2:\(move.path)"], trim: false)
        let moved = try vault.read(move.target)
        // Git's markers put this device's lines first; ConflictBlocks reads them that way.
        let (mine, theirs) = move.movedHere ? (moved, edited) : (edited, moved)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("perch-merge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = ["mine", "base", "theirs"].map { folder.appendingPathComponent($0) }
        for (file, text) in zip(files, [mine, base, theirs]) { try Data(text.utf8).write(to: file) }
        let merge = try Self.capture(gitPath: gitPath, Self.invocation(root: nil, arguments: [
            "merge-file", "-p", "-L", "mine", "-L", "base", "-L", "theirs", files[0].path, files[1].path, files[2].path,
        ], token: nil))
        guard merge.status >= 0, merge.status < 128 else { throw SyncError.failed(merge.error) }
        let conflicted = merge.status > 0
        if !conflicted {
            try vault.write(merge.output, to: move.target)
        } else if MergePolicy.usesCopy(move.target) {
            // A board can't hold conflict blocks: the remote's stays in place, this device's goes beside it.
            try vault.write(theirs, to: move.target)
            try vault.write(mine, to: MergePolicy.conflictCopyPath(move.target, date: date))
        } else {
            try vault.write(ConflictBlocks.fromGitMarkers(merge.output), to: move.target)
        }
        if vault.exists(move.path) { try vault.delete(move.path) }
        return conflicted
    }

    private func changedFiles() throws -> [String] {
        let output = try git(["-c", "core.quotepath=off", "status", "--porcelain=v1", "-z", "--untracked-files=all"], trim: false)
        return output.split(separator: "\0").compactMap { entry in
            guard entry.count > 3 else { return nil }
            return String(entry.dropFirst(3))
        }.filter { !$0.hasSuffix(".DS_Store") }
    }

    private func commitMessage(for files: [String]) -> String {
        if files.count == 1 { return "Update \(VaultFile(path: files[0]).name)" }
        return "Update \(files.count) files"
    }

    private func today() -> String { DayMath.string(from: Date()) }

    @discardableResult
    private func git(_ arguments: [String], trim: Bool = true) throws -> String {
        try Self.run(gitPath: gitPath, Self.invocation(root: root, arguments: arguments, token: token), trim: trim)
    }

    /// The arguments and environment for one `git` call. With a token, git gets it for github.com from a
    /// credential helper that reads it from the environment, after clearing any helper set up elsewhere
    /// (the Mac's keychain may hold a different GitHub login). The token is never in the arguments, so it
    /// can't be seen in a process list, and nothing about it is written to the repository's config.
    static func invocation(root: URL?, arguments: [String], token: String?) -> (arguments: [String], environment: [String: String]) {
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_MERGE_AUTOEDIT"] = "no"
        environment["PERCH_GIT_TOKEN"] = nil
        var prefix = root.map { ["-C", $0.path] } ?? []
        if let token {
            environment["PERCH_GIT_TOKEN"] = token
            let helper = #"!f() { test "$1" = get || exit 0; echo username=x-access-token; echo "password=$PERCH_GIT_TOKEN"; }; f"#
            prefix += ["-c", "credential.https://github.com.helper=", "-c", "credential.https://github.com.helper=\(helper)"]
        }
        return (prefix + arguments, environment)
    }

    static func isAuthenticationFailure(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return ["authentication failed", "returned error: 401", "returned error: 403", "invalid username or token", "permission to"]
            .contains { lowered.contains($0) }
    }

    @discardableResult
    private static func run(gitPath: String, _ call: (arguments: [String], environment: [String: String]), trim: Bool = true) throws -> String {
        let result = try capture(gitPath: gitPath, call)
        guard result.status == 0 else { throw SyncError.failed(result.error.isEmpty ? result.output : result.error) }
        return trim ? result.output.trimmingCharacters(in: .whitespacesAndNewlines) : result.output
    }

    /// Runs git and returns its exit status and output, whatever the status.
    private static func capture(gitPath: String, _ call: (arguments: [String], environment: [String: String])) throws -> (status: Int32, output: String, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gitPath)
        process.arguments = call.arguments
        process.environment = call.environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        // Read before waiting, so a large output can't fill the pipe and block.
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
    }

    /// The address a folder's `origin` remote points at, if it is a Git repository with one.
    public static func origin(of folder: URL, gitPath: String = "/usr/bin/git") -> String? {
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) else { return nil }
        return try? run(gitPath: gitPath, invocation(root: folder, arguments: ["remote", "get-url", "origin"], token: nil))
    }

    /// Clones a repository into a folder that doesn't exist yet. With an author, the clone's own config names
    /// them for every commit Perch makes there. A clone that fails leaves no folder behind.
    public static func clone(_ remote: String, to destination: URL, token: String?, author: (name: String, email: String)?,
                             gitPath: String = "/usr/bin/git") async throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else { throw SyncError.failed("\(destination.path) already exists.") }
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await Task.detached {
            do {
                try run(gitPath: gitPath, invocation(root: nil, arguments: ["clone", "--quiet", remote, destination.path], token: token))
                if let author {
                    try run(gitPath: gitPath, invocation(root: destination, arguments: ["config", "user.name", author.name], token: nil))
                    try run(gitPath: gitPath, invocation(root: destination, arguments: ["config", "user.email", author.email], token: nil))
                }
            } catch let SyncError.failed(message) where token != nil && isAuthenticationFailure(message) {
                try? FileManager.default.removeItem(at: destination)
                throw SyncError.authentication
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
        }.value
    }
}

public struct GitLogEntry: Identifiable, Equatable, Sendable {
    public var hash: String
    public var author: String
    public var email: String
    public var date: String
    public var subject: String
    public var id: String { hash }
}
#endif

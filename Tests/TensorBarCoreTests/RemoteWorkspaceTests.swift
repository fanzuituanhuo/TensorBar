import Darwin
import Foundation
import Observation
import os
import Testing
@testable import TensorBarCore

@Suite("Remote workspace protocol")
struct RemoteWorkspaceProtocolTests {
    @Test("Lists one level with project tags from a single request")
    func listsOneLevelWithTags() throws {
        let home = try workspaceTestDirectory()
        defer { removeTree(home) }
        let projects = home.appendingPathComponent("projects")
        try makeDirs(projects, ["Syn-DiffC/.git", "Syn-DiffC/scripts", "plain", "conda-only", "deep/inner"])
        try touch(projects, ["Syn-DiffC/requirements.txt", "Syn-DiffC/train.py", "Syn-DiffC/scripts/train.py",
                             "conda-only/environment.yml", "deep/inner/train.py", "notes.md", ".hidden"])

        let page = try listLocally(path: "~/projects", home: home, options: DirectoryListOptions(probeChildren: true))
        #expect(page.canonicalPath == realPath(projects))
        #expect(page.homePath == realPath(home))
        #expect(page.nextCursor == nil)
        #expect(page.entries.map(\.name).sorted() == ["Syn-DiffC", "conda-only", "deep", "notes.md", "plain"])

        let syn = try #require(page.entries.first { $0.name == "Syn-DiffC" })
        #expect(syn.kind == .directory)
        #expect(syn.tags == [.git, .python, .trainEntry])
        #expect(syn.probeState == .checked)
        #expect(syn.path == realPath(projects) + "/Syn-DiffC")
        #expect(page.entries.first { $0.name == "conda-only" }?.tags == [.conda])
        #expect(page.entries.first { $0.name == "plain" }?.tags == [])
        // Only direct children are probed; grandchildren markers are not reported.
        #expect(page.entries.first { $0.name == "deep" }?.tags == [])
        #expect(page.entries.first { $0.name == "notes.md" }?.probeState == .notProbed)

        let project = try listLocally(path: realPath(projects) + "/Syn-DiffC", home: home)
        #expect(project.tags == [.git, .python, .trainEntry])
        #expect(project.entries.allSatisfy { $0.probeState == .notProbed })
        #expect(!project.entries.contains { $0.name == ".git" })

        let hidden = try listLocally(path: realPath(projects), home: home, options: DirectoryListOptions(includeHidden: true))
        #expect(hidden.entries.contains { $0.name == ".hidden" })
    }

    @Test("Special file names round-trip; unsupported names are counted, not mangled")
    func specialNames() throws {
        let home = try workspaceTestDirectory()
        defer { removeTree(home) }
        let dir = home.appendingPathComponent("names")
        let names = ["with space", "it's", "$HOME;rm -rf x", "-dash.py", "中文目录", "emoji🚀.py", "back\\slash"]
        try makeDirs(dir, [])
        try touch(dir, names)
        try touch(dir, ["bad\nname"])

        let page = try listLocally(path: "~/names", home: home)
        #expect(Set(page.entries.map(\.name)) == Set(names))
        #expect(page.skippedCount == 1)

        // A folder whose name contains quotes and spaces can itself be listed by its returned path.
        try makeDirs(dir, ["it's a dir/child"])
        let quoted = try listLocally(path: realPath(dir) + "/it's a dir", home: home)
        #expect(quoted.entries.map(\.name) == ["child"])
    }

    @Test("Paginates in enumeration order with no duplicates and stops at the last page")
    func paginates() throws {
        let home = try workspaceTestDirectory()
        defer { removeTree(home) }
        let dir = home.appendingPathComponent("big")
        try makeDirs(dir, [])
        try touch(dir, (0..<250).map { "file-\($0)" })

        var seen: [String] = []
        var cursor: DirectoryCursor?
        var pages = 0
        repeat {
            let page = try listLocally(path: "~/big", home: home, cursor: cursor)
            #expect(page.entries.count <= 100)
            seen += page.entries.map(\.name)
            cursor = page.nextCursor
            pages += 1
        } while cursor != nil && pages < 10
        #expect(pages == 3)
        #expect(seen.count == 250)
        #expect(Set(seen).count == 250)
    }

    @Test("Response budget splits pages at whole-entry boundaries")
    func budgetSplitsPages() throws {
        let home = try workspaceTestDirectory()
        defer { removeTree(home) }
        let dir = home.appendingPathComponent("long")
        try makeDirs(dir, [])
        try touch(dir, (0..<60).map { String(format: "%03d-", $0) + String(repeating: "x", count: 200) })

        let first = try listLocally(path: "~/long", home: home, budget: 20_000)
        #expect(first.entries.count > 0)
        #expect(first.entries.count < 60)
        #expect(first.nextCursor != nil)

        var total = first.entries.count
        var cursor = first.nextCursor
        while let next = cursor {
            let page = try listLocally(path: first.canonicalPath, home: home, cursor: next, budget: 20_000)
            total += page.entries.count
            cursor = page.nextCursor
        }
        #expect(total == 60)
    }

    @Test("Directory changes between pages are reported instead of silently skipping entries")
    func detectsChangeBetweenPages() throws {
        let home = try workspaceTestDirectory()
        defer { removeTree(home) }
        let dir = home.appendingPathComponent("churn")
        try makeDirs(dir, [])
        try touch(dir, (0..<150).map { "f\($0)" })

        let first = try listLocally(path: "~/churn", home: home)
        let cursor = try #require(first.nextCursor)
        try touch(dir, ["new-file"])
        #expect(throws: RemoteWorkspaceError.directoryChanged) {
            _ = try listLocally(path: first.canonicalPath, home: home, cursor: cursor)
        }
    }

    @Test("Structured path errors are distinguishable")
    func pathErrors() throws {
        let home = try workspaceTestDirectory()
        defer {
            chmod(home.appendingPathComponent("locked").path, 0o755)
            removeTree(home)
        }
        try makeDirs(home, ["locked"])
        try touch(home, ["file.txt"])
        chmod(home.appendingPathComponent("locked").path, 0o000)

        #expect(throws: RemoteWorkspaceError.pathNotFound("~/missing")) {
            _ = try listLocally(path: "~/missing", home: home)
        }
        #expect(throws: RemoteWorkspaceError.notADirectory("~/file.txt")) {
            _ = try listLocally(path: "~/file.txt", home: home)
        }
        if getuid() != 0 {
            #expect(throws: RemoteWorkspaceError.permissionDenied("~/locked")) {
                _ = try listLocally(path: "~/locked", home: home)
            }
        }
    }

    @Test("Symlinks are listed without being followed, including loops")
    func symlinks() throws {
        let home = try workspaceTestDirectory()
        defer { removeTree(home) }
        let dir = home.appendingPathComponent("links")
        try makeDirs(dir, ["real"])
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("to-real").path, withDestinationPath: "real")
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("loop-a").path, withDestinationPath: "loop-b")
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("loop-b").path, withDestinationPath: "loop-a")

        let page = try listLocally(path: "~/links", home: home, options: DirectoryListOptions(probeChildren: true))
        let toReal = try #require(page.entries.first { $0.name == "to-real" })
        #expect(toReal.kind == .symlink)
        #expect(toReal.pointsToDirectory)
        #expect(toReal.probeState == .notProbed)
        #expect(page.entries.first { $0.name == "loop-a" }?.kind == .symlink)
        #expect(page.entries.first { $0.name == "loop-a" }?.pointsToDirectory == false)

        // Browsing a symlinked root shows its real path.
        let resolved = try listLocally(path: realPath(dir) + "/to-real", home: home)
        #expect(resolved.canonicalPath == realPath(dir) + "/real")
    }

    @Test("Missing python3 is reported as a missing runtime")
    func missingRuntime() throws {
        let home = try workspaceTestDirectory()
        defer { removeTree(home) }
        let command = try SSHWorkspaceReader.buildRemoteCommand(path: "~", cursor: nil, options: DirectoryListOptions())
        let run = runWorkspaceSh("PATH=/nonexistent; export PATH; " + command, home: home.path)
        #expect(throws: RemoteWorkspaceError.runtimeMissing) {
            _ = try SSHWorkspaceReader.interpret(exitCode: run.exitCode, stdout: run.stdout, stderr: run.stderr, requestedPath: "~")
        }
    }

    @Test("Remote command carries the path only as Base64 and runs under tcsh")
    func commandEncoding() throws {
        let hostile = "~/a'b; touch /tmp/tensorbar-pwned $(id)"
        let command = try SSHWorkspaceReader.buildRemoteCommand(path: hostile, cursor: nil, options: DirectoryListOptions())
        #expect(command.hasPrefix("/bin/sh -c '"))
        #expect(!command.contains("touch"))
        #expect(!command.contains("$(id)"))

        guard FileManager.default.isExecutableFile(atPath: "/bin/tcsh") else { return }
        let home = try workspaceTestDirectory()
        defer { removeTree(home) }
        try makeDirs(home, ["proj"])
        let listing = try SSHWorkspaceReader.buildRemoteCommand(path: "~", cursor: nil, options: DirectoryListOptions())
        let run = runWorkspaceTcsh(listing, home: home.path)
        let page = try SSHWorkspaceReader.interpret(exitCode: run.exitCode, stdout: run.stdout, stderr: run.stderr, requestedPath: "~")
        #expect(page.entries.map(\.name) == ["proj"])
    }

    @Test("Only complete framed responses are accepted")
    func framing() throws {
        let begin = SSHWorkspaceReader.beginMarker
        let end = SSHWorkspaceReader.endMarker
        let body = #"{"v":1,"ok":true,"path":"/w","home":"/h","rev":"1:2:3","next":null,"skipped":0,"tags":[],"entries":[{"n":"a","k":"d"}]}"#

        let withBanner = "Welcome to lab!\nLast login: today\n\(begin)\(body)\n\(end)\n"
        let page = try SSHWorkspaceReader.interpret(exitCode: 0, stdout: withBanner, stderr: "", requestedPath: "/w")
        #expect(page.entries.map(\.path) == ["/w/a"])

        let empty = "\(begin)" + #"{"v":1,"ok":true,"path":"/w","rev":"r","next":null,"skipped":0,"tags":[],"entries":[]}"# + "\n\(end)\n"
        #expect(try SSHWorkspaceReader.interpret(exitCode: 0, stdout: empty, stderr: "", requestedPath: "/w").entries.isEmpty)

        #expect(throws: RemoteWorkspaceError.incompleteResponse) {
            _ = try SSHWorkspaceReader.interpret(exitCode: 0, stdout: "\(begin)\(body)\n", stderr: "", requestedPath: "/w")
        }
        #expect(throws: RemoteWorkspaceError.incompleteResponse) {
            _ = try SSHWorkspaceReader.interpret(exitCode: 0, stdout: "", stderr: "", requestedPath: "/w")
        }
        #expect(throws: RemoteWorkspaceError.protocolMismatch(2)) {
            _ = try SSHWorkspaceReader.interpret(exitCode: 0, stdout: "\(begin){\"v\":2}\n\(end)\n", stderr: "", requestedPath: "/w")
        }
        #expect(throws: RemoteWorkspaceError.malformedResponse) {
            _ = try SSHWorkspaceReader.interpret(exitCode: 0, stdout: "\(begin){\"v\":1,\"ok\":\"yes\"}\n\(end)\n", stderr: "", requestedPath: "/w")
        }
        let slashName = body.replacingOccurrences(of: #""n":"a""#, with: #""n":"../a""#)
        #expect(throws: RemoteWorkspaceError.malformedResponse) {
            _ = try SSHWorkspaceReader.interpret(exitCode: 0, stdout: "\(begin)\(slashName)\n\(end)\n", stderr: "", requestedPath: "/w")
        }
        #expect(throws: RemoteWorkspaceError.sshFailed(exitCode: 255, message: "ssh: connect to host lab port 22: Connection refused")) {
            _ = try SSHWorkspaceReader.interpret(
                exitCode: 255, stdout: "",
                stderr: "ssh: connect to host lab port 22: Connection refused\nmore", requestedPath: "/w"
            )
        }
        #expect(throws: RemoteWorkspaceError.sshFailed(exitCode: 1, message: "")) {
            _ = try SSHWorkspaceReader.interpret(exitCode: 1, stdout: "\(begin)\(body)\n\(end)\n", stderr: "", requestedPath: "/w")
        }
        let failure = "\(begin)" + #"{"v":1,"ok":false,"error":"permission_denied","detail":""}"# + "\n\(end)\n"
        #expect(throws: RemoteWorkspaceError.permissionDenied("/w")) {
            _ = try SSHWorkspaceReader.interpret(exitCode: 0, stdout: failure, stderr: "", requestedPath: "/w")
        }
    }

    @Test("SSH timeout is surfaced as a timeout")
    func timeout() async throws {
        let dir = try workspaceTestDirectory()
        defer { removeTree(dir) }
        let fakeSSH = dir.appendingPathComponent("ssh")
        try "#!/bin/sh\nsleep 5\n".write(to: fakeSSH, atomically: true, encoding: .utf8)
        chmod(fakeSSH.path, 0o755)
        let reader = SSHWorkspaceReader(sshExecutablePath: fakeSSH.path, commandTimeoutSeconds: 1)
        await #expect(throws: RemoteWorkspaceError.timedOut(seconds: 1)) {
            _ = try await reader.listDirectory(on: ServerConfig(name: "lab", sshHost: "lab"), path: "~", cursor: nil)
        }
        await #expect(throws: RemoteWorkspaceError.invalidHost) {
            _ = try await reader.listDirectory(on: ServerConfig(name: "bad", sshHost: "lab; id"), path: "~", cursor: nil)
        }
        await #expect(throws: RemoteWorkspaceError.invalidPath("不支持 ~其他用户 形式")) {
            _ = try await reader.listDirectory(on: ServerConfig(name: "lab", sshHost: "lab"), path: "~root", cursor: nil)
        }
    }
}

/// Opt-in: `TENSORBAR_LIVE_SSH_HOST=nct4090 swift test --filter LiveWorkspace`.
@Suite("Live workspace (opt-in)")
struct LiveWorkspaceTests {
    @Test("Lists the remote home directory over real SSH", .enabled(if: ProcessInfo.processInfo.environment["TENSORBAR_LIVE_SSH_HOST"] != nil))
    func listsRemoteHome() async throws {
        let host = try #require(ProcessInfo.processInfo.environment["TENSORBAR_LIVE_SSH_HOST"])
        let reader = SSHWorkspaceReader()
        let server = ServerConfig(name: host, sshHost: host)
        let started = Date()
        let page = try await reader.listDirectory(on: server, path: "~", cursor: nil, options: DirectoryListOptions(probeChildren: true))
        let elapsed = Date().timeIntervalSince(started)
        #expect(page.canonicalPath.hasPrefix("/"))
        #expect(page.homePath == page.canonicalPath)
        print("LIVE home=\(page.canonicalPath) entries=\(page.entries.count) next=\(page.nextCursor != nil) skipped=\(page.skippedCount) elapsed=\(String(format: "%.2f", elapsed))s")
        for entry in page.entries.prefix(15) {
            print("LIVE  \(entry.kind.rawValue) \(entry.name) \(entry.tags.map(\.label)) \(entry.probeState.rawValue)")
        }
        await #expect(throws: RemoteWorkspaceError.pathNotFound("~/tensorbar-definitely-missing")) {
            _ = try await reader.listDirectory(on: server, path: "~/tensorbar-definitely-missing", cursor: nil)
        }
    }
}

@Suite("Remote paths and project commands")
struct RemotePathTests {
    @Test("Accepts home-relative and absolute paths only")
    func validation() {
        #expect((try? RemotePath.validateInput("~").get()) == "~")
        #expect((try? RemotePath.validateInput(" ~/projects ").get()) == "~/projects")
        #expect((try? RemotePath.validateInput("/data/exp").get()) == "/data/exp")
        #expect((try? RemotePath.validateInput("").get()) == nil)
        #expect((try? RemotePath.validateInput("~alice/x").get()) == nil)
        #expect((try? RemotePath.validateInput("projects").get()) == nil)
        #expect((try? RemotePath.validateInput("/a\nb").get()) == nil)
        #expect((try? RemotePath.validateInput("/a\u{0}b").get()) == nil)
    }

    @Test("Containment compares whole path components")
    func containment() {
        #expect(RemotePath.isSameOrDescendant("/work/a/b", of: "/work/a"))
        #expect(RemotePath.isSameOrDescendant("/work/a", of: "/work/a/"))
        #expect(!RemotePath.isSameOrDescendant("/work/a2", of: "/work/a"))
        #expect(!RemotePath.isSameOrDescendant("/work", of: "/work/a"))
        #expect(RemotePath.isSameOrDescendant("/anything", of: "/"))
        #expect(RemotePath.relative("/work/a/scripts/train.py", to: "/work/a") == "scripts/train.py")
        #expect(RemotePath.relative("/work/a2/x", to: "/work/a") == nil)
        #expect(RemotePath.parent(of: "/work/a") == "/work")
        #expect(RemotePath.parent(of: "/work") == "/")
        #expect(RemotePath.display("/home/u/projects", home: "/home/u") == "~/projects")
        #expect(RemotePath.display("/home/u", home: "/home/u") == "~")
        #expect(RemotePath.display("/home/u2", home: "/home/u") == "/home/u2")
    }

    @Test("Script commands quote the relative path so names are never shell syntax")
    func pythonCommands() {
        let root = "/work/Syn-DiffC"
        #expect(ProjectCommandBuilder.pythonCommand(scriptPath: root + "/scripts/train.py", projectRoot: root)
            == "python -u './scripts/train.py'")
        #expect(ProjectCommandBuilder.pythonCommand(scriptPath: root + "/my exp.py", projectRoot: root)
            == "python -u './my exp.py'")
        #expect(ProjectCommandBuilder.pythonCommand(scriptPath: root + "/it's.py", projectRoot: root)
            == "python -u './it'\\''s.py'")
        #expect(ProjectCommandBuilder.pythonCommand(scriptPath: root + "/$x;rm.py", projectRoot: root)
            == "python -u './$x;rm.py'")
        #expect(ProjectCommandBuilder.pythonCommand(scriptPath: root + "/-flag.py", projectRoot: root)
            == "python -u './-flag.py'")
        #expect(ProjectCommandBuilder.pythonCommand(scriptPath: "/work/Syn-DiffC2/train.py", projectRoot: root) == nil)
        #expect(ProjectCommandBuilder.pythonCommand(scriptPath: root, projectRoot: root) == nil)
    }

    @Test("Quoted script command runs the intended file through the shell")
    func quotedCommandExecutes() throws {
        let dir = try workspaceTestDirectory()
        defer { removeTree(dir) }
        let name = "it's $HOME; echo pwned.sh"
        try "printf 'ran:%s\\n' \"$1\"\n".write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        let command = try #require(ProjectCommandBuilder.pythonCommand(scriptPath: realPath(dir) + "/" + name, projectRoot: realPath(dir)))
        let shellCommand = command.replacingOccurrences(of: "python -u ", with: "sh ") + " ok"
        let run = runWorkspaceSh(shellCommand, home: dir.path, cwd: dir.path)
        #expect(run.stdout == "ran:ok\n")
    }
}

// MARK: - ProjectStore

private final class FakeWorkspaceReader: RemoteWorkspaceReader, @unchecked Sendable {
    struct Call: Equatable {
        let host: String
        let path: String
        let offset: Int?
        let probe: Bool
    }

    private let lock = NSLock()
    private var trees: [String: [String: [DirectoryEntry]]] = [:]
    private var delays: [String: Duration] = [:]
    private var failures: [String: RemoteWorkspaceError] = [:]
    private var revisions: [String: String] = [:]
    private var calls: [Call] = []
    private var active = 0
    private(set) var maxActive = 0
    var pageSize = 100

    func setDirectory(host: String, path: String, names: [(String, DirectoryEntryKind)], tags: [String: [ProjectTag]] = [:]) {
        lock.lock()
        defer { lock.unlock() }
        trees[host, default: [:]][path] = names.map { name, kind in
            DirectoryEntry(name: name, parentPath: path, kind: kind, tags: tags[name] ?? [], probeState: kind == .directory ? .checked : .notProbed)
        }
    }

    func setDelay(host: String, path: String, _ delay: Duration?) {
        lock.lock()
        delays[host + "|" + path] = delay
        lock.unlock()
    }

    func setFailure(host: String, path: String, _ error: RemoteWorkspaceError?) {
        lock.lock()
        failures[host + "|" + path] = error
        lock.unlock()
    }

    func setRevision(host: String, path: String, _ revision: String) {
        lock.lock()
        revisions[host + "|" + path] = revision
        lock.unlock()
    }

    var recordedCalls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func listDirectory(on server: ServerConfig, path: String, cursor: DirectoryCursor?, options: DirectoryListOptions) async throws -> DirectoryPage {
        let host = server.sshHost
        let resolved = path == "~" ? "/home/u" : (path.hasPrefix("~/") ? "/home/u/" + path.dropFirst(2) : path)
        let delay = lock.withLock {
            calls.append(Call(host: host, path: resolved, offset: cursor?.offset, probe: options.probeChildren))
            active += 1
            maxActive = max(maxActive, active)
            return delays[host + "|" + resolved]
        }
        defer { lock.withLock { active -= 1 } }
        if let delay {
            try await Task.sleep(for: delay)
        } else {
            await Task.yield()
        }
        let (failure, entries, revision, size) = lock.withLock {
            (failures[host + "|" + resolved], trees[host]?[resolved], revisions[host + "|" + resolved] ?? "r1", pageSize)
        }
        if let failure { throw failure }
        guard let entries else { throw RemoteWorkspaceError.pathNotFound(path) }
        if let cursor, cursor.revision != revision { throw RemoteWorkspaceError.directoryChanged }
        let start = cursor?.offset ?? 0
        let slice = Array(entries.dropFirst(start).prefix(size))
        let end = start + slice.count
        return DirectoryPage(
            canonicalPath: String(resolved),
            homePath: "/home/u",
            entries: slice,
            nextCursor: end < entries.count ? DirectoryCursor(offset: end, revision: revision) : nil,
            revision: revision
        )
    }
}

@MainActor
@Suite("ProjectStore")
struct ProjectStoreTests {
    private func makeDefaults() -> UserDefaults {
        let suite = "tensorbar.tests.projects.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func seededReader() -> FakeWorkspaceReader {
        let reader = FakeWorkspaceReader()
        for host in ["lab-a", "lab-b"] {
            reader.setDirectory(host: host, path: "/home/u", names: [("projects", .directory), ("\(host).txt", .file)])
            reader.setDirectory(
                host: host, path: "/home/u/projects",
                names: [("Syn-DiffC", .directory), ("other", .directory)],
                tags: ["Syn-DiffC": [.git, .python, .trainEntry]]
            )
            reader.setDirectory(
                host: host, path: "/home/u/projects/Syn-DiffC",
                names: [("scripts", .directory), ("train.py", .file), ("README.md", .file)]
            )
            reader.setDirectory(host: host, path: "/home/u/projects/Syn-DiffC/scripts", names: [("train.py", .file), ("eval.py", .file)])
            reader.setDirectory(host: host, path: "/home/u/projects/other", names: [("x.py", .file)])
        }
        return reader
    }

    private let serverA = ServerConfig(name: "A", sshHost: "lab-a")
    private let serverB = ServerConfig(name: "B", sshHost: "lab-b")

    @Test("Activating before hosts are copied reports an error and recovers after sync")
    func activateBeforeReconcileSurfacesError() async throws {
        let store = ProjectStore(reader: seededReader(), userDefaults: makeDefaults())
        store.activate(serverID: serverA.id)
        #expect(store.activeServer == nil)
        #expect(store.activationError != nil)
        #expect(store.treeRootPath == nil)

        store.retryActivation(servers: [serverA])
        #expect(store.activationError == nil)
        #expect(store.activeServerID == serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
    }

    @Test("First visit shows home; an accepted root and favorites survive a restart")
    func persistsRootAndFavorites() async throws {
        let defaults = makeDefaults()
        let reader = seededReader()
        let store = ProjectStore(reader: reader, userDefaults: defaults)
        store.reconcile(servers: [serverA, serverB])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
        #expect(store.rows().contains { $0.id == "/home/u/projects" })

        #expect(await store.changeRoot(to: "~/projects") == nil)
        #expect(store.treeRootPath == "/home/u/projects")
        #expect(reader.recordedCalls.last?.probe == true)
        store.toggleFavorite("/home/u/projects/Syn-DiffC")
        store.toggleFavorite("/home/u/projects/Syn-DiffC")
        store.addFavorite("/home/u/projects/Syn-DiffC")
        store.addFavorite("/home/u/projects/Syn-DiffC")
        #expect(store.favorites.map(\.path) == ["/home/u/projects/Syn-DiffC"])

        let restarted = ProjectStore(reader: reader, userDefaults: defaults)
        restarted.reconcile(servers: [serverA, serverB])
        #expect(restarted.lastServerID == serverA.id)
        restarted.activate(serverID: serverA.id)
        try await waitUntil { restarted.treeRootPath == "/home/u/projects" }
        #expect(restarted.favorites.map(\.path) == ["/home/u/projects/Syn-DiffC"])

        // Another host keeps independent preferences.
        restarted.activate(serverID: serverB.id)
        try await waitUntil { restarted.treeRootPath == "/home/u" }
        #expect(restarted.favorites.isEmpty)
    }

    @Test("A failed root change keeps the current tree")
    func failedRootChangeKeepsTree() async throws {
        let store = ProjectStore(reader: seededReader(), userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
        #expect(await store.changeRoot(to: "~/nope") == .pathNotFound("~/nope"))
        #expect(await store.changeRoot(to: "relative/path") != nil)
        #expect(store.treeRootPath == "/home/u")
        #expect(store.savedRootPath == nil)
    }

    @Test("A slow response from the previous host never lands on the new host")
    func switchingHostsDropsStaleResponses() async throws {
        let reader = seededReader()
        reader.setDelay(host: "lab-a", path: "/home/u", .milliseconds(300))
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA, serverB])
        store.activate(serverID: serverA.id)
        try await Task.sleep(for: .milliseconds(30))
        store.activate(serverID: serverB.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
        try await Task.sleep(for: .milliseconds(400))
        #expect(store.activeServerID == serverB.id)
        #expect(store.rows().contains { $0.id == "/home/u/lab-b.txt" })
        #expect(!store.rows().contains { $0.id == "/home/u/lab-a.txt" })
    }

    @Test("A refresh supersedes an older in-flight listing")
    func refreshSupersedesOldResponse() async throws {
        let reader = seededReader()
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }

        reader.setDelay(host: "lab-a", path: "/home/u/projects", .milliseconds(300))
        store.expand("/home/u/projects")
        try await Task.sleep(for: .milliseconds(30))
        reader.setDelay(host: "lab-a", path: "/home/u/projects", nil)
        reader.setDirectory(host: "lab-a", path: "/home/u/projects", names: [("fresh", .directory)])
        store.refresh()
        try await waitUntil { store.node(for: "/home/u/projects")?.entries.map(\.name) == ["fresh"] }
        try await Task.sleep(for: .milliseconds(400))
        #expect(store.node(for: "/home/u/projects")?.entries.map(\.name) == ["fresh"])
    }

    @Test("Expanding reuses the 30 s cache; collapse cancels; refresh failure keeps stale rows")
    func cacheAndCollapse() async throws {
        let reader = seededReader()
        var now = Date(timeIntervalSince1970: 1_000_000)
        let clock = LockedClock(now)
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults(), clock: { clock.now })
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }

        store.expand("/home/u/projects")
        try await waitUntil { store.node(for: "/home/u/projects")?.hasLoaded == true }
        let callsAfterFirst = reader.recordedCalls.count
        store.collapse("/home/u/projects")
        store.expand("/home/u/projects")
        try await Task.sleep(for: .milliseconds(50))
        #expect(reader.recordedCalls.count == callsAfterFirst)

        now = now.addingTimeInterval(31)
        clock.now = now
        store.collapse("/home/u/projects")
        store.expand("/home/u/projects")
        try await waitUntil { reader.recordedCalls.count == callsAfterFirst + 1 }

        reader.setDelay(host: "lab-a", path: "/home/u/projects/other", .milliseconds(500))
        store.expand("/home/u/projects/other")
        try await Task.sleep(for: .milliseconds(30))
        store.collapse("/home/u/projects")
        try await Task.sleep(for: .milliseconds(30))
        #expect(store.node(for: "/home/u/projects/other")?.isLoading == false)

        reader.setFailure(host: "lab-a", path: "/home/u/projects", .timedOut(seconds: 10))
        store.reload("/home/u/projects")
        try await waitUntil { store.node(for: "/home/u/projects")?.error != nil }
        #expect(store.node(for: "/home/u/projects")?.isStale == true)
        #expect(store.node(for: "/home/u/projects")?.entries.isEmpty == false)
    }

    @Test("At most two listings run per host")
    func concurrencyLimit() async throws {
        let reader = seededReader()
        for path in ["/home/u/projects", "/home/u/projects/Syn-DiffC", "/home/u/projects/other", "/home/u/projects/Syn-DiffC/scripts"] {
            reader.setDelay(host: "lab-a", path: path, .milliseconds(80))
        }
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
        for path in ["/home/u/projects", "/home/u/projects/Syn-DiffC", "/home/u/projects/other", "/home/u/projects/Syn-DiffC/scripts"] {
            store.expand(path)
            store.expand(path)
        }
        try await waitUntil(timeout: 3) { store.node(for: "/home/u/projects/Syn-DiffC/scripts")?.hasLoaded == true }
        #expect(reader.maxActive <= 2)
        #expect(reader.recordedCalls.filter { $0.path == "/home/u/projects/other" }.count == 1)
    }

    @Test("Load more appends pages; a changed directory asks for refresh")
    func loadMore() async throws {
        let reader = seededReader()
        reader.pageSize = 2
        reader.setDirectory(host: "lab-a", path: "/home/u/big", names: (0..<5).map { ("f\($0)", .file) })
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
        #expect(await store.changeRoot(to: "~/big") == nil)
        #expect(store.rows().last?.content == .loadMore(isLoading: false))
        store.loadMore("/home/u/big")
        try await waitUntil { store.node(for: "/home/u/big")?.entries.count == 4 }
        reader.setRevision(host: "lab-a", path: "/home/u/big", "r2")
        store.loadMore("/home/u/big")
        try await waitUntil { store.node(for: "/home/u/big")?.error == .directoryChanged }
        #expect(store.node(for: "/home/u/big")?.nextCursor == nil)
    }

    @Test("Search keeps ancestors of loaded matches")
    func searchKeepsAncestors() async throws {
        let store = ProjectStore(reader: seededReader(), userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
        store.expand("/home/u/projects")
        store.expand("/home/u/projects/Syn-DiffC")
        store.expand("/home/u/projects/Syn-DiffC/scripts")
        try await waitUntil { store.node(for: "/home/u/projects/Syn-DiffC/scripts")?.hasLoaded == true }
        store.collapse("/home/u/projects/Syn-DiffC/scripts")

        let ids = store.rows(filter: "eval").map(\.id)
        #expect(ids == ["/home/u/projects", "/home/u/projects/Syn-DiffC", "/home/u/projects/Syn-DiffC/scripts", "/home/u/projects/Syn-DiffC/scripts/eval.py"])
        #expect(store.rows(filter: "nothing-matches").isEmpty)
    }

    @Test("Project root, nested script and outside files produce the right run draft")
    func runDraft() async throws {
        let store = ProjectStore(reader: seededReader(), userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
        let project = "/home/u/projects/Syn-DiffC"
        store.openProject(project)
        try await waitUntil { store.node(for: project)?.hasLoaded == true }
        #expect(store.projectTrainEntryPath == project + "/train.py")
        #expect(store.makeRunDraft() == ProjectRunDraft(serverID: serverA.id, workingDirectory: project, command: ""))

        store.expand(project + "/scripts")
        store.select(path: project + "/scripts/train.py", kind: .file)
        #expect(store.projectRoot == project)
        #expect(store.makeRunDraft()?.command == "python -u './scripts/train.py'")
        #expect(store.makeRunDraft()?.workingDirectory == project)

        store.select(path: "/home/u/projects/other/x.py", kind: .file)
        #expect(store.selectionIsOutsideProject)
        #expect(store.selectedScriptPath == nil)
        #expect(store.makeRunDraft()?.command == "")

        store.activate(serverID: serverA.id)
        #expect(store.projectRoot == project)
    }

    @Test("Favorites outside the browse root become a temporary root; broken favorites are flagged")
    func favoritesOutsideRoot() async throws {
        let reader = seededReader()
        reader.setDirectory(host: "lab-a", path: "/data/exp", names: [("run.py", .file)])
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
        #expect(await store.changeRoot(to: "~/projects") == nil)

        store.addFavorite("/data/exp")
        store.openFavorite(FavoriteProject(path: "/data/exp"))
        try await waitUntil { store.treeRootPath == "/data/exp" }
        #expect(store.temporaryRootPath == "/data/exp")
        #expect(store.projectRoot == "/data/exp")
        store.returnToBrowseRoot()
        try await waitUntil { store.treeRootPath == "/home/u/projects" }
        #expect(store.savedRootPath == "/home/u/projects")

        store.addFavorite("/data/gone")
        store.openFavorite(FavoriteProject(path: "/data/gone"))
        try await waitUntil { store.invalidFavoritePaths.contains("/data/gone") }
        #expect(await store.updateFavoritePath(from: "/data/gone", to: "/data/exp") == nil)
        #expect(store.favorites.map(\.path) == ["/data/exp"])
        store.removeFavorite("/data/exp")
        #expect(store.favorites.isEmpty)
    }

    @Test("Changing the SSH target isolates preferences; deleting the host clears them")
    func hostLifecycle() async throws {
        let defaults = makeDefaults()
        let store = ProjectStore(reader: seededReader(), userDefaults: defaults)
        store.reconcile(servers: [serverA, serverB])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
        #expect(await store.changeRoot(to: "~/projects") == nil)
        store.addFavorite("/home/u/projects/Syn-DiffC")
        store.openProject("/home/u/projects/Syn-DiffC")

        var renamed = serverA
        renamed.name = "Renamed"
        store.reconcile(servers: [renamed, serverB])
        #expect(store.projectRoot == "/home/u/projects/Syn-DiffC")
        #expect(store.favorites.count == 1)

        var moved = renamed
        moved.port = 2222
        store.reconcile(servers: [moved, serverB])
        #expect(store.projectRoot == nil)
        #expect(store.favorites.isEmpty)
        try await waitUntil { store.treeRootPath == "/home/u" }

        store.reconcile(servers: [renamed, serverB])
        try await waitUntil { store.treeRootPath == "/home/u/projects" }
        #expect(store.favorites.count == 1)

        store.reconcile(servers: [serverB])
        #expect(store.activeServerID == nil)
        let reopened = ProjectStore(reader: seededReader(), userDefaults: defaults)
        reopened.reconcile(servers: [serverA, serverB])
        reopened.activate(serverID: serverA.id)
        try await waitUntil { reopened.treeRootPath == "/home/u" }
        #expect(reopened.favorites.isEmpty)
    }

    @Test("Unreadable saved data is preserved until the user resets it")
    func unreadablePreferences() async throws {
        let defaults = makeDefaults()
        let garbage = Data("not json".utf8)
        defaults.set(garbage, forKey: ProjectStore.storageKey)
        let store = ProjectStore(reader: seededReader(), userDefaults: defaults)
        #expect(store.hasUnreadablePreferences)
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
        store.addFavorite("/home/u/projects")
        #expect(defaults.data(forKey: ProjectStore.storageKey) == garbage)

        store.resetPreferences()
        #expect(!store.hasUnreadablePreferences)
        store.addFavorite("/home/u/projects")
        #expect(defaults.data(forKey: ProjectStore.storageKey) != garbage)
    }

    @Test("Project jobs match the exact working directory")
    func projectJobs() {
        let suite = "tensorbar.tests.projectjobs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = GPUStore(userDefaults: defaults, sshHostsProvider: { [] }, sshPortResolver: { _ in 22 })
        let server = ServerConfig(name: "lab", sshHost: "lab")
        let other = UUID()
        let now = Date()
        store.seedDemoJobs([
            RemoteJobRecord(serverID: server.id, name: "a", workingDirectory: "/w/proj", command: "x", logPath: "l", startedAt: now.addingTimeInterval(-10)),
            RemoteJobRecord(serverID: server.id, name: "b", workingDirectory: "/w/proj/", command: "x", logPath: "l", startedAt: now),
            RemoteJobRecord(serverID: server.id, name: "c", workingDirectory: "/w/proj2", command: "x", logPath: "l"),
            RemoteJobRecord(serverID: server.id, name: "d", workingDirectory: "~/proj", command: "x", logPath: "l"),
            RemoteJobRecord(serverID: other, name: "e", workingDirectory: "/w/proj", command: "x", logPath: "l")
        ])
        #expect(store.jobs(for: server.id, workingDirectory: "/w/proj").map(\.name) == ["b", "a"])
        #expect(store.jobs(for: server.id, workingDirectory: "").isEmpty)
    }

    @Test("Demo reader serves the sample project without SSH")
    func demoReader() async throws {
        let store = ProjectStore(reader: DemoWorkspaceReader(latency: .milliseconds(1)), userDefaults: makeDefaults())
        let lab = ServerConfig(name: "lab-4090-01", sshHost: "lab-4090-01")
        store.reconcile(servers: [lab])
        store.activate(serverID: lab.id)
        try await waitUntil { store.treeRootPath == DemoWorkspaceReader.home }
        #expect(await store.changeRoot(to: "~/projects") == nil)
        let syn = try #require(store.node(for: DemoWorkspaceReader.home + "/projects")?.entries.first { $0.name == "Syn-DiffC" })
        #expect(syn.tags == [.git, .python, .conda, .trainEntry])
    }

    @Test("Stale resetRootToHome from a previous host never clears the new host's saved root")
    func resetRootToHomeIgnoresHostSwitchRace() async throws {
        let reader = seededReader()
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA, serverB])

        // Configure a custom saved root on server B.
        store.activate(serverID: serverB.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
        #expect(await store.changeRoot(to: "~/projects") == nil)
        #expect(store.savedRootPath == "/home/u/projects")

        // Switch to server A and start a slow resetRootToHome.
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
        reader.setDelay(host: "lab-a", path: "/home/u", .milliseconds(200))
        let resetTask = Task { await store.resetRootToHome() }

        // Before server A finishes, switch back to server B.
        try await Task.sleep(for: .milliseconds(30))
        store.activate(serverID: serverB.id)
        try await waitUntil { store.treeRootPath == "/home/u/projects" }

        // Wait for server A's stale reset to finish and verify server B's saved root is intact.
        let error = await resetTask.value
        #expect(error == nil)
        #expect(store.activeServerID == serverB.id)
        #expect(store.savedRootPath == "/home/u/projects")
    }

    @Test("Favorite mutations trigger Observation updates")
    func favoritesTriggerObservation() async throws {
        let store = ProjectStore(reader: seededReader(), userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }

        let observedChange = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.favorites
        } onChange: {
            observedChange.withLock { $0 = true }
        }
        store.addFavorite("/home/u/projects/Syn-DiffC")
        #expect(observedChange.withLock { $0 })
        #expect(store.favorites.map(\.path) == ["/home/u/projects/Syn-DiffC"])
    }

    @Test("Changing browse root outside the active project clears projectRoot")
    func changeRootClearsOutsideProjectRoot() async throws {
        let store = ProjectStore(reader: seededReader(), userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }

        #expect(await store.changeRoot(to: "~/projects") == nil)
        store.openProject("/home/u/projects/Syn-DiffC")
        #expect(store.projectRoot == "/home/u/projects/Syn-DiffC")

        // Switching to a sibling folder outside Syn-DiffC clears projectRoot.
        #expect(await store.changeRoot(to: "~/projects/other") == nil)
        #expect(store.projectRoot == nil)

        // Switching to an ancestor of the active project preserves projectRoot.
        store.openProject("/home/u/projects/other")
        #expect(await store.changeRoot(to: "~/projects") == nil)
        #expect(store.projectRoot == "/home/u/projects/other")
    }

    @Test("Returning from an external favorite clears the external projectRoot")
    func returnToBrowseRootClearsExternalProject() async throws {
        let reader = seededReader()
        reader.setDirectory(host: "lab-a", path: "/data/exp", names: [("train.py", .file)])
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }
        #expect(await store.changeRoot(to: "~/projects") == nil)

        store.addFavorite("/data/exp")
        store.openFavorite(FavoriteProject(path: "/data/exp"))
        try await waitUntil { store.treeRootPath == "/data/exp" }
        #expect(store.projectRoot == "/data/exp")
        #expect(store.makeRunDraft()?.workingDirectory == "/data/exp")

        store.returnToBrowseRoot()
        #expect(store.projectRoot == nil)
        #expect(store.makeRunDraft() == nil)
        try await waitUntil { store.treeRootPath == "/home/u/projects" }
        #expect(store.projectRoot == nil)
    }

    @Test("Broken external favorite does not activate projectRoot or allow launching")
    func brokenFavoriteCannotLaunch() async throws {
        let reader = seededReader()
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }

        store.addFavorite("/data/deleted-project")
        store.openFavorite(FavoriteProject(path: "/data/deleted-project"))
        try await waitUntil { store.rootError != nil }

        #expect(store.invalidFavoritePaths.contains("/data/deleted-project"))
        #expect(store.projectRoot == nil)
        #expect(!store.isProjectDirectoryReadable)
        #expect(store.makeRunDraft() == nil)
    }

    @Test("Rapid collapse and re-expand immediately reloads directory instead of staying blank")
    func rapidCollapseAndExpandReloadsDirectory() async throws {
        let reader = seededReader()
        reader.setDelay(host: "lab-a", path: "/home/u/projects", .milliseconds(250))
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }

        store.expand("/home/u/projects")
        try await Task.sleep(for: .milliseconds(20))
        store.collapse("/home/u/projects")
        // Re-expand immediately before the cancelled first request finishes winding down.
        reader.setDelay(host: "lab-a", path: "/home/u/projects", .milliseconds(20))
        store.expand("/home/u/projects")

        try await waitUntil { store.node(for: "/home/u/projects")?.hasLoaded == true }
        let names = store.node(for: "/home/u/projects")?.entries.map(\.name) ?? []
        #expect(names.contains("Syn-DiffC"))
    }

    @Test("GPU reordering preserves selection by device UUID")
    func gpuReorderingPreservesSelection() {
        let before = [
            GPUInfo(index: 0, uuid: "GPU-AAA", name: "RTX 4090"),
            GPUInfo(index: 1, uuid: "GPU-BBB", name: "RTX 4090"),
            GPUInfo(index: 2, uuid: "GPU-CCC", name: "RTX 4090")
        ]
        var selected: Set<String> = []
        selected = GPUDeviceSelection.toggle(selectedIDs: selected, deviceID: before[1].cudaDeviceIdentifier, multiSelect: false)
        selected = GPUDeviceSelection.toggle(selectedIDs: selected, deviceID: before[2].cudaDeviceIdentifier, multiSelect: true)
        #expect(selected == ["GPU-BBB", "GPU-CCC"])

        // After reboot/reordering, GPU-BBB moved to index 0 and GPU-CCC moved to index 1.
        let reordered = [
            GPUInfo(index: 0, uuid: "GPU-BBB", name: "RTX 4090"),
            GPUInfo(index: 1, uuid: "GPU-CCC", name: "RTX 4090"),
            GPUInfo(index: 2, uuid: "GPU-AAA", name: "RTX 4090")
        ]
        let result = GPUDeviceSelection.reconcile(selectedIDs: selected, gpus: reordered)
        #expect(!result.didInvalidate)
        #expect(result.selectedIDs == ["GPU-BBB", "GPU-CCC"])
        #expect(result.matchedIndexes == [0, 1])
    }

    @Test("GPU replacement invalidates and clears previous selection")
    func gpuReplacementClearsSelection() {
        let before = [
            GPUInfo(index: 0, uuid: "GPU-AAA", name: "RTX 4090"),
            GPUInfo(index: 1, uuid: "GPU-BBB", name: "RTX 4090")
        ]
        let selected = GPUDeviceSelection.toggle(selectedIDs: [], deviceID: before[1].cudaDeviceIdentifier, multiSelect: false)
        #expect(selected == ["GPU-BBB"])

        // Index 1 now holds a different physical device UUID-ZZZ.
        let replaced = [
            GPUInfo(index: 0, uuid: "GPU-AAA", name: "RTX 4090"),
            GPUInfo(index: 1, uuid: "GPU-ZZZ", name: "RTX 4090")
        ]
        let result = GPUDeviceSelection.reconcile(selectedIDs: selected, gpus: replaced)
        #expect(result.didInvalidate)
        #expect(result.selectedIDs.isEmpty)
        #expect(result.matchedIndexes.isEmpty)
    }

    @Test("Project cannot launch while loading or after its directory is deleted")
    func unverifiedOrDeletedProjectCannotLaunch() async throws {
        let reader = seededReader()
        let project = "/home/u/projects/Syn-DiffC"
        reader.setDelay(host: "lab-a", path: project, .milliseconds(150))
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }

        // While initial listing is still in flight, launching is blocked.
        store.openProject(project)
        #expect(store.projectRoot == project)
        #expect(!store.isProjectDirectoryReadable)
        #expect(store.makeRunDraft() == nil)

        // Once loaded, launching becomes allowed.
        try await waitUntil { store.node(for: project)?.hasLoaded == true }
        #expect(store.isProjectDirectoryReadable)
        #expect(store.makeRunDraft()?.workingDirectory == project)

        // If the directory is later deleted and reloaded, launching is blocked again even though stale entries remain.
        reader.setDelay(host: "lab-a", path: project, .milliseconds(1))
        reader.setFailure(host: "lab-a", path: project, .pathNotFound(project))
        store.reload(project)
        try await waitUntil { store.node(for: project)?.error == .pathNotFound(project) }
        #expect(!store.isProjectDirectoryReadable)
        #expect(store.makeRunDraft() == nil)
    }

    @Test("Retrying a failed external favorite activates the project upon recovery")
    func retryingExternalFavoriteActivatesProjectOnSuccess() async throws {
        let reader = seededReader()
        reader.setFailure(host: "lab-a", path: "/data/exp", .remoteFailure("Connection timed out"))
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }

        store.addFavorite("/data/exp")
        store.openFavorite(FavoriteProject(path: "/data/exp"))
        try await waitUntil { store.rootError == .remoteFailure("Connection timed out") }
        #expect(store.projectRoot == nil)
        #expect(store.makeRunDraft() == nil)

        // Recover remote directory and click Retry (refresh).
        reader.setFailure(host: "lab-a", path: "/data/exp", nil)
        reader.setDirectory(host: "lab-a", path: "/data/exp", names: [("train.py", .file)])
        store.refresh()
        try await waitUntil { store.treeRootPath == "/data/exp" }
        #expect(store.projectRoot == "/data/exp")
        #expect(store.isProjectDirectoryReadable)
        #expect(store.makeRunDraft()?.workingDirectory == "/data/exp")
    }

    @Test("Re-expanding a collapsed parent resumes loading for visible unloaded descendants")
    func reexpandingParentRestoresUnloadedDescendant() async throws {
        let reader = seededReader()
        reader.setDirectory(host: "lab-a", path: "/home/u/projects/Syn-DiffC/scripts/results", names: [("metrics.json", .file)])
        reader.setDirectory(
            host: "lab-a",
            path: "/home/u/projects/Syn-DiffC/scripts",
            names: [("results", .directory), ("train.py", .file)]
        )
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }

        store.expand("/home/u/projects")
        try await waitUntil { store.node(for: "/home/u/projects")?.hasLoaded == true }
        store.expand("/home/u/projects/Syn-DiffC")
        try await waitUntil { store.node(for: "/home/u/projects/Syn-DiffC")?.hasLoaded == true }
        store.expand("/home/u/projects/Syn-DiffC/scripts")
        try await waitUntil { store.node(for: "/home/u/projects/Syn-DiffC/scripts")?.hasLoaded == true }

        // Start a slow load on deeply nested `results`, then collapse ancestor `projects`.
        let resultsPath = "/home/u/projects/Syn-DiffC/scripts/results"
        reader.setDelay(host: "lab-a", path: resultsPath, .milliseconds(250))
        store.expand(resultsPath)
        try await Task.sleep(for: .milliseconds(20))
        store.collapse("/home/u/projects")
        #expect(store.node(for: resultsPath)?.hasLoaded != true)

        // Re-expanding `projects` should automatically resume loading `results`.
        reader.setDelay(host: "lab-a", path: resultsPath, .milliseconds(10))
        store.expand("/home/u/projects")
        try await waitUntil { store.node(for: resultsPath)?.hasLoaded == true }
        #expect(store.node(for: resultsPath)?.entries.map(\.name) == ["metrics.json"])
    }

    @Test("LRU cache eviction preserves the active collapsed projectRoot")
    func cacheEvictionPreservesActiveProject() async throws {
        let reader = FakeWorkspaceReader()
        let folderCount = ProjectStore.maxCachedDirectories + 6
        let folderNames = (0..<folderCount).map { ("dir-\($0)", DirectoryEntryKind.directory) }
        reader.setDirectory(host: "lab-a", path: "/home/u", names: folderNames)
        for index in 0..<folderCount {
            reader.setDirectory(host: "lab-a", path: "/home/u/dir-\(index)", names: [("train.py", .file)])
        }

        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }

        // Open dir-0 as active project (without keeping it expanded).
        let activeProject = "/home/u/dir-0"
        store.openProject(activeProject)
        try await waitUntil { store.node(for: activeProject)?.hasLoaded == true }
        #expect(store.isProjectDirectoryReadable)

        // Browse and collapse more than maxCachedDirectories other folders to force eviction.
        for index in 1..<folderCount {
            let path = "/home/u/dir-\(index)"
            store.expand(path)
            try await waitUntil { store.node(for: path)?.hasLoaded == true }
            store.collapse(path)
        }

        #expect(store.node(for: activeProject)?.hasLoaded == true)
        #expect(store.isProjectDirectoryReadable)
        #expect(store.makeRunDraft()?.workingDirectory == activeProject)
    }

    @Test("Manual refresh also reloads an unexpanded active project")
    func refreshReloadsUnexpandedActiveProject() async throws {
        let reader = seededReader()
        let project = "/home/u/projects/Syn-DiffC"
        reader.setDelay(host: "lab-a", path: project, .milliseconds(250))
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }

        // Open as project without expanding it, then immediately hit refresh (⌘R).
        store.openProject(project)
        try await Task.sleep(for: .milliseconds(20))
        reader.setDelay(host: "lab-a", path: project, .milliseconds(10))
        store.refresh()

        try await waitUntil { store.node(for: project)?.hasLoaded == true }
        #expect(store.isProjectDirectoryReadable)
        #expect(store.makeRunDraft()?.workingDirectory == project)
    }

    @Test("Cancelling all requests clears stale isLoadingMore so pagination can resume")
    func cancelAllRequestsClearsLoadingMoreFlags() async throws {
        let reader = seededReader()
        reader.pageSize = 2
        reader.setDirectory(
            host: "lab-a",
            path: "/home/u/projects",
            names: [("a", .file), ("b", .file), ("c", .file), ("d", .file)]
        )
        reader.setDirectory(host: "lab-a", path: "/data/exp", names: [("train.py", .file)])
        let store = ProjectStore(reader: reader, userDefaults: makeDefaults())
        store.reconcile(servers: [serverA])
        store.activate(serverID: serverA.id)
        try await waitUntil { store.treeRootPath == "/home/u" }

        store.expand("/home/u/projects")
        try await waitUntil { store.node(for: "/home/u/projects")?.entries.count == 2 }
        #expect(store.node(for: "/home/u/projects")?.nextCursor != nil)

        // Start loading page 2 slowly, then open an external favorite (calls cancelAllRequests).
        reader.setDelay(host: "lab-a", path: "/home/u/projects", .milliseconds(250))
        store.loadMore("/home/u/projects")
        #expect(store.node(for: "/home/u/projects")?.isLoadingMore == true)

        store.addFavorite("/data/exp")
        store.openFavorite(FavoriteProject(path: "/data/exp"))
        #expect(store.node(for: "/home/u/projects")?.isLoadingMore == false)
        try await waitUntil { store.treeRootPath == "/data/exp" }

        // Return to browse root and confirm loadMore works cleanly on the cached node.
        reader.setDelay(host: "lab-a", path: "/home/u/projects", .milliseconds(10))
        store.returnToBrowseRoot()
        try await waitUntil { store.treeRootPath == "/home/u" }
        store.loadMore("/home/u/projects")
        try await waitUntil { store.node(for: "/home/u/projects")?.entries.count == 4 }
        #expect(store.node(for: "/home/u/projects")?.isLoadingMore == false)
    }

    @Test("Exact remote paths and job requests preserve trailing spaces")
    func preservesTrailingSpacesInExactPaths() {
        #expect((try? RemotePath.validateInput(" ~/projects ").get()) == "~/projects")
        #expect((try? RemotePath.validateExactPath("/home/user/experiment ").get()) == "/home/user/experiment ")
        #expect((try? RemotePath.validateExactPath("/home/user/experiment").get()) == "/home/user/experiment")
        #expect((try? RemotePath.validateExactPath("   ").get()) == nil)

        let reqWithSpace = RemoteJobRequest(workingDirectory: "/home/user/experiment ", command: "python train.py")
        #expect(reqWithSpace.workingDirectory == "/home/user/experiment ")

        let reqBlank = RemoteJobRequest(workingDirectory: "   ", command: "python train.py")
        #expect(reqBlank.workingDirectory == "")

        let suite = "tensorbar.tests.trailingspace.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let gpuStore = GPUStore(userDefaults: defaults, sshHostsProvider: { [] }, sshPortResolver: { _ in 22 })
        let server = ServerConfig(name: "lab", sshHost: "lab")
        let now = Date()
        gpuStore.seedDemoJobs([
            RemoteJobRecord(serverID: server.id, name: "plain", workingDirectory: "/home/user/experiment", command: "x", logPath: "l", startedAt: now),
            RemoteJobRecord(serverID: server.id, name: "spaced", workingDirectory: "/home/user/experiment ", command: "x", logPath: "l", startedAt: now)
        ])
        #expect(gpuStore.jobs(for: server.id, workingDirectory: "/home/user/experiment").map(\.name) == ["plain"])
        #expect(gpuStore.jobs(for: server.id, workingDirectory: "/home/user/experiment ").map(\.name) == ["spaced"])
    }
}

// MARK: - Helpers

private final class LockedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date) { self.value = value }

    var now: Date {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

@MainActor
private func waitUntil(timeout: TimeInterval = 2, _ condition: @MainActor () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline {
            Issue.record("Timed out waiting for condition")
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

private func workspaceTestDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("tensorbar-ws-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func removeTree(_ url: URL) {
    try? FileManager.default.removeItem(at: url)
}

private func makeDirs(_ base: URL, _ paths: [String]) throws {
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    for path in paths {
        try FileManager.default.createDirectory(at: base.appendingPathComponent(path), withIntermediateDirectories: true)
    }
}

private func touch(_ base: URL, _ paths: [String]) throws {
    for path in paths {
        let url = base.appendingPathComponent(path)
        guard FileManager.default.createFile(atPath: url.path, contents: Data()) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

private func realPath(_ url: URL) -> String {
    guard let resolved = Darwin.realpath(url.path, nil) else { return url.path }
    defer { free(resolved) }
    return String(cString: resolved)
}

private func listLocally(
    path: String,
    home: URL,
    cursor: DirectoryCursor? = nil,
    options: DirectoryListOptions = DirectoryListOptions(),
    budget: Int = SSHWorkspaceReader.responseByteBudget
) throws -> DirectoryPage {
    let command = try SSHWorkspaceReader.buildRemoteCommand(path: path, cursor: cursor, options: options, budget: budget)
    let run = runWorkspaceSh(command, home: home.path)
    return try SSHWorkspaceReader.interpret(exitCode: run.exitCode, stdout: run.stdout, stderr: run.stderr, requestedPath: path)
}

private func runWorkspaceSh(_ command: String, home: String, cwd: String? = nil) -> (exitCode: Int32, stdout: String, stderr: String) {
    runWorkspaceProcess("/bin/sh", ["-c", command], home: home, cwd: cwd)
}

private func runWorkspaceTcsh(_ command: String, home: String) -> (exitCode: Int32, stdout: String, stderr: String) {
    runWorkspaceProcess("/bin/tcsh", ["-f", "-c", command], home: home, cwd: nil)
}

private func runWorkspaceProcess(_ executable: String, _ arguments: [String], home: String, cwd: String?) -> (exitCode: Int32, stdout: String, stderr: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    var env = ProcessInfo.processInfo.environment
    env["HOME"] = home
    process.environment = env
    if let cwd {
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
    }
    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe
    process.standardInput = FileHandle.nullDevice
    try! process.run()
    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
}

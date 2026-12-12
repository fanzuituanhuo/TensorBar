import Foundation

/// Fixed remote directory tree for `--demo`. Never touches SSH.
public struct DemoWorkspaceReader: RemoteWorkspaceReader {
    public static let home = "/home/researcher"
    public static let projectPath = home + "/projects/Syn-DiffC"

    private typealias Item = (name: String, kind: DirectoryEntryKind)

    private let latency: Duration

    public init(latency: Duration = .milliseconds(120)) {
        self.latency = latency
    }

    public func listDirectory(
        on server: ServerConfig,
        path: String,
        cursor: DirectoryCursor?,
        options: DirectoryListOptions
    ) async throws -> DirectoryPage {
        let valid = try RemotePath.validateExactPath(path).get()
        try await Task.sleep(for: latency)

        var resolved = valid
        if valid == "~" {
            resolved = Self.home
        } else if valid.hasPrefix("~/") {
            resolved = Self.home + "/" + valid.dropFirst(2)
        }
        resolved = "/" + RemotePath.components(resolved).joined(separator: "/")
        if resolved == Self.home + "/scratch-link" {
            resolved = "/scratch/researcher"
        }

        guard let items = Self.tree[resolved] else {
            if let parent = RemotePath.parent(of: resolved),
               Self.tree[parent]?.contains(where: { $0.name == RemotePath.lastComponent(resolved) }) == true {
                throw RemoteWorkspaceError.notADirectory(valid)
            }
            throw RemoteWorkspaceError.pathNotFound(valid)
        }
        if resolved == "/root" {
            throw RemoteWorkspaceError.permissionDenied(valid)
        }

        let revision = "demo:\(resolved)"
        if let cursor, cursor.revision != revision {
            throw RemoteWorkspaceError.directoryChanged
        }

        var entries: [DirectoryEntry] = []
        var next: DirectoryCursor?
        let start = cursor?.offset ?? 0
        var index = start
        while index < items.count {
            let item = items[index]
            if !options.includeHidden, item.name.hasPrefix(".") {
                index += 1
                continue
            }
            if entries.count >= options.pageSize {
                next = DirectoryCursor(offset: index, revision: revision)
                break
            }
            let childPath = RemotePath.join(resolved, item.name)
            let probed = options.probeChildren && item.kind == .directory
            entries.append(
                DirectoryEntry(
                    name: item.name,
                    parentPath: resolved,
                    kind: item.kind,
                    pointsToDirectory: item.kind == .symlink,
                    tags: probed ? Self.markers(in: childPath) : [],
                    probeState: probed ? .checked : .notProbed
                )
            )
            index += 1
        }

        return DirectoryPage(
            canonicalPath: resolved,
            homePath: Self.home,
            entries: entries,
            nextCursor: next,
            revision: revision,
            tags: Self.markers(in: resolved)
        )
    }

    private static func markers(in path: String) -> [ProjectTag] {
        let names = Set((tree[path] ?? []).map(\.name))
        var tags: [ProjectTag] = []
        if names.contains(".git") { tags.append(.git) }
        if !names.isDisjoint(with: ["pyproject.toml", "requirements.txt", "setup.py"]) { tags.append(.python) }
        if !names.isDisjoint(with: ["environment.yml", "environment.yaml"]) { tags.append(.conda) }
        if names.contains("train.py") { tags.append(.trainEntry) }
        return tags
    }

    private static let tree: [String: [Item]] = {
        let h = home
        var tree: [String: [Item]] = [
            h: [
                (".bashrc", .file), (".cache", .directory), ("projects", .directory), ("datasets", .directory),
                ("checkpoints", .directory), ("scratch-link", .symlink), ("notes.md", .file)
            ],
            h + "/.cache": [],
            h + "/projects": [
                ("Syn-DiffC", .directory), ("llm-sft", .directory), ("data-tools", .directory),
                ("Syn-DiffC-archive", .directory), ("sandbox", .directory)
            ],
            projectPath: [
                (".git", .directory), ("configs", .directory), ("scripts", .directory), ("models", .directory),
                ("README.md", .file), ("requirements.txt", .file), ("environment.yml", .file), ("train.py", .file)
            ],
            projectPath + "/.git": [],
            projectPath + "/configs": [("base.yaml", .file), ("large.yaml", .file)],
            projectPath + "/scripts": [
                ("train.py", .file), ("eval.py", .file), ("prepare_data.sh", .file), ("sweep lr's.py", .file)
            ],
            projectPath + "/models": [("__init__.py", .file), ("unet.py", .file), ("attention.py", .file)],
            h + "/projects/llm-sft": [
                (".git", .directory), ("pyproject.toml", .file), ("environment.yaml", .file),
                ("sft.py", .file), ("configs", .directory)
            ],
            h + "/projects/llm-sft/.git": [],
            h + "/projects/llm-sft/configs": [("qwen.yaml", .file)],
            h + "/projects/data-tools": [("convert.py", .file), ("README.md", .file)],
            h + "/projects/Syn-DiffC-archive": [("train.py", .file)],
            h + "/projects/sandbox": [],
            h + "/checkpoints": (1...12).map { ("step_\($0 * 1000).pt", .file) },
            "/scratch/researcher": [("tmp", .directory)],
            "/scratch/researcher/tmp": [],
            "/root": []
        ]
        tree[h + "/datasets"] = (0..<240).map { (String(format: "shard-%05d.tar", $0), .file) }
        return tree
    }()
}

/// Offline executor for `--demo`: launches finish instantly with a canned log.
public struct DemoRemoteExecutor: RemoteCommandExecutor {
    public init() {}

    public func launchNohupJob(_ request: RemoteJobRequest, on server: ServerConfig) async throws -> RemoteJobLaunchResult {
        try await Task.sleep(for: .milliseconds(400))
        return RemoteJobLaunchResult(
            pid: Int.random(in: 3_200_000...3_400_000),
            logPath: request.logPath,
            exitCode: 0,
            failureStage: "command",
            finishedAt: Date()
        )
    }

    public func queryJobRecord(jobID: UUID, on server: ServerConfig) async throws -> RemoteJobLaunchResult? {
        nil
    }

    public func killProcess(identity: RemoteProcessIdentity, signal: RemoteProcessSignal, on server: ServerConfig) async throws {
        throw RemoteActionError.processNotFound
    }

    public func fetchLogTail(path: String, lines: Int, on server: ServerConfig) async throws -> String {
        """
        [demo] cwd: \(DemoWorkspaceReader.projectPath)
        [demo] python: /opt/conda/envs/diffc/bin/python
        [demo] CUDA_VISIBLE_DEVICES=GPU-DEMO-4090-03
        epoch 1/10  loss 0.4821
        epoch 2/10  loss 0.3517
        epoch 3/10  loss 0.2960
        done.
        """
    }
}

extension ProjectStore {
    /// Isolated store with a fixed directory tree and throwaway preferences.
    public static func makeDemo() -> ProjectStore {
        let suiteName = "com.tensorbar.demo.projects.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        return ProjectStore(reader: DemoWorkspaceReader(), userDefaults: defaults)
    }
}

extension GPUStore {
    func seedDemoProjectJobs(now: Date = Date()) {
        guard let lab = snapshots.first?.config else { return }
        let project = DemoWorkspaceReader.projectPath
        seedDemoJobs([
            RemoteJobRecord(
                serverID: lab.id, pid: 3_120_448, launchState: .confirmed,
                exitCode: 0, failureStage: "command", finishedAt: now.addingTimeInterval(-50 * 60),
                outcomeChecked: true,
                name: "syn-diffc-baseline", gpuIdentifiers: ["GPU-DEMO-4090-03"], gpuIndexes: [3],
                workingDirectory: project, setupCommand: "conda activate diffc",
                command: "python -u './scripts/train.py' --epochs 10",
                logPath: "~/tensorbar-logs/syn-diffc-baseline.log",
                startedAt: now.addingTimeInterval(-3 * 3600)
            ),
            RemoteJobRecord(
                serverID: lab.id, pid: 3_098_102, launchState: .confirmed,
                exitCode: 1, failureStage: "command", finishedAt: now.addingTimeInterval(-20 * 3600),
                outcomeChecked: true,
                name: "syn-diffc-large", gpuIdentifiers: ["GPU-DEMO-4090-05"], gpuIndexes: [5],
                workingDirectory: project,
                command: "python -u './train.py' --config configs/large.yaml",
                logPath: "~/tensorbar-logs/syn-diffc-large.log",
                startedAt: now.addingTimeInterval(-22 * 3600)
            )
        ])
    }
}

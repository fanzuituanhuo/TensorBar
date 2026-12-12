import Foundation
import Observation

public struct FavoriteProject: Sendable, Equatable, Hashable, Codable, Identifiable {
    public var path: String
    public var displayName: String?

    public var id: String { path }

    public init(path: String, displayName: String? = nil) {
        self.path = path
        let trimmed = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayName = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    public var title: String {
        displayName ?? RemotePath.lastComponent(path)
    }
}

/// Per-host browsing preferences. Entries are keyed by server ID *and* connection target,
/// so editing a host's SSH user, address, or port starts from a clean slate.
public struct WorkspacePreferences: Sendable, Equatable, Codable {
    public let serverID: UUID
    public let target: String
    /// Canonical remote path explicitly chosen by the user; `nil` means the remote home directory.
    public var rootPath: String?
    public var favorites: [FavoriteProject]

    public init(serverID: UUID, target: String, rootPath: String? = nil, favorites: [FavoriteProject] = []) {
        self.serverID = serverID
        self.target = target
        self.rootPath = rootPath
        self.favorites = favorites
    }
}

/// In-memory only; cleared when the host changes.
public struct ProjectSelection: Sendable, Equatable {
    public let serverID: UUID
    public var projectRoot: String?
    public var selectedPath: String?
    public var selectedKind: DirectoryEntryKind?

    public init(serverID: UUID, projectRoot: String? = nil, selectedPath: String? = nil, selectedKind: DirectoryEntryKind? = nil) {
        self.serverID = serverID
        self.projectRoot = projectRoot
        self.selectedPath = selectedPath
        self.selectedKind = selectedKind
    }
}

/// Values used once to prefill a new launch form. Never persisted.
public struct ProjectRunDraft: Sendable, Equatable {
    public let serverID: UUID
    public let workingDirectory: String
    public let command: String

    public init(serverID: UUID, workingDirectory: String, command: String) {
        self.serverID = serverID
        self.workingDirectory = workingDirectory
        self.command = command
    }
}

public struct DirectoryNode: Sendable, Equatable {
    public let path: String
    public var entries: [DirectoryEntry]
    public var tags: [ProjectTag]
    public var nextCursor: DirectoryCursor?
    public var revision: String?
    public var skippedCount: Int
    public var loadedAt: Date?
    public var isLoading: Bool
    public var isLoadingMore: Bool
    public var error: RemoteWorkspaceError?

    public init(path: String) {
        self.path = path
        self.entries = []
        self.tags = []
        self.nextCursor = nil
        self.revision = nil
        self.skippedCount = 0
        self.loadedAt = nil
        self.isLoading = false
        self.isLoadingMore = false
        self.error = nil
    }

    public var hasLoaded: Bool { loadedAt != nil }

    /// A refresh failed while older results are still shown.
    public var isStale: Bool { hasLoaded && error != nil }
}

public struct ProjectTreeRow: Identifiable, Sendable, Equatable {
    public enum Content: Sendable, Equatable {
        case entry(DirectoryEntry, isExpanded: Bool)
        case loading
        case loadMore(isLoading: Bool)
        case empty
        case error(RemoteWorkspaceError, hasStaleEntries: Bool)
        case skipped(Int)
    }

    public let id: String
    public let depth: Int
    public let parentPath: String
    public let content: Content
}

@MainActor
@Observable
public final class ProjectStore {
    public static let storageKey = "tensorbar.projects.v1"
    public static let homeRootInput = "~"
    public static let cacheFreshnessSeconds: TimeInterval = 30
    public static let maxCachedDirectories = 30
    public static let maxCachedEntries = 20_000
    public static let maxConcurrentRequestsPerHost = 2

    private struct PersistedState: Codable, Equatable {
        var version: Int = 1
        var lastServerID: UUID?
        var hosts: [WorkspacePreferences] = []
    }

    private struct RequestContext: Equatable {
        let serverID: UUID
        let target: String
        let generation: UInt64
    }

    private struct QueuedRequest {
        let key: String
        let id: UInt64
        let run: @MainActor () async -> Void
    }

    public private(set) var servers: [ServerConfig] = []
    public private(set) var activeServerID: UUID?
    /// Canonical path shown as the top of the tree.
    public private(set) var treeRootPath: String?
    /// Set while a favorite outside the browse root temporarily replaces the tree root.
    public private(set) var temporaryRootPath: String?
    public private(set) var homePath: String?
    public private(set) var nodes: [String: DirectoryNode] = [:]
    public private(set) var expandedPaths: Set<String> = []
    public private(set) var selection: ProjectSelection?
    public private(set) var isLoadingRoot = false
    public private(set) var rootError: RemoteWorkspaceError?
    /// Set when `activate` is asked for a host that has not been copied into this store yet.
    public private(set) var activationError: String?
    public private(set) var invalidFavoritePaths: Set<String> = []
    /// Saved data could not be decoded. It is preserved untouched until the user resets it.
    public private(set) var hasUnreadablePreferences = false

    private var persisted = PersistedState()
    private let reader: any RemoteWorkspaceReader
    private let userDefaults: UserDefaults
    private let clock: @Sendable () -> Date
    @ObservationIgnored private var unresolvedServerID: UUID?
    @ObservationIgnored private var activeTarget: String?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var nextRequestID: UInt64 = 0
    @ObservationIgnored private var nodeTokens: [String: UInt64] = [:]
    @ObservationIgnored private var inFlight: [String: (id: UInt64, serverID: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var queued: [UUID: [QueuedRequest]] = [:]
    @ObservationIgnored private var activeRequestCount: [UUID: Int] = [:]
    @ObservationIgnored private var accessOrder: [String] = []

    public init(
        reader: any RemoteWorkspaceReader = SSHWorkspaceReader(),
        userDefaults: UserDefaults = .standard,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.reader = reader
        self.userDefaults = userDefaults
        self.clock = clock
        loadPersisted()
    }

    // MARK: - Derived state

    public var activeServer: ServerConfig? {
        guard let activeServerID else { return nil }
        return servers.first { $0.id == activeServerID }
    }

    public var lastServerID: UUID? {
        persisted.lastServerID.flatMap { id in servers.contains { $0.id == id } ? id : nil }
    }

    /// Browse root saved for the active host (`nil` = remote home).
    public var savedRootPath: String? {
        activePreferences?.rootPath
    }

    public var favorites: [FavoriteProject] {
        activePreferences?.favorites ?? []
    }

    public func isFavorite(_ path: String) -> Bool {
        favorites.contains { $0.path == path }
    }

    public var projectRoot: String? { selection?.projectRoot }
    public var selectedPath: String? { selection?.selectedPath }

    public func node(for path: String) -> DirectoryNode? {
        nodes[path]
    }

    /// Tags for a folder, using its own listing when loaded, else the probe result from its parent.
    public func tags(for path: String) -> [ProjectTag] {
        if let node = nodes[path], node.hasLoaded {
            return node.tags
        }
        if let parent = RemotePath.parent(of: path), let entry = nodes[parent]?.entries.first(where: { $0.path == path }) {
            return entry.tags
        }
        return []
    }

    public func entry(at path: String) -> DirectoryEntry? {
        guard let parent = RemotePath.parent(of: path) else { return nil }
        return nodes[parent]?.entries.first { $0.path == path }
    }

    /// Selected Python file inside the current project, ready to become an entry point.
    public var selectedScriptPath: String? {
        guard let selection, let root = selection.projectRoot, let path = selection.selectedPath,
              selection.selectedKind == .file, path.lowercased().hasSuffix(".py"),
              path != root, RemotePath.isSameOrDescendant(path, of: root)
        else { return nil }
        return path
    }

    /// The selection is a file that does not belong to the open project (or no project is open).
    public var selectionIsOutsideProject: Bool {
        guard let selection, let path = selection.selectedPath, selection.selectedKind != .directory else { return false }
        guard let root = selection.projectRoot else { return true }
        return !RemotePath.isSameOrDescendant(path, of: root)
    }

    /// Root-level `train.py` of the open project, when the project listing shows exactly one.
    public var projectTrainEntryPath: String? {
        guard let root = projectRoot else { return nil }
        if let node = nodes[root], node.hasLoaded {
            guard node.entries.contains(where: { $0.name == "train.py" && $0.kind == .file }) || node.tags.contains(.trainEntry) else {
                return nil
            }
            return RemotePath.join(root, "train.py")
        }
        return tags(for: root).contains(.trainEntry) ? RemotePath.join(root, "train.py") : nil
    }

    /// `true` when the active project folder has been loaded and has no path error.
    public var isProjectDirectoryReadable: Bool {
        guard let root = projectRoot else { return false }
        if rootError != nil { return false }
        if invalidFavoritePaths.contains(root) { return false }
        guard let node = nodes[root], node.hasLoaded else { return false }
        if let error = node.error, error.isPathError { return false }
        return true
    }

    public func makeRunDraft() -> ProjectRunDraft? {
        guard isProjectDirectoryReadable, let selection, let root = selection.projectRoot else { return nil }
        let command = selectedScriptPath.flatMap { ProjectCommandBuilder.pythonCommand(scriptPath: $0, projectRoot: root) } ?? ""
        return ProjectRunDraft(serverID: selection.serverID, workingDirectory: root, command: command)
    }

    // MARK: - Host lifecycle

    public static func targetSummary(for server: ServerConfig) -> String {
        "\(SSHDestination.canonicalHost(server.sshHost))|\(server.port.map(String.init) ?? "")"
    }

    /// Keeps preferences in step with the configured hosts.
    public func reconcile(servers newServers: [ServerConfig]) {
        let ids = Set(newServers.map(\.id))
        servers = newServers

        let before = persisted
        persisted.hosts.removeAll { !ids.contains($0.serverID) }
        if let last = persisted.lastServerID, !ids.contains(last) {
            persisted.lastServerID = nil
        }
        if persisted != before {
            save()
        }
        if let pending = unresolvedServerID, newServers.contains(where: { $0.id == pending }) {
            activationError = nil
        }

        guard let activeID = activeServerID else { return }
        guard let server = newServers.first(where: { $0.id == activeID }) else {
            deactivate()
            return
        }
        if Self.targetSummary(for: server) != activeTarget {
            resetBrowsingState()
            activeTarget = Self.targetSummary(for: server)
            loadRoot(input: savedRootPath ?? Self.homeRootInput, rememberOnSuccess: false)
        }
    }

    public func activate(serverID: UUID) {
        guard let server = servers.first(where: { $0.id == serverID }) else {
            unresolvedServerID = serverID
            activationError = "Projects 还没有这台主机的配置，目录没有开始读取。请同步主机列表后重试。"
            return
        }
        unresolvedServerID = nil
        activationError = nil
        let target = Self.targetSummary(for: server)
        if activeServerID == serverID, activeTarget == target, treeRootPath != nil || isLoadingRoot {
            return
        }
        resetBrowsingState()
        activeServerID = serverID
        activeTarget = target
        if persisted.lastServerID != serverID {
            persisted.lastServerID = serverID
            save()
        }
        loadRoot(input: savedRootPath ?? Self.homeRootInput, rememberOnSuccess: false)
    }

    /// Copies the latest host list, then retries the host `activate` could not find.
    public func retryActivation(servers newServers: [ServerConfig]) {
        let pending = unresolvedServerID
        reconcile(servers: newServers)
        if let pending {
            activate(serverID: pending)
        }
    }

    public func deactivate() {
        resetBrowsingState()
        activeServerID = nil
        activeTarget = nil
    }

    private func resetBrowsingState() {
        generation &+= 1
        cancelAllRequests()
        nodes = [:]
        nodeTokens = [:]
        accessOrder = []
        expandedPaths = []
        selection = nil
        treeRootPath = nil
        temporaryRootPath = nil
        homePath = nil
        rootError = nil
        isLoadingRoot = false
        invalidFavoritePaths = []
    }

    // MARK: - Root

    /// Validates `input` on the remote host and switches the browse root only on success.
    /// On failure the current tree stays and the error is returned for the input field.
    @discardableResult
    public func changeRoot(to input: String) async -> RemoteWorkspaceError? {
        await performChangeRoot(to: input, persistRootPath: true)
    }

    public func resetRootToHome() async -> RemoteWorkspaceError? {
        await performChangeRoot(to: Self.homeRootInput, persistRootPath: false)
    }

    private func performChangeRoot(to input: String, persistRootPath: Bool) async -> RemoteWorkspaceError? {
        guard let server = activeServer, let context = currentContext() else { return .invalidHost }
        let path: String
        switch RemotePath.validateInput(input) {
        case .success(let value): path = value
        case .failure(let error): return error
        }
        do {
            let page = try await reader.listDirectory(
                on: server, path: path, cursor: nil,
                options: DirectoryListOptions(probeChildren: true)
            )
            guard currentContext() == context else { return nil }
            generation &+= 1
            cancelAllRequests()
            nodes = [:]
            nodeTokens = [:]
            accessOrder = []
            expandedPaths = []
            temporaryRootPath = nil
            rootError = nil
            invalidFavoritePaths = []
            installRoot(page)
            updateActivePreferences { $0.rootPath = persistRootPath ? page.canonicalPath : nil }
            return nil
        } catch is CancellationError {
            return nil
        } catch let error as RemoteWorkspaceError {
            return error
        } catch {
            return .remoteFailure(error.localizedDescription)
        }
    }

    /// Leaves a temporary favorite root and returns to the saved browse root.
    public func returnToBrowseRoot() {
        guard let temporary = temporaryRootPath else { return }
        generation &+= 1
        cancelAllRequests()
        temporaryRootPath = nil
        treeRootPath = nil
        expandedPaths = []
        if let activeProject = selection?.projectRoot, RemotePath.isSameOrDescendant(activeProject, of: temporary) {
            selection?.projectRoot = nil
        }
        if let selected = selection?.selectedPath, RemotePath.isSameOrDescendant(selected, of: temporary) {
            selection?.selectedPath = nil
            selection?.selectedKind = nil
        }
        loadRoot(input: savedRootPath ?? Self.homeRootInput, rememberOnSuccess: false)
    }

    /// Manual refresh: bypasses the cache for the root and every expanded directory.
    public func refresh() {
        guard activeServerID != nil else { return }
        generation &+= 1
        cancelAllRequests()
        guard let root = treeRootPath else {
            loadRoot(
                input: temporaryRootPath ?? savedRootPath ?? Self.homeRootInput,
                rememberOnSuccess: false,
                activateProjectOnSuccess: temporaryRootPath != nil
            )
            return
        }
        var targets: [String] = [root]
        var seen: Set<String> = [root]
        for path in expandedPaths where isVisibleBranch(path) && seen.insert(path).inserted {
            targets.append(path)
        }
        if let activeProject = projectRoot,
           RemotePath.isSameOrDescendant(activeProject, of: root),
           seen.insert(activeProject).inserted {
            targets.append(activeProject)
        }
        for path in targets {
            loadFirstPage(path: path, force: true)
        }
    }

    private func loadRoot(input: String, rememberOnSuccess: Bool, activateProjectOnSuccess: Bool = false) {
        guard let server = activeServer, let context = currentContext() else { return }
        isLoadingRoot = true
        rootError = nil
        let key = "root|" + input
        enqueue(key: key, serverID: server.id) { [weak self] in
            guard let self else { return }
            do {
                let page = try await self.reader.listDirectory(
                    on: server, path: input, cursor: nil,
                    options: DirectoryListOptions(probeChildren: true)
                )
                guard self.currentContext() == context else { return }
                self.installRoot(page, activateProject: activateProjectOnSuccess)
                if rememberOnSuccess {
                    self.updateActivePreferences { $0.rootPath = page.canonicalPath }
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.currentContext() == context else { return }
                self.isLoadingRoot = false
                self.rootError = Self.workspaceError(error)
                if let temporary = self.temporaryRootPath, Self.workspaceError(error).isPathError {
                    self.invalidFavoritePaths.insert(temporary)
                }
            }
        }
    }

    private func installRoot(_ page: DirectoryPage, activateProject: Bool = false) {
        isLoadingRoot = false
        rootError = nil
        homePath = page.homePath ?? homePath
        treeRootPath = page.canonicalPath
        expandedPaths.insert(page.canonicalPath)
        store(page: page, at: page.canonicalPath, appending: false)
        if let temporary = temporaryRootPath {
            invalidFavoritePaths.remove(temporary)
        }
        if activateProject {
            openProject(page.canonicalPath, loadIfNeeded: false)
        } else {
            reconcileSelection(against: page.canonicalPath)
        }
    }

    private func reconcileSelection(against rootPath: String) {
        if let selected = selection?.selectedPath, !RemotePath.isSameOrDescendant(selected, of: rootPath) {
            selection?.selectedPath = nil
            selection?.selectedKind = nil
        }
        if let activeProject = selection?.projectRoot, !RemotePath.isSameOrDescendant(activeProject, of: rootPath) {
            selection?.projectRoot = nil
        }
    }

    // MARK: - Tree

    public func toggleExpanded(_ path: String) {
        if expandedPaths.contains(path) {
            collapse(path)
        } else {
            expand(path)
        }
    }

    public func expand(_ path: String) {
        guard activeServerID != nil else { return }
        expandedPaths.insert(path)
        loadFirstPage(path: path, force: false)
        for descendant in expandedPaths where descendant != path
            && RemotePath.isSameOrDescendant(descendant, of: path)
            && isVisibleBranch(descendant)
            && nodes[descendant]?.hasLoaded != true {
            loadFirstPage(path: descendant, force: false)
        }
    }

    /// Collapsing cancels requests for the whole subtree. Expansion state below is kept for re-expansion.
    public func collapse(_ path: String) {
        guard path != treeRootPath else { return }
        expandedPaths.remove(path)
        let keys = inFlight.keys.filter { key in
            guard let requestPath = Self.path(fromKey: key) else { return false }
            return RemotePath.isSameOrDescendant(requestPath, of: path)
        }
        for key in keys {
            cancelRequest(key: key)
        }
        for (serverID, requests) in queued {
            queued[serverID] = requests.filter { request in
                guard let requestPath = Self.path(fromKey: request.key) else { return true }
                return !RemotePath.isSameOrDescendant(requestPath, of: path)
            }
        }
        for (nodePath, node) in nodes where RemotePath.isSameOrDescendant(nodePath, of: path) && (node.isLoading || node.isLoadingMore) {
            nodes[nodePath]?.isLoading = false
            nodes[nodePath]?.isLoadingMore = false
        }
    }

    public func reload(_ path: String) {
        loadFirstPage(path: path, force: true)
    }

    public func loadMore(_ path: String) {
        guard let server = activeServer, let context = currentContext(),
              let node = nodes[path], let cursor = node.nextCursor, !node.isLoadingMore
        else { return }
        let key = "more|\(cursor.offset)|" + path
        guard inFlight[key] == nil else { return }
        nodes[path]?.isLoadingMore = true
        let token = nodeTokens[path]
        let probe = path == treeRootPath
        enqueue(key: key, serverID: server.id) { [weak self] in
            guard let self else { return }
            do {
                let page = try await self.reader.listDirectory(
                    on: server, path: path, cursor: cursor,
                    options: DirectoryListOptions(probeChildren: probe)
                )
                guard self.currentContext() == context, self.nodeTokens[path] == token,
                      self.nodes[path]?.revision == cursor.revision
                else { return }
                self.store(page: page, at: path, appending: true)
            } catch is CancellationError {
                return
            } catch {
                guard self.currentContext() == context, self.nodeTokens[path] == token else { return }
                self.nodes[path]?.isLoadingMore = false
                let workspaceError = Self.workspaceError(error)
                self.nodes[path]?.error = workspaceError
                if workspaceError == .directoryChanged {
                    self.nodes[path]?.nextCursor = nil
                }
            }
        }
    }

    private func loadFirstPage(path: String, force: Bool) {
        guard let server = activeServer, let context = currentContext() else { return }
        let key = "page|" + path
        if !force {
            if inFlight[key] != nil || isQueued(key: key) { return }
            if let node = nodes[path], node.error == nil, let loadedAt = node.loadedAt,
               clock().timeIntervalSince(loadedAt) < Self.cacheFreshnessSeconds {
                touch(path)
                return
            }
        }
        cancelRequest(key: key)
        cancelRequests(path: path, prefix: "more|")

        nextRequestID &+= 1
        let token = nextRequestID
        nodeTokens[path] = token
        var node = nodes[path] ?? DirectoryNode(path: path)
        node.isLoading = true
        node.isLoadingMore = false
        nodes[path] = node
        let probe = path == treeRootPath

        enqueue(key: key, serverID: server.id) { [weak self] in
            guard let self else { return }
            do {
                let page = try await self.reader.listDirectory(
                    on: server, path: path, cursor: nil,
                    options: DirectoryListOptions(probeChildren: probe)
                )
                guard self.currentContext() == context, self.nodeTokens[path] == token else { return }
                self.store(page: page, at: path, appending: false)
            } catch is CancellationError {
                return
            } catch {
                guard self.currentContext() == context, self.nodeTokens[path] == token else { return }
                let workspaceError = Self.workspaceError(error)
                self.nodes[path]?.isLoading = false
                self.nodes[path]?.error = workspaceError
                if workspaceError.isPathError {
                    let matching = self.favorites.filter { $0.path == path }
                    for favorite in matching {
                        self.invalidFavoritePaths.insert(favorite.path)
                    }
                }
            }
        }
    }

    private func store(page: DirectoryPage, at path: String, appending: Bool) {
        var node = nodes[path] ?? DirectoryNode(path: path)
        var merged = appending ? node.entries : []
        var seen = Set(merged.map(\.path))
        for entry in page.entries where seen.insert(entry.path).inserted {
            merged.append(entry)
        }
        node.entries = Self.sorted(merged)
        node.tags = page.tags
        node.nextCursor = page.nextCursor
        node.revision = page.revision
        node.skippedCount = appending ? node.skippedCount + page.skippedCount : page.skippedCount
        node.loadedAt = clock()
        node.isLoading = false
        node.isLoadingMore = false
        node.error = nil
        nodes[path] = node
        invalidFavoritePaths.remove(path)
        if let home = page.homePath {
            homePath = home
        }
        touch(path)
        evictIfNeeded()
    }

    static func sorted(_ entries: [DirectoryEntry]) -> [DirectoryEntry] {
        entries.sorted { lhs, rhs in
            let lhsFolder = lhs.kind == .directory || lhs.pointsToDirectory
            let rhsFolder = rhs.kind == .directory || rhs.pointsToDirectory
            if lhsFolder != rhsFolder { return lhsFolder }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.name < rhs.name
        }
    }

    private func isVisibleBranch(_ path: String) -> Bool {
        guard let root = treeRootPath, RemotePath.isSameOrDescendant(path, of: root) else { return false }
        var current = RemotePath.parent(of: path)
        while let ancestor = current, ancestor != root, RemotePath.isSameOrDescendant(ancestor, of: root) {
            if !expandedPaths.contains(ancestor) { return false }
            current = RemotePath.parent(of: ancestor)
        }
        return true
    }

    // MARK: - Cache

    private func touch(_ path: String) {
        accessOrder.removeAll { $0 == path }
        accessOrder.append(path)
    }

    /// Evicts least recently used collapsed directories first; the visible tree is never evicted.
    private func evictIfNeeded() {
        func totalEntries() -> Int { nodes.values.reduce(0) { $0 + $1.entries.count } }
        while nodes.count > Self.maxCachedDirectories || totalEntries() > Self.maxCachedEntries {
            guard let victim = accessOrder.first(where: { path in
                guard path != treeRootPath,
                      path != projectRoot,
                      let node = nodes[path],
                      !node.isLoading,
                      !node.isLoadingMore
                else { return false }
                return !(expandedPaths.contains(path) && isVisibleBranch(path))
            }) else { return }
            nodes[victim] = nil
            nodeTokens[victim] = nil
            accessOrder.removeAll { $0 == victim }
        }
    }

    // MARK: - Selection & projects

    public func select(path: String, kind: DirectoryEntryKind) {
        guard let serverID = activeServerID else { return }
        var next = selection ?? ProjectSelection(serverID: serverID)
        next.selectedPath = path
        next.selectedKind = kind
        selection = next
    }

    public func clearSelection() {
        selection?.selectedPath = nil
        selection?.selectedKind = nil
    }

    /// Sets the run directory. Expanding subfolders afterwards never changes it.
    public func openProject(_ path: String) {
        openProject(path, loadIfNeeded: true)
    }

    private func openProject(_ path: String, loadIfNeeded: Bool) {
        guard let serverID = activeServerID else { return }
        var next = selection ?? ProjectSelection(serverID: serverID)
        next.projectRoot = path
        if let selected = next.selectedPath, !RemotePath.isSameOrDescendant(selected, of: path) {
            next.selectedPath = path
            next.selectedKind = .directory
        } else if next.selectedPath == nil {
            next.selectedPath = path
            next.selectedKind = .directory
        }
        selection = next
        if loadIfNeeded, nodes[path]?.hasLoaded != true {
            loadFirstPage(path: path, force: false)
        }
    }

    public func closeProject() {
        selection?.projectRoot = nil
    }

    public func toggleFavorite(_ path: String) {
        if isFavorite(path) {
            removeFavorite(path)
        } else {
            addFavorite(path)
        }
    }

    public func addFavorite(_ path: String, displayName: String? = nil) {
        guard !isFavorite(path) else { return }
        updateActivePreferences { $0.favorites.append(FavoriteProject(path: path, displayName: displayName)) }
    }

    /// Only removes the local bookmark. Remote files and job records are untouched.
    public func removeFavorite(_ path: String) {
        invalidFavoritePaths.remove(path)
        updateActivePreferences { $0.favorites.removeAll { $0.path == path } }
    }

    /// Re-validates a favorite under a new path. The old bookmark is replaced only when the new path lists.
    @discardableResult
    public func updateFavoritePath(from oldPath: String, to input: String) async -> RemoteWorkspaceError? {
        guard let server = activeServer, let context = currentContext() else { return .invalidHost }
        let path: String
        switch RemotePath.validateInput(input) {
        case .success(let value): path = value
        case .failure(let error): return error
        }
        do {
            let page = try await reader.listDirectory(on: server, path: path, cursor: nil)
            guard currentContext() == context else { return nil }
            invalidFavoritePaths.remove(oldPath)
            updateActivePreferences { prefs in
                let name = prefs.favorites.first { $0.path == oldPath }?.displayName
                prefs.favorites.removeAll { $0.path == oldPath || $0.path == page.canonicalPath }
                prefs.favorites.append(FavoriteProject(path: page.canonicalPath, displayName: name))
            }
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            return Self.workspaceError(error)
        }
    }

    /// Opens a favorite as the project. Favorites outside the browse root temporarily become the tree root.
    public func openFavorite(_ favorite: FavoriteProject) {
        guard activeServerID != nil else { return }
        let browseRoot = temporaryRootPath == nil ? treeRootPath : nil
        let savedRoot = savedRootPath ?? homePath ?? browseRoot
        let insideBrowseRoot = savedRoot.map { RemotePath.isSameOrDescendant(favorite.path, of: $0) } ?? false

        if insideBrowseRoot, temporaryRootPath == nil, let root = treeRootPath {
            var current = RemotePath.parent(of: favorite.path)
            var chain: [String] = []
            while let ancestor = current, ancestor != root, RemotePath.isSameOrDescendant(ancestor, of: root) {
                chain.append(ancestor)
                current = RemotePath.parent(of: ancestor)
            }
            for ancestor in chain.reversed() {
                expand(ancestor)
            }
            openProject(favorite.path)
            return
        }

        if insideBrowseRoot, temporaryRootPath != nil {
            returnToBrowseRoot()
            openProject(favorite.path)
            return
        }

        generation &+= 1
        cancelAllRequests()
        temporaryRootPath = favorite.path
        treeRootPath = nil
        expandedPaths = []
        selection?.projectRoot = nil
        selection?.selectedPath = nil
        selection?.selectedKind = nil
        loadRoot(input: favorite.path, rememberOnSuccess: false, activateProjectOnSuccess: true)
    }

    // MARK: - Rows

    /// Flattened visible tree. With a query, only loaded entries are searched and matching
    /// entries keep their ancestors so the path stays readable.
    public func rows(filter query: String = "") -> [ProjectTreeRow] {
        guard let root = treeRootPath else { return [] }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var output: [ProjectTreeRow] = []
        if needle.isEmpty {
            appendRows(for: root, depth: 0, into: &output)
        } else {
            _ = appendFilteredRows(for: root, depth: 0, needle: needle, into: &output)
        }
        return output
    }

    private func appendRows(for path: String, depth: Int, into output: inout [ProjectTreeRow]) {
        guard let node = nodes[path] else {
            output.append(ProjectTreeRow(id: "loading|" + path, depth: depth, parentPath: path, content: .loading))
            return
        }
        if let error = node.error {
            output.append(ProjectTreeRow(id: "error|" + path, depth: depth, parentPath: path, content: .error(error, hasStaleEntries: node.hasLoaded)))
        }
        if !node.hasLoaded {
            if node.isLoading {
                output.append(ProjectTreeRow(id: "loading|" + path, depth: depth, parentPath: path, content: .loading))
            }
            return
        }
        if node.entries.isEmpty && node.nextCursor == nil && node.error == nil {
            output.append(ProjectTreeRow(id: "empty|" + path, depth: depth, parentPath: path, content: .empty))
        }
        for entry in node.entries {
            let isExpanded = entry.kind == .directory && expandedPaths.contains(entry.path)
            output.append(ProjectTreeRow(id: entry.path, depth: depth, parentPath: path, content: .entry(entry, isExpanded: isExpanded)))
            if isExpanded {
                appendRows(for: entry.path, depth: depth + 1, into: &output)
            }
        }
        if node.nextCursor != nil {
            output.append(ProjectTreeRow(id: "more|" + path, depth: depth, parentPath: path, content: .loadMore(isLoading: node.isLoadingMore)))
        }
        if node.skippedCount > 0 {
            output.append(ProjectTreeRow(id: "skipped|" + path, depth: depth, parentPath: path, content: .skipped(node.skippedCount)))
        }
    }

    private func appendFilteredRows(for path: String, depth: Int, needle: String, into output: inout [ProjectTreeRow]) -> Bool {
        guard let node = nodes[path], node.hasLoaded else { return false }
        var matched = false
        for entry in node.entries {
            var childRows: [ProjectTreeRow] = []
            let childMatched = entry.kind == .directory
                && appendFilteredRows(for: entry.path, depth: depth + 1, needle: needle, into: &childRows)
            let selfMatches = entry.name.lowercased().contains(needle)
            guard selfMatches || childMatched else { continue }
            matched = true
            output.append(ProjectTreeRow(
                id: entry.path, depth: depth, parentPath: path,
                content: .entry(entry, isExpanded: childMatched)
            ))
            output.append(contentsOf: childRows)
        }
        return matched
    }

    // MARK: - Request scheduling

    private func currentContext() -> RequestContext? {
        guard let activeServerID, let activeTarget else { return nil }
        return RequestContext(serverID: activeServerID, target: activeTarget, generation: generation)
    }

    private func enqueue(key: String, serverID: UUID, run: @escaping @MainActor () async -> Void) {
        nextRequestID &+= 1
        let request = QueuedRequest(key: key, id: nextRequestID, run: run)
        if activeRequestCount[serverID, default: 0] < Self.maxConcurrentRequestsPerHost {
            start(request, serverID: serverID)
        } else {
            queued[serverID, default: []].append(request)
        }
    }

    private func start(_ request: QueuedRequest, serverID: UUID) {
        activeRequestCount[serverID, default: 0] += 1
        let task = Task { [weak self] in
            await request.run()
            self?.finish(key: request.key, id: request.id, serverID: serverID)
        }
        inFlight[request.key] = (request.id, serverID, task)
    }

    private func finish(key: String, id: UInt64, serverID: UUID) {
        if inFlight[key]?.id == id {
            inFlight[key] = nil
        }
        activeRequestCount[serverID] = max(0, activeRequestCount[serverID, default: 0] - 1)
        guard var waiting = queued[serverID], !waiting.isEmpty else { return }
        let next = waiting.removeFirst()
        queued[serverID] = waiting
        start(next, serverID: serverID)
    }

    private func isQueued(key: String) -> Bool {
        queued.values.contains { $0.contains { $0.key == key } }
    }

    private func cancelRequest(key: String) {
        if let entry = inFlight.removeValue(forKey: key) {
            entry.task.cancel()
        }
        for serverID in queued.keys {
            queued[serverID]?.removeAll { $0.key == key }
        }
    }

    private func cancelRequests(path: String, prefix: String) {
        let keys = inFlight.keys.filter { $0.hasPrefix(prefix) && Self.path(fromKey: $0) == path }
        for key in keys {
            cancelRequest(key: key)
        }
    }

    private func cancelAllRequests() {
        let entries = inFlight.values
        inFlight = [:]
        for entry in entries {
            entry.task.cancel()
        }
        queued = [:]
        for (path, node) in nodes where node.isLoading || node.isLoadingMore {
            nodes[path]?.isLoading = false
            nodes[path]?.isLoadingMore = false
        }
    }

    /// Request keys are `page|<path>`, `more|<offset>|<path>` or `root|<input>`.
    private static func path(fromKey key: String) -> String? {
        if key.hasPrefix("page|") { return String(key.dropFirst(5)) }
        if key.hasPrefix("more|") {
            let rest = key.dropFirst(5)
            guard let bar = rest.firstIndex(of: "|") else { return nil }
            return String(rest[rest.index(after: bar)...])
        }
        return nil
    }

    private static func workspaceError(_ error: Error) -> RemoteWorkspaceError {
        (error as? RemoteWorkspaceError) ?? .remoteFailure(error.localizedDescription)
    }

    // MARK: - Persistence

    private var activePreferences: WorkspacePreferences? {
        guard let activeServerID, let activeTarget else { return nil }
        return persisted.hosts.first { $0.serverID == activeServerID && $0.target == activeTarget }
    }

    private func updateActivePreferences(_ mutate: (inout WorkspacePreferences) -> Void) {
        guard let activeServerID, let activeTarget else { return }
        if let index = persisted.hosts.firstIndex(where: { $0.serverID == activeServerID && $0.target == activeTarget }) {
            mutate(&persisted.hosts[index])
        } else {
            var prefs = WorkspacePreferences(serverID: activeServerID, target: activeTarget)
            mutate(&prefs)
            persisted.hosts.append(prefs)
        }
        save()
    }

    private func loadPersisted() {
        guard let data = userDefaults.data(forKey: Self.storageKey) else { return }
        if let decoded = try? JSONDecoder().decode(PersistedState.self, from: data) {
            persisted = decoded
        } else {
            hasUnreadablePreferences = true
        }
    }

    private func save() {
        guard !hasUnreadablePreferences else { return }
        if let data = try? JSONEncoder().encode(persisted) {
            userDefaults.set(data, forKey: Self.storageKey)
        }
    }

    /// Discards unreadable saved data and starts from empty preferences.
    public func resetPreferences() {
        userDefaults.removeObject(forKey: Self.storageKey)
        hasUnreadablePreferences = false
        persisted = PersistedState(lastServerID: activeServerID)
        save()
    }
}

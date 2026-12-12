import Foundation

public enum DirectoryEntryKind: String, Sendable, Equatable, Codable {
    case directory
    case file
    case symlink
    case other
}

/// Fixed filesystem markers detected without reading file contents.
public enum ProjectTag: String, Sendable, Equatable, Hashable, Codable, CaseIterable, Comparable {
    case git
    case python
    case conda
    case trainEntry

    public var label: String {
        switch self {
        case .git: return "Git"
        case .python: return "Python"
        case .conda: return "Conda"
        case .trainEntry: return "train.py"
        }
    }

    public static func < (lhs: ProjectTag, rhs: ProjectTag) -> Bool {
        let order = ProjectTag.allCases
        return order.firstIndex(of: lhs)! < order.firstIndex(of: rhs)!
    }
}

public enum ProjectProbeState: String, Sendable, Equatable, Codable {
    /// Markers were not requested for this entry (files, or directories below the browse root).
    case notProbed
    case checked
    /// Probing failed or ran out of budget; the user can still open the folder manually.
    case unchecked
}

public struct DirectoryEntry: Identifiable, Sendable, Equatable {
    public let name: String
    public let path: String
    public let kind: DirectoryEntryKind
    /// For symlinks: whether the target resolves to a directory. Symlinks are never expanded in the tree.
    public let pointsToDirectory: Bool
    public let tags: [ProjectTag]
    public let probeState: ProjectProbeState

    public var id: String { path }

    public init(
        name: String,
        parentPath: String,
        kind: DirectoryEntryKind,
        pointsToDirectory: Bool = false,
        tags: [ProjectTag] = [],
        probeState: ProjectProbeState = .notProbed
    ) {
        self.name = name
        self.path = RemotePath.join(parentPath, name)
        self.kind = kind
        self.pointsToDirectory = kind == .symlink && pointsToDirectory
        self.tags = Array(Set(tags)).sorted()
        self.probeState = probeState
    }

    public var isDirectory: Bool { kind == .directory }

    public var isPythonFile: Bool {
        kind == .file && name.lowercased().hasSuffix(".py")
    }
}

/// Opaque continuation token: raw enumeration offset bound to the directory identity (device, inode, mtime).
public struct DirectoryCursor: Sendable, Equatable, Hashable, Codable {
    public let offset: Int
    public let revision: String

    public init(offset: Int, revision: String) {
        self.offset = offset
        self.revision = revision
    }
}

public struct DirectoryPage: Sendable, Equatable {
    /// Remote real path of the listed directory (absolute, symlinks resolved).
    public let canonicalPath: String
    /// Remote `$HOME`, used to abbreviate paths for display.
    public let homePath: String?
    public let entries: [DirectoryEntry]
    /// `nil` once the last page has been read.
    public let nextCursor: DirectoryCursor?
    public let revision: String
    /// Markers found directly inside the listed directory.
    public let tags: [ProjectTag]
    /// Names that cannot be represented safely (invalid UTF-8 or control characters).
    public let skippedCount: Int

    public init(
        canonicalPath: String,
        homePath: String? = nil,
        entries: [DirectoryEntry],
        nextCursor: DirectoryCursor? = nil,
        revision: String,
        tags: [ProjectTag] = [],
        skippedCount: Int = 0
    ) {
        self.canonicalPath = canonicalPath
        self.homePath = homePath
        self.entries = entries
        self.nextCursor = nextCursor
        self.revision = revision
        self.tags = Array(Set(tags)).sorted()
        self.skippedCount = skippedCount
    }
}

public struct DirectoryListOptions: Sendable, Equatable, Hashable {
    public static let defaultPageSize = 100

    public var pageSize: Int
    /// Check project markers inside each child directory of this page.
    public var probeChildren: Bool
    public var includeHidden: Bool

    public init(pageSize: Int = DirectoryListOptions.defaultPageSize, probeChildren: Bool = false, includeHidden: Bool = false) {
        self.pageSize = min(max(pageSize, 1), 500)
        self.probeChildren = probeChildren
        self.includeHidden = includeHidden
    }
}

public enum RemoteWorkspaceError: Error, LocalizedError, Sendable, Equatable {
    case invalidHost
    case invalidPort
    case invalidPath(String)
    case pathNotFound(String)
    case notADirectory(String)
    case permissionDenied(String)
    /// The directory changed between pages; the caller must reload from the first page.
    case directoryChanged
    case unsupportedName
    /// `python3` is not available in the non-interactive SSH environment.
    case runtimeMissing
    case incompleteResponse
    case protocolMismatch(Int)
    case malformedResponse
    case remoteFailure(String)
    case timedOut(seconds: Int)
    case processLaunchFailed(String)
    case sshFailed(exitCode: Int32, message: String)

    public var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "SSH 主机配置无效"
        case .invalidPort:
            return "SSH 端口配置无效"
        case .invalidPath(let reason):
            return "路径无效：\(reason)"
        case .pathNotFound:
            return "路径不存在"
        case .notADirectory:
            return "该路径不是目录"
        case .permissionDenied:
            return "没有访问该目录的权限"
        case .directoryChanged:
            return "目录内容已变化，请刷新"
        case .unsupportedName:
            return "路径包含无法安全显示的字符"
        case .runtimeMissing:
            return "远端未找到 python3，无法浏览目录（仍可手动填写工作目录运行任务）"
        case .incompleteResponse:
            return "远端响应不完整（可能被截断或中断）"
        case .protocolMismatch(let version):
            return "远端响应协议版本不匹配（\(version)）"
        case .malformedResponse:
            return "无法解析远端响应"
        case .remoteFailure(let detail):
            return detail.isEmpty ? "远端读取目录失败" : "远端读取目录失败：\(detail)"
        case .timedOut(let seconds):
            return "读取目录超时（\(seconds)s）"
        case .processLaunchFailed(let reason):
            return "无法启动 ssh：\(reason)"
        case .sshFailed(let exitCode, let message):
            let cleaned = message.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = cleaned.lowercased()
            if lower.contains("permission denied") {
                return "SSH 认证失败"
            }
            if lower.contains("could not resolve") || lower.contains("connection refused") || lower.contains("timed out") {
                return "无法连接 SSH 主机"
            }
            if let first = cleaned.components(separatedBy: .newlines).first, !first.isEmpty {
                return String(first.prefix(160))
            }
            return "SSH 执行失败（退出码 \(exitCode)）"
        }
    }

    /// Errors about the requested path rather than the transport.
    public var isPathError: Bool {
        switch self {
        case .invalidPath, .pathNotFound, .notADirectory, .permissionDenied, .unsupportedName:
            return true
        default:
            return false
        }
    }
}

public protocol RemoteWorkspaceReader: Sendable {
    /// Lists one level of `path`. The first request lets the remote host resolve `~` and symlinks;
    /// follow-up pages pass the canonical path together with the previous page's cursor.
    func listDirectory(
        on server: ServerConfig,
        path: String,
        cursor: DirectoryCursor?,
        options: DirectoryListOptions
    ) async throws -> DirectoryPage
}

extension RemoteWorkspaceReader {
    public func listDirectory(on server: ServerConfig, path: String, cursor: DirectoryCursor?) async throws -> DirectoryPage {
        try await listDirectory(on: server, path: path, cursor: cursor, options: DirectoryListOptions())
    }
}

/// Pure helpers for remote POSIX paths. Containment is decided by whole path components.
public enum RemotePath {
    /// Accepts `~`, `~/…` and absolute paths typed by the user, trimming surrounding spaces first.
    /// Rejects `~user`, relative paths, NUL and control characters.
    public static func validateInput(_ raw: String) -> Result<String, RemoteWorkspaceError> {
        validateExactPath(raw.trimmingCharacters(in: .whitespaces))
    }

    /// Validates a real remote POSIX path without stripping leading or trailing spaces.
    /// Accepts `~`, `~/…` and absolute paths. Rejects `~user`, relative paths, NUL and control characters.
    public static func validateExactPath(_ raw: String) -> Result<String, RemoteWorkspaceError> {
        if raw.trimmingCharacters(in: .whitespaces).isEmpty {
            return .failure(.invalidPath("路径为空"))
        }
        if raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return .failure(.invalidPath("包含控制字符"))
        }
        if raw.utf8.count > 4096 {
            return .failure(.invalidPath("路径过长"))
        }
        if raw == "~" || raw.hasPrefix("~/") || raw.hasPrefix("/") {
            return .success(raw)
        }
        if raw.hasPrefix("~") {
            return .failure(.invalidPath("不支持 ~其他用户 形式"))
        }
        return .failure(.invalidPath("请使用 ~、~/… 或以 / 开头的绝对路径"))
    }

    public static func join(_ parent: String, _ name: String) -> String {
        if parent.isEmpty { return name }
        if parent.hasSuffix("/") { return parent + name }
        return parent + "/" + name
    }

    public static func components(_ path: String) -> [Substring] {
        path.split(separator: "/", omittingEmptySubsequences: true)
    }

    /// True when `path` equals `ancestor` or lies below it. `/work/a2` is not inside `/work/a`.
    public static func isSameOrDescendant(_ path: String, of ancestor: String) -> Bool {
        guard path.hasPrefix("/") == ancestor.hasPrefix("/") else { return false }
        let base = components(ancestor)
        let target = components(path)
        guard target.count >= base.count else { return false }
        return Array(target.prefix(base.count)) == base
    }

    /// Relative path from `root` to `path`, or `nil` when `path` is outside `root`.
    public static func relative(_ path: String, to root: String) -> String? {
        guard isSameOrDescendant(path, of: root) else { return nil }
        let rest = components(path).dropFirst(components(root).count)
        return rest.joined(separator: "/")
    }

    public static func parent(of path: String) -> String? {
        let parts = components(path)
        guard !parts.isEmpty else { return nil }
        let prefix = path.hasPrefix("/") ? "/" : ""
        return prefix + parts.dropLast().joined(separator: "/")
    }

    public static func lastComponent(_ path: String) -> String {
        components(path).last.map(String.init) ?? path
    }

    /// Abbreviates `home` to `~` for display only. Commands keep the absolute path.
    public static func display(_ path: String, home: String?) -> String {
        guard let home, !home.isEmpty, home != "/", isSameOrDescendant(path, of: home) else { return path }
        let rest = relative(path, to: home) ?? ""
        return rest.isEmpty ? "~" : "~/" + rest
    }
}

/// Builds the command used to run a Python file from a project root.
public enum ProjectCommandBuilder {
    /// `python -u './scripts/train.py'`. The script path is relative to the project root and POSIX-quoted,
    /// so file names are never interpreted as shell syntax. Returns `nil` when the file is outside the project.
    public static func pythonCommand(scriptPath: String, projectRoot: String) -> String? {
        guard let relative = RemotePath.relative(scriptPath, to: projectRoot), !relative.isEmpty else {
            return nil
        }
        return "python -u " + SSHDestination.posixSingleQuoted("./" + relative)
    }
}

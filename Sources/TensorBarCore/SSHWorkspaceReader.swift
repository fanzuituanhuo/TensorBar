import Foundation

/// Read-only directory listing over the system OpenSSH client.
///
/// The remote side runs a fixed Python 3 standard-library script passed as a Base64 argument,
/// so nothing is installed or written on the host and no project code is imported.
public struct SSHWorkspaceReader: RemoteWorkspaceReader {
    static let protocolVersion = 1
    static let beginMarker = "__TENSORBAR_WS_BEGIN__"
    static let endMarker = "__TENSORBAR_WS_END__"
    static let missingPythonMarker = "__TENSORBAR_WS_NO_PYTHON__"
    static let missingPythonExitCode: Int32 = 127
    /// Encoded responses stay well below `CollectedOutputBuffer.maxBytes`.
    static let responseByteBudget = 512 * 1024

    public let sshExecutablePath: String
    public let connectTimeoutSeconds: Int
    public let commandTimeoutSeconds: Int

    public init(
        sshExecutablePath: String = "/usr/bin/ssh",
        connectTimeoutSeconds: Int = 5,
        commandTimeoutSeconds: Int = 10
    ) {
        self.sshExecutablePath = sshExecutablePath
        self.connectTimeoutSeconds = connectTimeoutSeconds
        self.commandTimeoutSeconds = commandTimeoutSeconds
    }

    public func listDirectory(
        on server: ServerConfig,
        path: String,
        cursor: DirectoryCursor?,
        options: DirectoryListOptions
    ) async throws -> DirectoryPage {
        let validPath = try RemotePath.validateExactPath(path).get()
        let remoteCommand = try Self.buildRemoteCommand(path: validPath, cursor: cursor, options: options)

        let args: [String]
        do {
            args = try SSHRemoteExecutor(connectTimeoutSeconds: connectTimeoutSeconds)
                .sshArguments(for: server, remoteCommand: remoteCommand)
        } catch RemoteActionError.invalidPort {
            throw RemoteWorkspaceError.invalidPort
        } catch {
            throw RemoteWorkspaceError.invalidHost
        }

        let run: SubprocessRunResult
        do {
            run = try await SubprocessRunner.run(
                executablePath: sshExecutablePath,
                arguments: args,
                timeout: .seconds(commandTimeoutSeconds)
            )
        } catch let error as SubprocessLaunchError {
            throw RemoteWorkspaceError.processLaunchFailed(error.reason)
        }

        if run.timedOut {
            throw RemoteWorkspaceError.timedOut(seconds: commandTimeoutSeconds)
        }
        return try Self.interpret(
            exitCode: run.output.exitCode,
            stdout: run.output.stdout,
            stderr: run.output.stderr,
            requestedPath: validPath
        )
    }

    // MARK: - Request

    struct WireRequest: Codable, Equatable {
        struct Cursor: Codable, Equatable {
            let offset: Int
            let rev: String
        }

        let path: String
        let cursor: Cursor?
        let pageSize: Int
        let probe: Bool
        let hidden: Bool
        let budget: Int
    }

    static func encodeRequest(
        path: String,
        cursor: DirectoryCursor?,
        options: DirectoryListOptions,
        budget: Int = responseByteBudget
    ) throws -> String {
        let request = WireRequest(
            path: path,
            cursor: cursor.map { WireRequest.Cursor(offset: $0.offset, rev: $0.revision) },
            pageSize: options.pageSize,
            probe: options.probeChildren,
            hidden: options.includeHidden,
            budget: budget
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(request) else {
            throw RemoteWorkspaceError.invalidPath("无法编码请求")
        }
        return data.base64EncodedString()
    }

    /// Only fixed syntax and Base64 words are concatenated, so the request path never reaches a shell parser.
    static func buildRemoteCommand(
        path: String,
        cursor: DirectoryCursor?,
        options: DirectoryListOptions,
        budget: Int = responseByteBudget
    ) throws -> String {
        let requestB64 = try encodeRequest(path: path, cursor: cursor, options: options, budget: budget)
        let scriptB64 = Data(listingScript.utf8).base64EncodedString()
        let bootstrap = "import base64,sys;exec(base64.b64decode(sys.argv[1]).decode(\"utf-8\"))"
        let script = [
            "command -v python3 >/dev/null 2>&1 || { printf '\(missingPythonMarker)\\n'; exit \(missingPythonExitCode); }",
            "exec python3 -I -c \(SSHDestination.posixSingleQuoted(bootstrap)) \(scriptB64) \(requestB64)"
        ].joined(separator: "; ")
        return "/bin/sh -c \(SSHDestination.posixSingleQuoted(script))"
    }

    // MARK: - Response

    private struct WireVersion: Decodable {
        let v: Int
    }

    private struct WireResponse: Decodable {
        struct Cursor: Decodable {
            let offset: Int
            let rev: String
        }

        struct Entry: Decodable {
            let n: String
            let k: String
            let ld: Bool?
            let t: [String]?
            let p: String?
        }

        let v: Int
        let ok: Bool
        let error: String?
        let detail: String?
        let path: String?
        let home: String?
        let rev: String?
        let next: Cursor?
        let skipped: Int?
        let tags: [String]?
        let entries: [Entry]?
    }

    /// Only a complete framed response is accepted. Login banners outside the frame are ignored,
    /// and a missing end marker is never mistaken for an empty directory.
    static func interpret(exitCode: Int32, stdout: String, stderr: String, requestedPath: String) throws -> DirectoryPage {
        if exitCode == missingPythonExitCode, stdout.contains(missingPythonMarker) {
            throw RemoteWorkspaceError.runtimeMissing
        }

        let lines = stdout.components(separatedBy: "\n").map { line in
            line.hasSuffix("\r") ? String(line.dropLast()) : line
        }
        guard let beginIndex = lines.lastIndex(where: { $0.hasPrefix(beginMarker) }) else {
            if exitCode != 0 {
                throw RemoteWorkspaceError.sshFailed(exitCode: exitCode, message: sanitizedDiagnostic(stderr))
            }
            throw RemoteWorkspaceError.incompleteResponse
        }
        guard lines[(beginIndex + 1)...].contains(endMarker) else {
            throw RemoteWorkspaceError.incompleteResponse
        }
        guard exitCode == 0 else {
            throw RemoteWorkspaceError.sshFailed(exitCode: exitCode, message: sanitizedDiagnostic(stderr))
        }

        let payload = Data(lines[beginIndex].dropFirst(beginMarker.count).utf8)
        let decoder = JSONDecoder()
        guard let version = try? decoder.decode(WireVersion.self, from: payload) else {
            throw RemoteWorkspaceError.malformedResponse
        }
        guard version.v == protocolVersion else {
            throw RemoteWorkspaceError.protocolMismatch(version.v)
        }
        guard let response = try? decoder.decode(WireResponse.self, from: payload) else {
            throw RemoteWorkspaceError.malformedResponse
        }

        guard response.ok else {
            throw mapRemoteError(response.error ?? "", detail: response.detail ?? "", requestedPath: requestedPath)
        }

        guard let canonicalPath = response.path, canonicalPath.hasPrefix("/"),
              let revision = response.rev, !revision.isEmpty,
              let wireEntries = response.entries
        else {
            throw RemoteWorkspaceError.malformedResponse
        }

        var entries: [DirectoryEntry] = []
        entries.reserveCapacity(wireEntries.count)
        for item in wireEntries {
            guard isSafeEntryName(item.n), let kind = entryKind(item.k) else {
                throw RemoteWorkspaceError.malformedResponse
            }
            let probe: ProjectProbeState
            switch item.p {
            case "c": probe = .checked
            case "u": probe = .unchecked
            case nil: probe = .notProbed
            default: throw RemoteWorkspaceError.malformedResponse
            }
            entries.append(
                DirectoryEntry(
                    name: item.n,
                    parentPath: canonicalPath,
                    kind: kind,
                    pointsToDirectory: item.ld ?? false,
                    tags: (item.t ?? []).compactMap(ProjectTag.init(rawValue:)),
                    probeState: probe
                )
            )
        }

        let nextCursor: DirectoryCursor?
        if let next = response.next {
            guard next.offset >= 0, !next.rev.isEmpty else { throw RemoteWorkspaceError.malformedResponse }
            nextCursor = DirectoryCursor(offset: next.offset, revision: next.rev)
        } else {
            nextCursor = nil
        }

        return DirectoryPage(
            canonicalPath: canonicalPath,
            homePath: response.home.flatMap { $0.hasPrefix("/") ? $0 : nil },
            entries: entries,
            nextCursor: nextCursor,
            revision: revision,
            tags: (response.tags ?? []).compactMap(ProjectTag.init(rawValue:)),
            skippedCount: max(response.skipped ?? 0, 0)
        )
    }

    private static func entryKind(_ code: String) -> DirectoryEntryKind? {
        switch code {
        case "d": return .directory
        case "f": return .file
        case "l": return .symlink
        case "o": return .other
        default: return nil
        }
    }

    private static func isSafeEntryName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return false }
        return !name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    private static func mapRemoteError(_ code: String, detail: String, requestedPath: String) -> RemoteWorkspaceError {
        switch code {
        case "invalid_path": return .invalidPath("远端拒绝该路径")
        case "not_found": return .pathNotFound(requestedPath)
        case "not_directory": return .notADirectory(requestedPath)
        case "permission_denied": return .permissionDenied(requestedPath)
        case "changed": return .directoryChanged
        case "unsupported_name": return .unsupportedName
        default: return .remoteFailure(sanitizedDiagnostic(detail))
        }
    }

    /// First line only, bounded, with secret-looking tokens masked.
    static func sanitizedDiagnostic(_ text: String) -> String {
        let firstLine = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let redacted = CommandRedactor.redact(firstLine)
        return redacted.count > 200 ? String(redacted.prefix(200)) + "…" : redacted
    }

    // MARK: - Remote script

    /// Python 3.5+ standard library only. Works on bytes so names round-trip regardless of the remote locale.
    static let listingScript = #"""
import base64, json, os, stat, sys, time

BEGIN = "__TENSORBAR_WS_BEGIN__"
END = "__TENSORBAR_WS_END__"
VERSION = 1
MARKERS = (
    (b".git", "git"),
    (b"pyproject.toml", "python"),
    (b"requirements.txt", "python"),
    (b"setup.py", "python"),
    (b"environment.yml", "conda"),
    (b"environment.yaml", "conda"),
    (b"train.py", "trainEntry"),
)
PROBE_SECONDS = 3.0


def emit(obj):
    sys.stdout.write("\n" + BEGIN + json.dumps(obj, ensure_ascii=True, separators=(",", ":")) + "\n" + END + "\n")
    sys.stdout.flush()
    sys.exit(0)


def fail(code, detail=""):
    emit({"v": VERSION, "ok": False, "error": code, "detail": detail})


def text(raw):
    try:
        value = raw.decode("utf-8")
    except UnicodeDecodeError:
        return None
    for ch in value:
        code = ord(ch)
        if code < 32 or code == 127:
            return None
    return value


def identity(path):
    st = os.stat(path)
    mtime = getattr(st, "st_mtime_ns", int(st.st_mtime * 1000000000))
    return "%d:%d:%d" % (st.st_dev, st.st_ino, mtime)


def markers(path):
    found = []
    for name, tag in MARKERS:
        if tag in found:
            continue
        try:
            os.lstat(os.path.join(path, name))
        except (FileNotFoundError, NotADirectoryError):
            continue
        found.append(tag)
    return found


def scan(real, start, size, hidden, budget):
    entries = []
    skipped = 0
    following = None
    used = 512
    try:
        iterator = os.scandir(real)
    except PermissionError:
        fail("permission_denied")
    except FileNotFoundError:
        fail("not_found")
    except NotADirectoryError:
        fail("not_directory")
    try:
        index = -1
        for entry in iterator:
            index += 1
            if index < start:
                continue
            name = entry.name
            if not hidden and name.startswith(b"."):
                continue
            if len(entries) >= size or used >= budget:
                following = index
                break
            value = text(name)
            if value is None:
                skipped += 1
                continue
            try:
                if entry.is_symlink():
                    kind = "l"
                elif entry.is_dir(follow_symlinks=False):
                    kind = "d"
                elif entry.is_file(follow_symlinks=False):
                    kind = "f"
                else:
                    kind = "o"
            except OSError:
                kind = "o"
            item = {"n": value, "k": kind}
            if kind == "l":
                try:
                    item["ld"] = entry.is_dir()
                except OSError:
                    item["ld"] = False
            entries.append(item)
            used += len(json.dumps(item, ensure_ascii=True)) + 96
    finally:
        close = getattr(iterator, "close", None)
        if close is not None:
            close()
    return entries, skipped, following


def main():
    request = json.loads(base64.b64decode(sys.argv[2]).decode("utf-8"))
    raw = request.get("path")
    if not isinstance(raw, str) or not raw:
        fail("invalid_path")
    for ch in raw:
        if ord(ch) < 32 or ord(ch) == 127:
            fail("invalid_path")
    home = os.environb.get(b"HOME") or os.path.expanduser(b"~")
    raw_bytes = raw.encode("utf-8")
    if raw_bytes == b"~":
        target = home
    elif raw_bytes.startswith(b"~/"):
        target = os.path.join(home, raw_bytes[2:])
    elif raw_bytes.startswith(b"/"):
        target = raw_bytes
    else:
        fail("invalid_path")

    real = os.path.realpath(target)
    try:
        st = os.stat(real)
    except (FileNotFoundError, NotADirectoryError):
        fail("not_found")
    except PermissionError:
        fail("permission_denied")
    if not stat.S_ISDIR(st.st_mode):
        fail("not_directory")
    real_text = text(real)
    if real_text is None or not real_text.startswith("/"):
        fail("unsupported_name")

    size = max(1, min(int(request.get("pageSize", 100)), 500))
    hidden = bool(request.get("hidden"))
    probe = bool(request.get("probe"))
    budget = max(16384, min(int(request.get("budget", 524288)), 524288)) - 16384
    cursor = request.get("cursor")
    start = 0
    expected = None
    if cursor is not None:
        start = max(0, int(cursor["offset"]))
        expected = str(cursor["rev"])

    attempts = 0
    while True:
        attempts += 1
        before = identity(real)
        if expected is not None and before != expected:
            fail("changed")
        entries, skipped, following = scan(real, start, size, hidden, budget)
        after = identity(real)
        if before == after:
            break
        if expected is not None:
            fail("changed")
        if attempts >= 3:
            break

    deadline = time.time() + PROBE_SECONDS
    for item in entries:
        if not probe or item["k"] != "d":
            continue
        if time.time() > deadline:
            item["p"] = "u"
            continue
        try:
            found = markers(os.path.join(real, item["n"].encode("utf-8")))
        except OSError:
            item["p"] = "u"
            continue
        item["p"] = "c"
        if found:
            item["t"] = found
    try:
        own = markers(real)
    except OSError:
        own = []

    emit({
        "v": VERSION,
        "ok": True,
        "path": real_text,
        "home": text(os.path.realpath(home)),
        "rev": after,
        "next": None if following is None else {"offset": following, "rev": after},
        "skipped": skipped,
        "tags": own,
        "entries": entries,
    })


try:
    main()
except SystemExit:
    raise
except Exception as error:
    fail("internal", type(error).__name__)
"""#
}

import Darwin
import Foundation

public enum AgentStateFileError: Error, LocalizedError {
    case lockOpenFailed, lockFailed, invalidState

    public var errorDescription: String? {
        switch self {
        case .lockOpenFailed, .lockFailed: "无法锁定任务状态文件"
        case .invalidState: "任务状态文件无法读取，原文件已保留"
        }
    }
}

public enum AgentStateFileStamp: Equatable, Sendable {
    case missing
    case present(device: Int64, inode: UInt64, size: Int64, mtimeSec: Int, mtimeNsec: Int, ctimeSec: Int, ctimeNsec: Int)

    init(_ st: stat) {
        self = .present(
            device: Int64(st.st_dev), inode: UInt64(st.st_ino), size: Int64(st.st_size),
            mtimeSec: st.st_mtimespec.tv_sec, mtimeNsec: st.st_mtimespec.tv_nsec,
            ctimeSec: st.st_ctimespec.tv_sec, ctimeNsec: st.st_ctimespec.tv_nsec
        )
    }
}

public struct AgentStateFile: Sendable {
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "AgentLight", directoryHint: .isDirectory)
            .appending(path: "state-v2.json")
    }

    private static let processWriteLock = NSLock()

    public let url: URL
    private let ownerStatus: @Sendable (AgentProcessOwner) -> AgentOwnerStatus

    public init(
        url: URL = Self.defaultURL,
        ownerStatus: @escaping @Sendable (AgentProcessOwner) -> AgentOwnerStatus = { $0.status() }
    ) {
        self.url = url
        self.ownerStatus = ownerStatus
    }

    public func load() throws -> AgentState {
        try loadSnapshot(ifChangedFrom: nil)?.state ?? AgentState()
    }

    /// Lockless read using one open fd so fingerprint and bytes come from the same inode.
    public func loadSnapshot(
        ifChangedFrom previous: AgentStateFileStamp?
    ) throws -> (state: AgentState, stamp: AgentStateFileStamp)? {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return previous == .missing ? nil : (AgentState(), .missing) }
            throw AgentStateFileError.invalidState
        }
        defer { Darwin.close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else { throw AgentStateFileError.invalidState }
        let stamp = AgentStateFileStamp(st)
        if previous == stamp { return nil }
        return (try decodeState(fd: fd, size: Int(max(0, st.st_size))), stamp)
    }

    public func reconcileExitedOwners(
        in current: AgentState
    ) throws -> (state: AgentState, stamp: AgentStateFileStamp)? {
        guard current.sessions.values.contains(where: {
            $0.status.isActive && ($0.owner.map { ownerStatus($0) == .exited } ?? false)
        }) else { return nil }

        return try withWriteLock {
            var latest = try loadUnlocked()
            let removed = latest.reconcileOwners(check: ownerStatus)
            guard removed > 0 else { return nil }
            let stamp = try saveUnlocked(latest)
            if url == Self.defaultURL {
                RecoveryDiagnostics.shared.recordAsync("state.owner.exited", fields: ["removed": "\(removed)"])
            }
            return (latest, stamp)
        }
    }

    public func apply(_ event: AgentEvent, now: Int64) throws -> AgentLightCommand? {
        try applyDetailed(event, now: now).command
    }

    public func record(_ event: AgentEvent, now: Int64) throws -> AgentLightCommand? {
        try recordDetailed(event, now: now).command
    }

    @discardableResult
    public func recordDetailed(_ event: AgentEvent, now: Int64) throws -> (command: AgentLightCommand?, persisted: Bool) {
        let result = try applyDetailed(event, now: now)
        if result.persisted { AgentStateChangeNotification.post() }
        return result
    }

    private func applyDetailed(_ event: AgentEvent, now: Int64) throws -> (command: AgentLightCommand?, persisted: Bool) {
        try withWriteLock {
            var state = try loadUnlocked()
            var before = state
            let previous = before.displayCommand(now: now)
            guard state.applyEvent(event, now: now) else { return (nil, false) }
            let command = state.displayCommand(now: now)
            _ = try saveUnlocked(state)
            return (command == previous ? nil : command, true)
        }
    }

    private func loadUnlocked() throws -> AgentState {
        try loadSnapshot(ifChangedFrom: nil)?.state ?? AgentState()
    }

    private func decodeState(fd: Int32, size: Int) throws -> AgentState {
        let data = try POSIXFileIO.readAll(fd: fd, expectedSize: size)
        do {
            return try JSONDecoder().decode(AgentState.self, from: data)
        } catch {
            throw AgentStateFileError.invalidState
        }
    }

    @discardableResult
    private func saveUnlocked(_ state: AgentState) throws -> AgentStateFileStamp {
        let tmp = url.deletingLastPathComponent()
            .appending(path: ".\(url.lastPathComponent).tmp.\(getpid()).\(UUID().uuidString)")
        let data = try JSONEncoder().encode(state)
        var fd = try POSIXFileIO.openCreatingDirectory(tmp, flags: O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC)
        defer { if fd >= 0 { Darwin.close(fd) } }
        do {
            try POSIXFileIO.writeAll(data, to: fd)
            Darwin.close(fd); fd = -1
            guard Darwin.rename(tmp.path, url.path) == 0 else {
                _ = Darwin.unlink(tmp.path)
                throw AgentStateFileError.lockFailed
            }
            var finalStat = stat()
            return stat(url.path, &finalStat) == 0 ? AgentStateFileStamp(finalStat) : .missing
        } catch {
            _ = Darwin.unlink(tmp.path)
            throw error
        }
    }

    private func withWriteLock<T>(_ operation: () throws -> T) throws -> T {
        try Self.processWriteLock.withLock {
            let lockURL = url.deletingLastPathComponent().appending(path: "state.lock")
            let fd = try POSIXFileIO.openCreatingDirectory(lockURL, flags: O_CREAT | O_RDWR | O_CLOEXEC)
            defer { Darwin.close(fd) }
            while flock(fd, LOCK_EX) != 0 {
                if errno == EINTR { continue }
                throw AgentStateFileError.lockFailed
            }
            defer { _ = flock(fd, LOCK_UN) }
            return try operation()
        }
    }
}

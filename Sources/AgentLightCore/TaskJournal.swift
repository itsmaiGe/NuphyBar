import Darwin
import Foundation

public enum TaskJournalError: Error, LocalizedError {
    case openFailed(Int32)
    case lockFailed(Int32)
    case writeFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .openFailed: "无法打开任务事件日志"
        case .lockFailed: "无法锁定任务事件日志"
        case .writeFailed: "无法写入任务事件日志"
        }
    }
}

/// Append-only event journal shared by hook processes (writers) and the menu bar
/// app (single reader). A hook appends one JSON line under a short exclusive lock and
/// never reads or rewrites state, so concurrent agents do not wait on each other.
public struct TaskJournal: Sendable {
    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "AgentLight", directoryHint: .isDirectory)
    }

    public struct Cursor: Codable, Equatable, Sendable {
        public var inode: UInt64
        public var offset: UInt64
    }

    public struct Batch: Sendable {
        public var events: [TaskEvent]
        public var cursor: Cursor
        /// Lines that could not be decoded (skipped).
        public var rejected: Int
    }

    public let url: URL

    public init(url: URL = Self.defaultDirectory.appending(path: "events-v3.ndjson")) {
        self.url = url
    }

    public func append(_ event: TaskEvent) throws {
        var line = try JSONEncoder().encode(event)
        line.append(10)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = Darwin.open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw TaskJournalError.openFailed(errno) }
        defer { Darwin.close(fd) }
        try lock(fd)
        defer { _ = flock(fd, LOCK_UN) }
        try line.withUnsafeBytes { buffer in
            var written = 0
            while written < buffer.count {
                let result = Darwin.write(fd, buffer.baseAddress! + written, buffer.count - written)
                if result < 0 {
                    if errno == EINTR { continue }
                    throw TaskJournalError.writeFailed(errno)
                }
                written += result
            }
        }
    }

    /// Reads complete lines appended after `cursor`. A replaced or truncated journal is read from the start.
    public func read(after cursor: Cursor?) throws -> Batch {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return Batch(events: [], cursor: cursor ?? Cursor(inode: 0, offset: 0), rejected: 0) }
            throw TaskJournalError.openFailed(errno)
        }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw TaskJournalError.openFailed(errno) }
        let inode = UInt64(info.st_ino)
        let size = UInt64(max(0, info.st_size))
        var offset = cursor.flatMap { $0.inode == inode && $0.offset <= size ? $0.offset : nil } ?? 0
        guard size > offset else { return Batch(events: [], cursor: Cursor(inode: inode, offset: offset), rejected: 0) }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: Int(size - offset)) ?? Data()
        guard let lastNewline = data.lastIndex(of: 10) else {
            return Batch(events: [], cursor: Cursor(inode: inode, offset: offset), rejected: 0)
        }
        var events: [TaskEvent] = []
        var rejected = 0
        let decoder = JSONDecoder()
        for line in data[..<lastNewline].split(separator: 10, omittingEmptySubsequences: true) {
            if let event = try? decoder.decode(TaskEvent.self, from: Data(line)) {
                events.append(event)
            } else {
                rejected += 1
            }
        }
        offset += UInt64(data.distance(from: data.startIndex, to: lastNewline) + 1)
        return Batch(events: events, cursor: Cursor(inode: inode, offset: offset), rejected: rejected)
    }

    /// Empties the journal if nothing was appended after `cursor`. Returns the cursor to use next.
    /// Call only after the state derived from `cursor` has been saved.
    public func compact(through cursor: Cursor) throws -> Cursor {
        let fd = Darwin.open(url.path, O_RDWR | O_CLOEXEC)
        if fd < 0 { return cursor }
        defer { Darwin.close(fd) }
        try lock(fd)
        defer { _ = flock(fd, LOCK_UN) }
        var info = stat()
        guard fstat(fd, &info) == 0, UInt64(info.st_ino) == cursor.inode,
              UInt64(max(0, info.st_size)) == cursor.offset else { return cursor }
        guard ftruncate(fd, 0) == 0 else { throw TaskJournalError.writeFailed(errno) }
        return Cursor(inode: cursor.inode, offset: 0)
    }

    private func lock(_ fd: Int32) throws {
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw TaskJournalError.lockFailed(errno)
        }
    }
}

import CommonCrypto
import Darwin
import Foundation
import OSLog

public enum POSIXIOError: Error, LocalizedError {
    case ioFailed(String, Int32)
    case lockTimedOut

    public var errorDescription: String? {
        switch self {
        case let .ioFailed(op, code): "文件\(op)失败（errno \(code)）"
        case .lockTimedOut: "文件锁等待超时"
        }
    }
}

enum POSIXFileIO {
    static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 {
                    written += n
                } else if n < 0, errno == EINTR {
                    continue
                } else {
                    throw POSIXIOError.ioFailed("写入", errno)
                }
            }
        }
    }

    static func readAll(fd: Int32, expectedSize: Int = 0) throws -> Data {
        var result = Data()
        result.reserveCapacity(expectedSize)
        var buffer = [UInt8](repeating: 0, count: max(4096, min(expectedSize + 1, 65536)))
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                result.append(buffer, count: n)
            } else if n == 0 {
                return result
            } else if errno == EINTR {
                continue
            } else {
                throw AgentStateFileError.invalidState
            }
        }
    }

    static func openCreatingDirectory(
        _ url: URL,
        flags: Int32,
        mode: mode_t = S_IRUSR | S_IWUSR
    ) throws -> Int32 {
        var fd = Darwin.open(url.path, flags, mode)
        if fd < 0, errno == ENOENT {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            fd = Darwin.open(url.path, flags, mode)
        }
        guard fd >= 0 else { throw POSIXIOError.ioFailed("打开", errno) }
        return fd
    }
}

public final class RecoveryDiagnostics: @unchecked Sendable {
    public static let shared = RecoveryDiagnostics(url: AgentStateFile.defaultURL
        .deletingLastPathComponent().appending(path: "recovery-diagnostics.json"))

    public struct Entry: Codable, Sendable {
        public let time: TimeInterval
        public let event: String
        public let fields: [String: String]
    }

    private let url: URL?
    private let capacity: Int
    private let rotationBytes: Int
    private let lock = NSLock()
    private let writeQueue = DispatchQueue(label: "com.maige.NuphyBar.Diagnostics", qos: .utility)
    private var entries: [Entry] = []
    private var droppedCount = 0
    private let logger = Logger(subsystem: "com.maige.NuphyBar", category: "Recovery")

    public init(url: URL? = nil, capacity: Int = 512, rotationBytes: Int? = nil) {
        self.url = url
        self.capacity = max(1, capacity)
        self.rotationBytes = max(1024, rotationBytes ?? max(self.capacity * 512, 64 * 1024))
    }

    public static func anonymousID(_ value: String) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        let bytes = Array(value.utf8)
        _ = CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
        let hex = Array("0123456789abcdef".utf8)
        var out = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            out[i * 2] = hex[Int(digest[i] >> 4)]
            out[i * 2 + 1] = hex[Int(digest[i] & 0x0F)]
        }
        return String(decoding: out, as: UTF8.self)
    }

    public func record(_ event: String, fields: [String: String] = [:]) {
        writeEntry(makeEntry(event: event, fields: fields))
    }

    public func recordAsync(_ event: String, fields: [String: String] = [:]) {
        let entry = makeEntry(event: event, fields: fields)
        writeQueue.async { [self] in writeEntry(entry) }
    }

    public func export() throws -> Data {
        writeQueue.sync {}
        return try exportLocked()
    }

    public func exportAsync() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            writeQueue.async { [self] in
                continuation.resume(with: Result { try exportLocked() })
            }
        }
    }

    private func exportLocked() throws -> Data {
        try lock.withLock {
            var encoded = Data()
            let acquired = try tryWithFileLock(timeoutMs: 200) {
                var recent = readRecentEntries()
                if droppedCount > 0 {
                    recent.append(Entry(
                        time: Date().timeIntervalSince1970,
                        event: "diagnostics.dropped",
                        fields: ["count": String(droppedCount)]
                    ))
                    recent = Array(recent.suffix(capacity))
                }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoded = try encoder.encode(recent)
            }
            guard acquired else { throw POSIXIOError.lockTimedOut }
            return encoded
        }
    }

    private func makeEntry(event: String, fields: [String: String]) -> Entry {
        Entry(
            time: Date().timeIntervalSince1970,
            event: String(event.prefix(80)),
            fields: Dictionary(uniqueKeysWithValues: fields.sorted { $0.key < $1.key }.prefix(20)
                .map { ($0.key, String($0.value.prefix(256))) })
        )
    }

    private func writeEntry(_ entry: Entry) {
        do {
            try lock.withLock {
                guard let url else {
                    entries.append(entry)
                    if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
                    return
                }
                if !(try tryWithFileLock(timeoutMs: 200) { try appendLine(entry, to: url) }) {
                    droppedCount += 1
                }
            }
        } catch {
            logger.error("Could not store recovery diagnostic: \(error.localizedDescription, privacy: .public)")
        }
    }

    private var rotatedURL: URL? { url?.appendingPathExtension("1") }

    private func appendLine(_ entry: Entry, to url: URL) throws {
        var payload = try JSONEncoder().encode(entry)
        payload.append(0x0A)

        var fd = try POSIXFileIO.openCreatingDirectory(url, flags: O_CREAT | O_RDWR | O_APPEND | O_CLOEXEC | O_NOFOLLOW)
        defer { if fd >= 0 { Darwin.close(fd) } }

        var st = stat()
        guard fstat(fd, &st) == 0 else { throw POSIXIOError.ioFailed("检查", errno) }
        if (st.st_mode & 0o777) != 0o600 { _ = fchmod(fd, S_IRUSR | S_IWUSR) }

        var first: UInt8 = 0
        if st.st_size > 0, pread(fd, &first, 1, 0) == 1, first == 0x5B {
            try migrateLegacyArray(fd: &fd, url: url)
            guard fstat(fd, &st) == 0 else { throw POSIXIOError.ioFailed("检查", errno) }
        }

        if Int(st.st_size) >= rotationBytes, let rotatedURL {
            Darwin.close(fd); fd = -1
            _ = Darwin.rename(url.path, rotatedURL.path)
            fd = try POSIXFileIO.openCreatingDirectory(url, flags: O_CREAT | O_RDWR | O_APPEND | O_CLOEXEC | O_NOFOLLOW)
            _ = fchmod(fd, S_IRUSR | S_IWUSR)
        } else if st.st_size > 0 {
            var last: UInt8 = 0
            if pread(fd, &last, 1, st.st_size - 1) == 1, last != 0x0A { payload.insert(0x0A, at: 0) }
        }
        try POSIXFileIO.writeAll(payload, to: fd)
    }

    private func migrateLegacyArray(fd: inout Int32, url: URL) throws {
        let encoder = JSONEncoder()
        var ndjson = Data()
        for item in decodeFile(at: url).suffix(capacity) {
            ndjson.append(try encoder.encode(item))
            ndjson.append(0x0A)
        }
        Darwin.close(fd); fd = -1
        let tmp = url.appendingPathExtension("migrate.\(getpid())")
        var tmpFD = try POSIXFileIO.openCreatingDirectory(tmp, flags: O_CREAT | O_WRONLY | O_TRUNC | O_CLOEXEC | O_NOFOLLOW)
        defer { if tmpFD >= 0 { Darwin.close(tmpFD) } }
        do {
            try POSIXFileIO.writeAll(ndjson, to: tmpFD)
            Darwin.close(tmpFD); tmpFD = -1
            guard Darwin.rename(tmp.path, url.path) == 0 else {
                throw POSIXIOError.ioFailed("替换", errno)
            }
        } catch {
            _ = Darwin.unlink(tmp.path)
            throw error
        }
        fd = try POSIXFileIO.openCreatingDirectory(url, flags: O_CREAT | O_RDWR | O_APPEND | O_CLOEXEC | O_NOFOLLOW)
    }

    private func readRecentEntries() -> [Entry] {
        guard let url else { return entries }
        let sources = [rotatedURL, url].compactMap { $0 }.filter { FileManager.default.fileExists(atPath: $0.path) }
        return Array(sources.flatMap(decodeFile).suffix(capacity))
    }

    private func decodeFile(at fileURL: URL) -> [Entry] {
        guard let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= 4 * 1024 * 1024,
              let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        if let first = data.first(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }),
           first == 0x5B, let legacy = try? decoder.decode([Entry].self, from: data) {
            return legacy
        }
        return data.split(separator: 0x0A).compactMap { line in
            line.isEmpty ? nil : try? decoder.decode(Entry.self, from: Data(line))
        }
    }

    private func tryWithFileLock(timeoutMs: Int, _ operation: () throws -> Void) throws -> Bool {
        guard let url else { try operation(); return true }
        let fd = try POSIXFileIO.openCreatingDirectory(
            url.appendingPathExtension("lock"),
            flags: O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW
        )
        defer { Darwin.close(fd) }

        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
        var sleepMicros: useconds_t = 100
        while true {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                defer { _ = flock(fd, LOCK_UN) }
                try operation()
                return true
            }
            if errno == EINTR { continue }
            if errno != EWOULDBLOCK || DispatchTime.now().uptimeNanoseconds >= deadline { return false }
            usleep(sleepMicros)
            sleepMicros = min(sleepMicros * 2, 500)
        }
    }
}

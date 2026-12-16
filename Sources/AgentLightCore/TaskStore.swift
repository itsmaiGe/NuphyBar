import Foundation

/// The single writer of task state. Owned by the menu bar app.
///
/// Hook processes only append events to the journal. The store reads new events,
/// reduces them into the in-memory board, persists a small snapshot so a restart
/// resumes active tasks, and ends tasks whose owning process has exited.
public final class TaskStore {
    public struct Snapshot: Codable, Equatable {
        public var board: TaskBoard
        public var cursor: TaskJournal.Cursor?
    }

    public struct Change: Equatable, Sendable {
        public var accepted: Int = 0
        public var ended: [TaskEnded] = []
        public var changed: Bool { accepted > 0 || !ended.isEmpty }
    }

    /// Compact the journal once this many bytes have been consumed.
    static let compactionThreshold: UInt64 = 256 * 1024

    public let journal: TaskJournal
    public let snapshotURL: URL
    private let ownerStatus: (AgentProcessOwner) -> AgentOwnerStatus
    private let diagnostics: RecoveryDiagnostics?
    public private(set) var board = TaskBoard()
    private var cursor: TaskJournal.Cursor?

    public init(journal: TaskJournal = TaskJournal(),
                snapshotURL: URL = TaskJournal.defaultDirectory.appending(path: "tasks-v3.json"),
                ownerStatus: @escaping (AgentProcessOwner) -> AgentOwnerStatus = { $0.status() },
                diagnostics: RecoveryDiagnostics? = nil) {
        self.journal = journal
        self.snapshotURL = snapshotURL
        self.ownerStatus = ownerStatus
        self.diagnostics = diagnostics
        if let data = try? Data(contentsOf: snapshotURL),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            board = snapshot.board
            cursor = snapshot.cursor
        }
    }

    /// Applies events appended by hooks since the last call.
    @discardableResult
    public func ingest(now: Double) throws -> Change {
        let batch = try journal.read(after: cursor)
        var change = Change()
        for event in batch.events { record(event, now: now, into: &change) }
        if batch.rejected > 0 {
            diagnostics?.recordAsync("journal.rejected", fields: ["lines": String(batch.rejected)])
        }
        let moved = batch.cursor != cursor
        cursor = batch.cursor
        if change.changed || moved { try save() }
        if let current = cursor, current.offset >= Self.compactionThreshold {
            cursor = try journal.compact(through: current)
            if cursor != current { try save() }
        }
        return change
    }

    /// Applies events produced inside the app, for example by an adapter that polls an agent
    /// without hooks.
    @discardableResult
    public func apply(_ events: [TaskEvent], now: Double) throws -> Change {
        var change = Change()
        for event in events { record(event, now: now, into: &change) }
        if change.changed { try save() }
        return change
    }

    /// Ends active tasks whose exact owning process has exited. Unknown status keeps the task.
    @discardableResult
    public func reconcile(now: Double) throws -> Change {
        var change = Change()
        let exited = board.endTasks(now: now, ownerStatus: ownerStatus)
        for ended in exited { log(ended, source: "owner-exit", now: now) }
        change.ended += exited
        if change.changed { try save() }
        return change
    }

    public func presentation(now: Double) -> TaskBoardPresentation {
        board.presentation(now: now)
    }

    // MARK: Private

    private func record(_ event: TaskEvent, now: Double, into change: inout Change) {
        let result = board.apply(event, now: now)
        if result.changed { change.accepted += 1 }
        change.ended += result.ended
        if case .begin = event.signal, result.changed {
            diagnostics?.recordAsync("task.began", fields: fields(event.key, extra: [
                "delay_ms": String(Int(max(0, now - event.at) * 1000)),
                "nested": String(event.nested),
            ]))
        }
        if case .implicitActivity = event.signal, result.changed, board.activeTasks[event.key]?.beganAt == event.at {
            diagnostics?.recordAsync("task.began", fields: fields(event.key, extra: [
                "delay_ms": String(Int(max(0, now - event.at) * 1000)), "implicit": "true",
            ]))
        }
        for ended in result.ended { log(ended, source: "signal", now: now, emittedAt: event.at) }
    }

    private func log(_ ended: TaskEnded, source: String, now: Double, emittedAt: Double? = nil) {
        var extra = [
            "reason": ended.reason.rawValue, "source": source, "flash": String(ended.flashed),
            "duration_s": String(Int(max(0, (emittedAt ?? now) - ended.task.beganAt))),
        ]
        if let emittedAt { extra["delay_ms"] = String(Int(max(0, now - emittedAt) * 1000)) }
        diagnostics?.recordAsync("task.ended", fields: fields(ended.key, extra: extra))
    }

    private func fields(_ key: AgentSessionKey, extra: [String: String]) -> [String: String] {
        extra.merging(["provider": key.provider.rawValue,
                       "session": RecoveryDiagnostics.anonymousID(key.sessionID)]) { $1 }
    }

    private func save() throws {
        let data = try JSONEncoder().encode(Snapshot(board: board, cursor: cursor))
        try FileManager.default.createDirectory(at: snapshotURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: snapshotURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: snapshotURL.path)
    }
}

/// Serializes all task state work off the main thread. The menu bar app owns one engine.
public actor TaskEngine {
    private let store: TaskStore

    public init(journal: TaskJournal = TaskJournal(),
                snapshotURL: URL = TaskJournal.defaultDirectory.appending(path: "tasks-v3.json"),
                ownerStatus: @escaping @Sendable (AgentProcessOwner) -> AgentOwnerStatus = { $0.status() },
                diagnostics: RecoveryDiagnostics? = nil) {
        store = TaskStore(journal: journal, snapshotURL: snapshotURL, ownerStatus: ownerStatus,
                          diagnostics: diagnostics)
    }

    public func ingest(now: Double) throws -> TaskStore.Change {
        try store.ingest(now: now)
    }

    public func reconcile(now: Double) throws -> TaskStore.Change {
        var change = try store.ingest(now: now)
        let recovered = try store.reconcile(now: now)
        change.accepted += recovered.accepted
        change.ended += recovered.ended
        return change
    }

    /// Events produced inside the app by adapters for agents without hooks.
    public func apply(_ events: [TaskEvent], now: Double) throws -> TaskStore.Change {
        guard !events.isEmpty else { return TaskStore.Change() }
        return try store.apply(events, now: now)
    }

    public func presentation(now: Double) -> TaskBoardPresentation {
        store.presentation(now: now)
    }

    public func board() -> TaskBoard {
        store.board
    }
}

import Foundation

// Task lifecycle core.
//
// A task is one user request: it begins with an explicit start signal from an
// agent and ends with an explicit end signal or when its exact owning process exits.
// Nothing here ends a task because time has passed. The only timer is the
// 15-second completion flash, which is presentation, not lifecycle.

/// What an active task is doing right now.
public enum TaskActivity: String, Codable, Sendable {
    case working, toolRunning, outputting, waiting

    var command: AgentLightCommand {
        switch self {
        case .working: .working
        case .toolRunning: .toolRunning
        case .outputting: .outputting
        case .waiting: .waiting
        }
    }
}

/// Why a task ended. Only user-visible endings flash.
public enum TaskEndReason: String, Codable, Sendable {
    /// The agent finished the request.
    case completed
    /// The user stopped the request. Shown exactly like completion.
    case interrupted
    /// The agent reported a failure.
    case failed
    /// The owning process exited or the session closed while the task was active.
    case abandoned
    /// A newer request started in the same session before this one reported an end.
    case superseded

    var flashes: Bool {
        switch self {
        case .completed, .interrupted, .failed: true
        case .abandoned, .superseded: false
        }
    }
}

/// A normalized signal produced by an agent adapter.
public enum TaskSignal: Equatable, Sendable, Codable {
    /// The user submitted a request. This is the only signal that starts a task.
    case begin
    /// Progress inside an already started task.
    case activity(TaskActivity)
    /// Progress from an agent that has no separate request signal (OpenCode, Hermes,
    /// OpenClaw, Antigravity, manual `event` commands). Starts a task when none is active.
    case implicitActivity(TaskActivity)
    /// The agent reported the end of the current task.
    case end(TaskEndReason)
    /// The agent session itself ended.
    case sessionEnded
}

public struct TaskEvent: Equatable, Sendable, Codable {
    public var provider: AgentProvider
    public var sessionID: String
    /// Provider task identity when the agent supplies one (Codex turn id).
    public var taskID: String?
    public var signal: TaskSignal
    /// When the agent emitted the signal, in seconds since 1970.
    /// For hooks this is the hook process start time, which preserves the
    /// agent's order even when hook processes finish out of order.
    public var at: Double
    public var owner: AgentProcessOwner?
    /// The task runs inside another agent's task. It shows as work but does not flash.
    public var nested: Bool
    public var transcriptPath: String?

    public init(provider: AgentProvider, sessionID: String, taskID: String? = nil, signal: TaskSignal,
                at: Double, owner: AgentProcessOwner? = nil, nested: Bool = false, transcriptPath: String? = nil) {
        self.provider = provider
        self.sessionID = sessionID
        self.taskID = taskID
        self.signal = signal
        self.at = at
        self.owner = owner
        self.nested = nested
        self.transcriptPath = transcriptPath
    }

    public var key: AgentSessionKey { AgentSessionKey(provider: provider, sessionID: sessionID) }
}

public struct ActiveTask: Codable, Equatable, Sendable {
    public var taskID: String?
    public var beganAt: Double
    public var lastEventAt: Double
    public var activity: TaskActivity
    public var owner: AgentProcessOwner?
    public var nested: Bool
    public var transcriptPath: String?
}

public struct SessionLedger: Codable, Equatable, Sendable {
    public var active: ActiveTask?
    /// Signals emitted at or before this time belong to tasks that already ended.
    public var lastEndedAt: Double = 0
    /// Most recent ended provider task ids, bounded.
    public var endedTaskIDs: [String] = []
    /// Last time any signal for this session was accepted or rejected.
    public var lastSeenAt: Double = 0
}

public struct TaskFlash: Codable, Equatable, Sendable {
    public var key: AgentSessionKey
    public var reason: TaskEndReason
    /// Wall-clock time the flash expires.
    public var until: Double
}

public struct TaskEnded: Equatable, Sendable {
    public let key: AgentSessionKey
    public let task: ActiveTask
    public let reason: TaskEndReason
    public let flashed: Bool
}

public struct TaskBoardPresentation: Equatable, Sendable {
    public let command: AgentLightCommand
    /// Wall-clock time at which the presentation changes without a new signal.
    public let nextChange: Double?

    public init(command: AgentLightCommand, nextChange: Double?) {
        self.command = command
        self.nextChange = nextChange
    }
}

public struct TaskBoard: Codable, Equatable, Sendable {
    public static let flashDuration: Double = 15
    /// Closed-session bookkeeping is forgotten after this long. Active tasks are never pruned.
    public static let ledgerRetention: Double = 7 * 24 * 3600
    static let endedTaskIDLimit = 32

    public private(set) var sessions: [AgentSessionKey: SessionLedger] = [:]
    public private(set) var flashes: [TaskFlash] = []

    public init() {}

    public var activeTasks: [AgentSessionKey: ActiveTask] {
        sessions.compactMapValues(\.active)
    }

    // MARK: Signals

    /// Applies one adapter signal. Returns the task that ended, if any, and whether anything changed.
    @discardableResult
    public mutating func apply(_ event: TaskEvent, now: Double) -> (changed: Bool, ended: [TaskEnded]) {
        let key = event.key
        var ledger = sessions[key] ?? SessionLedger()
        ledger.lastSeenAt = max(ledger.lastSeenAt, event.at)
        var ended: [TaskEnded] = []
        var changed = false
        defer {
            if changed || sessions[key] != nil || ledger.active != nil { sessions[key] = ledger }
        }

        switch event.signal {
        case .begin:
            if let id = event.taskID, ledger.endedTaskIDs.contains(id) { return (false, []) }
            // A start signal emitted before the latest accepted ending is a late delivery.
            if event.at < ledger.lastEndedAt { return (false, []) }
            if var active = ledger.active {
                if let id = event.taskID, active.taskID == id {
                    active.lastEventAt = max(active.lastEventAt, event.at)
                    ledger.active = active
                    return (false, [])
                }
                if event.at < active.beganAt { return (false, []) }
                ended.append(close(&ledger, key: key, reason: .superseded, at: event.at, now: now))
            }
            ledger.active = ActiveTask(taskID: event.taskID, beganAt: event.at, lastEventAt: event.at,
                activity: .working, owner: event.owner, nested: event.nested,
                transcriptPath: event.transcriptPath)
            endFlashesForNewWork(event)
            changed = true

        case .implicitActivity(let activity) where ledger.active == nil:
            if let id = event.taskID, ledger.endedTaskIDs.contains(id) { return (false, []) }
            if event.at < ledger.lastEndedAt { return (false, []) }
            ledger.active = ActiveTask(taskID: event.taskID, beganAt: event.at, lastEventAt: event.at,
                activity: activity, owner: event.owner, nested: event.nested,
                transcriptPath: event.transcriptPath)
            endFlashesForNewWork(event)
            changed = true

        case .activity(let activity), .implicitActivity(let activity):
            guard var active = ledger.active, matches(event, active) else { return (false, []) }
            let changedActivity = active.activity != activity
            active.activity = activity
            active.lastEventAt = max(active.lastEventAt, event.at)
            if active.owner == nil { active.owner = event.owner }
            if active.transcriptPath == nil { active.transcriptPath = event.transcriptPath }
            ledger.active = active
            changed = changedActivity

        case .end(let reason):
            guard let active = ledger.active, matches(event, active) else { return (false, []) }
            ended.append(close(&ledger, key: key, reason: reason, at: event.at, now: now))
            changed = true

        case .sessionEnded:
            if let active = ledger.active, event.at >= active.beganAt {
                ended.append(close(&ledger, key: key, reason: .abandoned, at: event.at, now: now))
                changed = true
            }
            ledger.lastEndedAt = max(ledger.lastEndedAt, event.at)
        }
        return (changed, ended)
    }

    /// Ends every active task whose owning process has exited. Unknown status keeps the task.
    @discardableResult
    public mutating func endTasks(now: Double, ownerStatus: (AgentProcessOwner) -> AgentOwnerStatus) -> [TaskEnded] {
        var ended: [TaskEnded] = []
        for (key, ledger) in sessions {
            guard let owner = ledger.active?.owner, ownerStatus(owner) == .exited else { continue }
            var updated = ledger
            ended.append(close(&updated, key: key, reason: .abandoned, at: now, now: now))
            sessions[key] = updated
        }
        return ended
    }

    // MARK: Presentation

    public mutating func presentation(now: Double) -> TaskBoardPresentation {
        prune(now: now)
        let active = sessions.values.compactMap(\.active)
        let nextChange = flashes.map(\.until).min()
        if active.contains(where: { $0.activity == .waiting }) {
            return .init(command: .waiting, nextChange: nextChange)
        }
        if flashes.contains(where: { $0.reason == .failed }) {
            return .init(command: .error, nextChange: nextChange)
        }
        if !flashes.isEmpty {
            return .init(command: .complete, nextChange: nextChange)
        }
        let command = active.map(\.activity.command).max { $0.priority < $1.priority } ?? .idle
        return .init(command: command, nextChange: nil)
    }

    /// Drops expired flashes and old bookkeeping for sessions without an active task.
    public mutating func prune(now: Double) {
        flashes.removeAll { $0.until <= now }
        sessions = sessions.filter { _, ledger in
            ledger.active != nil || now - max(ledger.lastSeenAt, ledger.lastEndedAt) < Self.ledgerRetention
        }
    }

    // MARK: Private

    /// A new request means the user has moved on: completion flashes end immediately and the
    /// light shows the current work. Progress inside already running tasks does not do this.
    private mutating func endFlashesForNewWork(_ event: TaskEvent) {
        guard !event.nested else { return }
        flashes.removeAll()
    }

    private func matches(_ event: TaskEvent, _ active: ActiveTask) -> Bool {
        if let id = event.taskID, let current = active.taskID, id != current { return false }
        return event.at >= active.beganAt
    }

    private mutating func close(_ ledger: inout SessionLedger, key: AgentSessionKey, reason: TaskEndReason,
                                at: Double, now: Double) -> TaskEnded {
        let task = ledger.active!
        ledger.active = nil
        ledger.lastEndedAt = max(ledger.lastEndedAt, at)
        if let id = task.taskID {
            ledger.endedTaskIDs.removeAll { $0 == id }
            ledger.endedTaskIDs.append(id)
            if ledger.endedTaskIDs.count > Self.endedTaskIDLimit {
                ledger.endedTaskIDs.removeFirst(ledger.endedTaskIDs.count - Self.endedTaskIDLimit)
            }
        }
        // An ending learned long after it happened is not replayed as a flash.
        let flashed = reason.flashes && !task.nested && now - at <= Self.flashDuration
        if flashed {
            flashes.removeAll { $0.key == key }
            flashes.append(TaskFlash(key: key, reason: reason, until: now + Self.flashDuration))
        }
        return TaskEnded(key: key, task: task, reason: reason, flashed: flashed)
    }
}

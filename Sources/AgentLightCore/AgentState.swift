public enum AgentProvider: String, Codable, CaseIterable, Sendable {
    case codex
    case claudeCode = "claude-code"
    case openCode = "opencode"
    case grokBuild = "grok-build"
    case hermes
    case openClaw = "openclaw"
    case antigravity
}

// Keep raw-valueless Codable synthesis so state-v2.json stays compatible ({"working":{}}).
public typealias AgentSessionStatus = AgentLightCommand

public struct AgentSessionKey: Codable, Hashable, Sendable {
    public let provider: AgentProvider
    public let sessionID: String

    public init(provider: AgentProvider, sessionID: String) {
        self.provider = provider
        self.sessionID = sessionID
    }
}

public struct AgentEvent: Equatable, Sendable {
    public let provider: AgentProvider
    public let sessionID: String
    public let status: AgentSessionStatus
    public let turnID: String?
    public var owner: AgentProcessOwner?

    public init(
        provider: AgentProvider,
        sessionID: String,
        status: AgentSessionStatus,
        turnID: String? = nil,
        owner: AgentProcessOwner? = nil
    ) {
        self.provider = provider
        self.sessionID = sessionID
        self.status = status
        self.turnID = turnID
        self.owner = owner
    }
}

public struct AgentSessionRecord: Codable, Equatable, Sendable {
    public var status: AgentSessionStatus
    public var updatedAt: Int64
    public var owner: AgentProcessOwner? = nil
}

public struct AgentStatePresentation: Equatable, Sendable {
    public let command: AgentLightCommand
    public let nextExpiration: Int64?
}

public struct AgentState: Codable, Equatable, Sendable {
    public static let completionRetention: Int64 = 15
    public static let activeRefreshInterval: Int64 = 60

    public var sessions: [AgentSessionKey: AgentSessionRecord]

    public init(sessions: [AgentSessionKey: AgentSessionRecord] = [:]) {
        self.sessions = sessions
    }

    public mutating func apply(_ event: AgentEvent, now: Int64) {
        _ = applyEvent(event, now: now)
    }

    @discardableResult
    public mutating func applyEvent(_ event: AgentEvent, now: Int64) -> Bool {
        let pruned = prune(now: now)
        let key = AgentSessionKey(provider: event.provider, sessionID: event.sessionID)
        if event.status == .idle {
            return (sessions.removeValue(forKey: key) != nil) || pruned
        }
        let previous = sessions[key]
        // Do not inherit a prior process owner when the new event has no verifiable owner.
        let owner = event.owner
        if event.status.isActive,
           let previous,
           previous.status == event.status,
           previous.owner == owner,
           now - previous.updatedAt < Self.activeRefreshInterval {
            return pruned
        }
        sessions[key] = AgentSessionRecord(status: event.status, updatedAt: now, owner: owner)
        return true
    }

    public mutating func presentation(now: Int64) -> AgentStatePresentation {
        var command: AgentLightCommand = .idle
        var nextExpiration: Int64?
        var expiredKeys: [AgentSessionKey] = []

        for (key, record) in sessions {
            if isExpired(record, now: now) {
                expiredKeys.append(key)
                continue
            }
            if record.status.priority > command.priority {
                command = record.status
            }
            if let expiry = expiration(for: record),
               nextExpiration.map({ expiry < $0 }) ?? true {
                nextExpiration = expiry
            }
        }
        for key in expiredKeys {
            sessions.removeValue(forKey: key)
        }
        return AgentStatePresentation(command: command, nextExpiration: nextExpiration)
    }

    public mutating func displayCommand(now: Int64) -> AgentLightCommand {
        presentation(now: now).command
    }

    @discardableResult
    public mutating func reconcileOwners(check: (AgentProcessOwner) -> AgentOwnerStatus) -> Int {
        var removedKeys: [AgentSessionKey] = []
        for (key, record) in sessions where record.status.isActive {
            if let owner = record.owner, check(owner) == .exited {
                removedKeys.append(key)
            }
        }
        for key in removedKeys {
            sessions.removeValue(forKey: key)
        }
        return removedKeys.count
    }

    @discardableResult
    private mutating func prune(now: Int64) -> Bool {
        var expiredKeys: [AgentSessionKey] = []
        for (key, record) in sessions where isExpired(record, now: now) {
            expiredKeys.append(key)
        }
        for key in expiredKeys {
            sessions.removeValue(forKey: key)
        }
        return !expiredKeys.isEmpty
    }

    private func isExpired(_ record: AgentSessionRecord, now: Int64) -> Bool {
        switch record.status {
        case .idle: true
        case .complete, .error: max(0, now - record.updatedAt) > Self.completionRetention
        case .working, .toolRunning, .outputting, .waiting: false
        }
    }

    private func expiration(for record: AgentSessionRecord) -> Int64? {
        switch record.status {
        case .complete, .error: record.updatedAt + Self.completionRetention + 1
        case .idle, .working, .toolRunning, .outputting, .waiting: nil
        }
    }
}

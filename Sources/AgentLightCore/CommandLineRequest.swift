public enum CommandLineRequest: Equatable, Sendable {
    case describe
    case send(AgentLightCommand)
    case hook(AgentProvider, String)
    case event(AgentEvent)
    case installIntegration(AgentProvider)

    public static func parse(_ arguments: [String]) throws -> CommandLineRequest {
        guard let command = arguments.first else { throw CommandLineError.missingCommand }

        switch command {
        case "describe" where arguments.count == 1: return .describe
        case "idle" where arguments.count == 1: return .send(.idle)
        case "working" where arguments.count == 1: return .send(.working)
        case "tool-running" where arguments.count == 1: return .send(.toolRunning)
        case "outputting" where arguments.count == 1: return .send(.outputting)
        case "waiting" where arguments.count == 1: return .send(.waiting)
        case "complete" where arguments.count == 1: return .send(.complete)
        case "error" where arguments.count == 1: return .send(.error)
        case "hook" where arguments.count == 3:
            guard let provider = AgentProvider(rawValue: arguments[1]),
                  provider == .codex || provider == .claudeCode || provider == .grokBuild
                    || provider == .antigravity else {
                throw CommandLineError.invalidProvider
            }
            return .hook(provider, arguments[2])
        case "event" where arguments.count == 4:
            guard let provider = AgentProvider(rawValue: arguments[1]) else {
                throw CommandLineError.invalidProvider
            }
            let status = try parseStatus(arguments[2])
            return .event(AgentEvent(provider: provider, sessionID: arguments[3], status: status))
        case "install-integration" where arguments.count == 2:
            guard let provider = AgentProvider(rawValue: arguments[1]) else { throw CommandLineError.invalidProvider }
            return .installIntegration(provider)
        default:
            throw CommandLineError.invalidCommand
        }
    }

    private static func parseStatus(_ value: String) throws -> AgentSessionStatus {
        switch value {
        case "idle": return .idle
        case "working": return .working
        case "tool-running": return .toolRunning
        case "outputting": return .outputting
        case "waiting": return .waiting
        case "complete": return .complete
        case "error": return .error
        default:
            throw CommandLineError.invalidCommand
        }
    }
}

public enum CommandLineError: Error, Equatable, CustomStringConvertible {
    case missingCommand
    case invalidCommand
    case invalidProvider

    public var description: String {
        switch self {
        case .missingCommand, .invalidCommand:
            return "usage: agent-light describe | idle | working | tool-running | outputting | waiting | complete | error | hook PROVIDER EVENT | event PROVIDER STATUS SESSION | install-integration PROVIDER"
        case .invalidProvider:
            return "provider must be codex, claude-code, opencode, grok-build, hermes, openclaw, antigravity, or research-pilot"
        }
    }
}

import Foundation

public enum HookEventError: Error, Equatable {
    case invalidPayload
}

/// Agent adapter for hook-based integrations. Translates one hook invocation into
/// a normalized task signal. Provider quirks belong here and nowhere else.
public enum HookEventMapper {
    /// - Parameters:
    ///   - at: when the agent emitted the hook (hook process start time).
    ///   - context: process facts captured by the hook process.
    public static func map(provider: AgentProvider, eventName: String, payload: Data,
                           at: Double = Date().timeIntervalSince1970,
                           context: AgentProcessContext = AgentProcessContext()) throws -> TaskEvent? {
        guard let signal = signal(provider: provider, eventName: eventName) else {
            return nil
        }
        guard let input = try? JSONDecoder().decode(HookInput.self, from: payload),
              let sessionID = input.resolvedSessionID, !sessionID.isEmpty else {
            throw HookEventError.invalidPayload
        }
        // Subagents report through their parent session; they cannot start or end it.
        if provider == .claudeCode, input.isSubagent { return nil }

        let resolved: TaskSignal
        switch (provider, eventName) {
        case (.antigravity, "Stop"):
            if input.hasError { resolved = .end(.failed) }
            else if input.fullyIdle == true { resolved = .end(.completed) }
            else if input.fullyIdle == false { resolved = .implicitActivity(.working) }
            else { return nil }
        case (.claudeCode, "Notification"), (.grokBuild, "Notification"):
            guard input.resolvedNotificationType == "agent_needs_input"
                    || input.resolvedNotificationType == "elicitation_dialog" else { return nil }
            resolved = .activity(.waiting)
        case (.codex, "UserPromptSubmit") where context.codexDesktopServer && CodexBackgroundPrompt.matches(payload):
            // Codex desktop generates suggestions in hidden temporary threads that use the user hooks.
            return nil
        default:
            resolved = signal
        }
        return TaskEvent(
            provider: provider,
            sessionID: sessionID,
            taskID: provider == .codex ? input.turnID.flatMap { $0.isEmpty ? nil : $0 } : nil,
            signal: resolved,
            at: at,
            owner: context.owner,
            nested: context.nested,
            transcriptPath: provider == .claudeCode || provider == .codex ? input.transcriptPath : nil
        )
    }

    public static func response(provider: AgentProvider, eventName: String) -> Data? {
        if provider == .codex, eventName == "Stop" {
            return Data("{}".utf8)
        }
        guard provider == .antigravity else { return nil }
        switch eventName {
        case "PreInvocation": return Data("{}".utf8)
        case "Stop": return Data(#"{"decision":"stop"}"#.utf8)
        default: return nil
        }
    }

    private static func signal(provider: AgentProvider, eventName: String) -> TaskSignal? {
        switch (provider, eventName) {
        case (.codex, "UserPromptSubmit"), (.claudeCode, "UserPromptSubmit"), (.grokBuild, "UserPromptSubmit"):
            return .begin
        case (.codex, "PreToolUse"):
            return .activity(.toolRunning)
        case (.codex, "PostToolUse"), (.claudeCode, "PreToolUse"), (.claudeCode, "PostToolUse"),
             (.grokBuild, "PreToolUse"), (.grokBuild, "PostToolUse"),
             (.grokBuild, "PostToolUseFailure"), (.grokBuild, "PermissionDenied"):
            return .activity(.working)
        case (.codex, "PermissionRequest"), (.claudeCode, "PermissionRequest"):
            return .activity(.waiting)
        case (.codex, "Stop"), (.claudeCode, "Stop"), (.grokBuild, "Stop"):
            return .end(.completed)
        case (.codex, "Interrupt"), (.claudeCode, "Interrupt"):
            return .end(.interrupted)
        case (.claudeCode, "StopFailure"), (.grokBuild, "StopFailure"):
            return .end(.failed)
        case (.codex, "SessionEnd"), (.claudeCode, "SessionEnd"), (.grokBuild, "SessionEnd"):
            return .sessionEnded
        case (.antigravity, "PreInvocation"):
            return .implicitActivity(.working)
        // Decided from the payload in map(_:).
        case (.antigravity, "Stop"), (.claudeCode, "Notification"), (.grokBuild, "Notification"):
            return .activity(.waiting)
        default:
            return nil
        }
    }
}

private struct HookInput: Decodable {
    let turnID: String?
    let sessionID: String?
    let camelCaseSessionID: String?
    let notificationType: String?
    let camelCaseNotificationType: String?
    let conversationID: String?
    let fullyIdle: Bool?
    let terminationReason: String?
    let error: String?
    let agentID: String?
    let transcriptPath: String?

    var resolvedSessionID: String? { sessionID ?? camelCaseSessionID ?? conversationID }
    var isSubagent: Bool { agentID?.isEmpty == false }
    var resolvedNotificationType: String? { notificationType ?? camelCaseNotificationType }
    var hasError: Bool {
        terminationReason == "error" || !(error ?? "").isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case turnID = "turn_id"
        case sessionID = "session_id"
        case camelCaseSessionID = "sessionId"
        case notificationType = "notification_type"
        case camelCaseNotificationType = "notificationType"
        case conversationID = "conversationId"
        case fullyIdle
        case terminationReason
        case error
        case agentID = "agent_id"
        case transcriptPath = "transcript_path"
    }
}

/// Codex desktop runs suggestion generation as hidden temporary turns that fire the
/// same UserPromptSubmit hook as user requests. Current hooks do not expose the thread
/// source, so these turns are recognized by their temporary thread (no transcript) and
/// their fixed prompt templates. If the templates change, such turns light the keyboard
/// briefly; they still end normally with their Stop hook.
enum CodexBackgroundPrompt {
    static let templates = [
        "# Overview\n\nGenerate 0 to 3 hyperpersonalized suggestions for what this user can do with Codex in this ",
        "You are an expert at upholding safety and compliance standards for Codex ambient suggestions.",
    ]

    static func matches(_ payload: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              object["transcript_path"] is NSNull,
              let prompt = object["prompt"] as? String else { return false }
        return templates.contains { prompt.hasPrefix($0) }
    }
}

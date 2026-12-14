import Foundation
import Testing
@testable import AgentLightCore

private func map(_ provider: AgentProvider, _ name: String, _ json: String,
                 context: AgentProcessContext = AgentProcessContext()) throws -> TaskEvent? {
    try HookEventMapper.map(provider: provider, eventName: name, payload: Data(json.utf8), at: 42, context: context)
}

@Test("Grok Build accepts its camel-case hook payload")
func grokBuildCamelCasePayload() throws {
    let event = try #require(try map(.grokBuild, "UserPromptSubmit", #"{"sessionId":"grok-session"}"#))
    #expect(event.sessionID == "grok-session")
    #expect(event.signal == .begin)
}

@Test("Codex hooks map to task signals with their turn identity")
func codexHookMapping() throws {
    let payload = #"{"session_id":"codex-1","turn_id":"turn"}"#
    #expect(try map(.codex, "UserPromptSubmit", payload)?.signal == .begin)
    #expect(try map(.codex, "PreToolUse", payload)?.signal == .activity(.toolRunning))
    #expect(try map(.codex, "PermissionRequest", payload)?.signal == .activity(.waiting))
    #expect(try map(.codex, "PostToolUse", payload)?.signal == .activity(.working))
    #expect(try map(.codex, "Stop", payload)?.signal == .end(.completed))
    #expect(try map(.codex, "Interrupt", payload)?.signal == .end(.interrupted))
    #expect(try map(.codex, "SessionEnd", payload)?.signal == .sessionEnded)
    #expect(try map(.codex, "Stop", payload)?.taskID == "turn")
    #expect(try map(.codex, "Stop", payload)?.at == 42)
    #expect(HookEventMapper.response(provider: .codex, eventName: "Stop") == Data("{}".utf8))
}

@Test("process context is carried into the event")
func processContext() throws {
    let owner = AgentProcessOwner(pid: 9, startedSeconds: 1, startedMicroseconds: 2)
    let event = try map(.claudeCode, "UserPromptSubmit", #"{"session_id":"c","transcript_path":"/t.jsonl"}"#,
                        context: AgentProcessContext(owner: owner, nested: true))
    #expect(event?.owner == owner)
    #expect(event?.nested == true)
    #expect(event?.transcriptPath == "/t.jsonl")
    #expect(event?.taskID == nil)
}

@Test("Claude hooks map to task signals; only input-needed notifications wait; subagents are ignored")
func claudeHookMapping() throws {
    let payload = #"{"session_id":"claude-1"}"#
    #expect(try map(.claudeCode, "Notification", #"{"session_id":"c","notification_type":"agent_needs_input"}"#)?.signal
            == .activity(.waiting))
    #expect(try map(.claudeCode, "Notification", #"{"session_id":"c","notification_type":"auth_success"}"#) == nil)
    #expect(try map(.claudeCode, "UserPromptSubmit", payload)?.signal == .begin)
    #expect(try map(.claudeCode, "PostToolUse", payload)?.signal == .activity(.working))
    #expect(try map(.claudeCode, "PermissionRequest", payload)?.signal == .activity(.waiting))
    #expect(try map(.claudeCode, "Stop", payload)?.signal == .end(.completed))
    #expect(try map(.claudeCode, "StopFailure", payload)?.signal == .end(.failed))
    #expect(try map(.claudeCode, "SessionEnd", payload)?.signal == .sessionEnded)
    #expect(try map(.claudeCode, "Stop", #"{"session_id":"c","agent_id":"sub"}"#) == nil)
    #expect(try map(.claudeCode, "Notification",
                    #"{"session_id":"c","agent_id":"sub","notification_type":"agent_needs_input"}"#) == nil)
}

@Test("Antigravity hooks start work implicitly and end from the stop payload")
func antigravityHookMapping() throws {
    #expect(try map(.antigravity, "PreInvocation", #"{"conversationId":"a"}"#)?.signal == .implicitActivity(.working))
    #expect(try map(.antigravity, "Stop", #"{"conversationId":"a","fullyIdle":false,"error":""}"#)?.signal
            == .implicitActivity(.working))
    #expect(try map(.antigravity, "Stop", #"{"conversationId":"a","fullyIdle":true,"error":""}"#)?.signal
            == .end(.completed))
    #expect(try map(.antigravity, "Stop", #"{"conversationId":"a","fullyIdle":true,"terminationReason":"error","error":"x"}"#)?.signal
            == .end(.failed))
}

@Test("Antigravity hooks return non-invasive responses required by Google")
func antigravityHookResponses() throws {
    let invocation = try #require(HookEventMapper.response(provider: .antigravity, eventName: "PreInvocation"))
    let stop = try #require(HookEventMapper.response(provider: .antigravity, eventName: "Stop"))
    #expect(try JSONSerialization.jsonObject(with: invocation) as? [String: String] == [:])
    #expect((try JSONSerialization.jsonObject(with: stop) as? [String: String])?["decision"] == "stop")
}

@Test("Codex desktop suggestion turns do not start tasks; ordinary temporary turns do")
func codexBackgroundSuggestions() throws {
    let desktop = AgentProcessContext(codexDesktopServer: true)
    for prefix in CodexBackgroundPrompt.templates {
        let fields: [String: Any] = ["session_id": "s", "turn_id": "t", "prompt": prefix + "private",
                                     "transcript_path": NSNull()]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        #expect(try map(.codex, "UserPromptSubmit", json, context: desktop) == nil)
        #expect(try map(.codex, "UserPromptSubmit", json)?.signal == .begin) // CLI, not the desktop server
    }
    let ordinary = #"{"session_id":"s","turn_id":"t","prompt":"fix the bug","transcript_path":null}"#
    #expect(try map(.codex, "UserPromptSubmit", ordinary, context: desktop)?.signal == .begin)
    let saved = ##"{"session_id":"s","turn_id":"t","prompt":"# Overview\n\nGenerate 0 to 3 hyperpersonalized suggestions for what this user can do with Codex in this x","transcript_path":"/r.jsonl"}"##
    #expect(try map(.codex, "UserPromptSubmit", saved, context: desktop)?.signal == .begin)
}

@Test("unknown hooks are ignored and malformed payloads are rejected")
func unknownAndMalformedHooks() throws {
    #expect(try map(.codex, "Unrelated", #"{"session_id":"one"}"#) == nil)
    #expect(throws: HookEventError.invalidPayload) {
        try map(.codex, "Stop", "{}")
    }
}

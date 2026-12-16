import Testing
@testable import AgentLightCore

@Test("status commands map to wire commands")
func statusCommands() throws {
    #expect(try CommandLineRequest.parse(["working"]) == .send(.working))
    #expect(try CommandLineRequest.parse(["tool-running"]) == .send(.toolRunning))
    #expect(try CommandLineRequest.parse(["outputting"]) == .send(.outputting))
    #expect(try CommandLineRequest.parse(["waiting"]) == .send(.waiting))
    #expect(try CommandLineRequest.parse(["complete"]) == .send(.complete))
    #expect(try CommandLineRequest.parse(["idle"]) == .send(.idle))
}

@Test("commands unsupported by the safe BLE report are not advertised")
func unsupportedLegacyCommands() {
    #expect(throws: CommandLineError.invalidCommand) {
        try CommandLineRequest.parse(["progress", "3"])
    }
    #expect(throws: CommandLineError.invalidCommand) {
        try CommandLineRequest.parse(["color", "0C2238"])
    }
    #expect(throws: CommandLineError.invalidCommand) {
        try CommandLineRequest.parse(["heartbeat"])
    }
}

@Test("hook and explicit agent events identify their provider and session")
func agentEvents() throws {
    #expect(try CommandLineRequest.parse(["hook", "codex", "Stop"]) == .hook(.codex, "Stop"))
    #expect(try CommandLineRequest.parse(["hook", "antigravity", "PreInvocation"])
            == .hook(.antigravity, "PreInvocation"))
    #expect(try CommandLineRequest.parse(["event", "opencode", "working", "session-1"])
            == .event(provider: .openCode, sessionID: "session-1", signal: .implicitActivity(.working)))
    #expect(try CommandLineRequest.parse(["event", "codex", "outputting", "session-2"])
            == .event(provider: .codex, sessionID: "session-2", signal: .implicitActivity(.outputting)))
    #expect(try CommandLineRequest.parse(["event", "hermes", "complete", "s"])
            == .event(provider: .hermes, sessionID: "s", signal: .end(.completed)))
    #expect(try CommandLineRequest.parse(["event", "hermes", "idle", "s"])
            == .event(provider: .hermes, sessionID: "s", signal: .sessionEnded))
    #expect(throws: CommandLineError.invalidCommand) {
        try CommandLineRequest.parse(["event", "opencode", "progress", "session-1", "4"])
    }
}

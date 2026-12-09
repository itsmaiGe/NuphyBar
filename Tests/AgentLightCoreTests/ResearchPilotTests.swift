import Foundation
import Testing
@testable import AgentLightCore

private let pilotSession = "33333333-3333-4333-8333-333333333333"

private actor PilotAPI {
    let mode: String
    private var identities = 0
    init(_ mode: String) { self.mode = mode }

    func fetch(_ request: URLRequest) throws -> Data {
        #expect(request.url?.host == "127.0.0.1")
        #expect(request.value(forHTTPHeaderField: "x-pipilot-instance-token") == String(repeating: "a", count: 64))
        if mode == "offline" { throw URLError(.cannotConnectToHost) }
        let object: [String: Any]
        if request.url?.path == "/instance/v1/identity" {
            identities += 1
            object = [
                "protocol": mode == "protocol" ? 3 : 2, "daemonProtocol": 2,
                "instanceId": "instance", "appEpoch": "app",
                "components": [["name": "daemon", "epoch": mode == "restart" && identities > 1 ? "other" : "daemon"]],
            ]
        } else {
            #expect(request.url?.path == "/instance/v1/mobile/api/agents")
            let header = try #require(request.value(forHTTPHeaderField: "x-pipilot-binding"))
            let binding = try #require(Data(base64Encoded: header))
            let value = try JSONSerialization.jsonObject(with: binding) as? [String: Any]
            #expect(value?["daemonEpoch"] as? String == "daemon")
            var agent: [String: Any] = ["agent": "pi", "sessionId": pilotSession,
                "running": true, "busy": mode != "idle", "starting": false, "dormant": false]
            switch mode {
            case "approval": agent["approval"] = ["question": "opaque"]
            case "input": agent["pendingInputs"] = [["text": "opaque"]]
            case "compacting":
                agent["busy"] = false
                agent["compacting"] = ["strategy": "summary"]
            case "starting": agent["starting"] = true
            case "dormant": agent["dormant"] = true
            case "error": agent["error"] = "fixture"
            case "unknown": agent.removeValue(forKey: "busy")
            default: break
            }
            object = ["agents": [agent, ["agent": "codex", "running": true]]]
        }
        return try JSONSerialization.data(withJSONObject: object)
    }
}

private func pilotHome() throws -> URL {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let directory = home.appending(path: ".pipilot")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let connection: [String: Any] = [
        "version": 1, "instanceId": "instance", "appEpoch": "app", "port": 9123,
        "token": String(repeating: "a", count: 64),
    ]
    try JSONSerialization.data(withJSONObject: connection).write(to: directory.appending(path: "local-connection.json"))
    try JSONSerialization.data(withJSONObject: ["pid": ProcessInfo.processInfo.processIdentifier])
        .write(to: directory.appending(path: "host-control.json"))
    try IntegrationInstaller(homeURL: home, helperPath: "/fixture/agent-light").install(.researchPilot)
    return home
}

@Test("Research Pilot maps only observed PI activity", arguments: [
    "working", "idle", "approval", "input", "compacting", "starting", "dormant", "error",
])
func researchPilotClientStates(mode: String) async throws {
    let home = try pilotHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let api = PilotAPI(mode)
    let client = ResearchPilotClient(home: home, fetch: { try await api.fetch($0) })
    let snapshot = try #require(await client.snapshot())
    #expect(snapshot.owner?.pid == ProcessInfo.processInfo.processIdentifier)
    #expect(snapshot.scope == "instance:app")
    #expect(!snapshot.announceEndings)
    #expect(snapshot.activities.count == (mode == "dormant" ? 0 : 1))
    switch mode {
    case "idle": #expect(snapshot.activities[pilotSession] == .idle)
    case "approval": #expect(snapshot.activities[pilotSession] == .waiting)
    case "starting": #expect(snapshot.activities[pilotSession] == .unavailable)
    case "error": #expect(snapshot.activities[pilotSession] == .failed)
    case "dormant": break
    default: #expect(snapshot.activities[pilotSession] == .working)
    }
}

@Test("Research Pilot rejects unavailable, changed and unsupported observations",
    arguments: ["offline", "restart", "protocol", "unknown"])
func researchPilotUnknownEvidence(mode: String) async throws {
    let home = try pilotHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let api = PilotAPI(mode)
    let client = ResearchPilotClient(home: home, fetch: { try await api.fetch($0) })
    #expect(await client.snapshot() == nil)
}

@Test("Research Pilot integration can be removed without rewriting its settings")
func researchPilotIntegrationToggle() async throws {
    let home = try pilotHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let connection = home.appending(path: ".pipilot/local-connection.json")
    let before = try Data(contentsOf: connection)
    let installer = IntegrationInstaller(homeURL: home, helperPath: "/fixture/agent-light")
    #expect(installer.isReady(.researchPilot))
    try installer.uninstall(.researchPilot)
    #expect(!installer.isInstalled(.researchPilot))
    let client = ResearchPilotClient(home: home, fetch: { _ in
        Issue.record("disabled integration attempted a request")
        throw URLError(.cancelled)
    })
    #expect(await client.snapshot()?.enabled == false)
    #expect(try Data(contentsOf: connection) == before)
}

@Test("Research Pilot idle opens stay idle and active work survives days before completing once")
func researchPilotLifecycle() throws {
    let owner = AgentProcessOwner(pid: 42, startedSeconds: 1, startedMicroseconds: 0)
    func snapshot(_ activity: ResearchPilotActivity) -> ResearchPilotSnapshot {
        ResearchPilotSnapshot(scope: "pilot", activities: ["session": activity], owner: owner)
    }
    var state = AgentState()
    state.reconcileResearchPilot(snapshot(.idle), now: 0)
    #expect(state.sessions.isEmpty)
    state.reconcileResearchPilot(snapshot(.working), now: 1)
    #expect(state.displayCommand(now: 90 * 24 * 3600) == .working)
    state.reconcileResearchPilot(snapshot(.unavailable), now: 90 * 24 * 3600)
    #expect(state.displayCommand(now: 90 * 24 * 3600) == .working)
    state.reconcileResearchPilot(snapshot(.waiting), now: 90 * 24 * 3600)
    #expect(state.displayCommand(now: 90 * 24 * 3600) == .waiting)
    state.reconcileResearchPilot(snapshot(.idle), now: 90 * 24 * 3600 + 1)
    #expect(state.displayCommand(now: 90 * 24 * 3600 + 2) == .complete)
    state.reconcileResearchPilot(snapshot(.idle), now: 90 * 24 * 3600 + 30)
    #expect(state.displayCommand(now: 90 * 24 * 3600 + 30) == .idle)
    state.reconcileResearchPilot(snapshot(.idle), now: 90 * 24 * 3600 + 31)
    #expect(state.sessions.isEmpty)
}

@Test("Research Pilot cleanup retains native tasks and clears work after its exact owner exits")
func researchPilotOwnerAndScope() {
    let owner = AgentProcessOwner(pid: 42, startedSeconds: 1, startedMicroseconds: 0)
    var state = AgentState()
    let native = AgentSessionKey(provider: .codex, sessionID: "native")
    state.apply(.init(provider: .codex, sessionID: "native", status: .working), now: 1)
    state.reconcileResearchPilot(.init(scope: "pilot", activities: ["session": .working], owner: owner), now: 1)
    #expect(state.reconcileOwners(check: { _ in .exited }) == 1)
    #expect(state.sessions[native]?.status == .working)
    state.reconcileResearchPilot(.init(scope: "pilot", activities: ["session": .working]), now: 2)
    state.reconcileResearchPilot(.init(scope: "", activities: [:], enabled: false), now: 3)
    #expect(state.sessions.count == 1)
    #expect(state.sessions[native]?.status == .working)
}

@Test("Research Pilot startup can restore idle without replaying an old completion")
func researchPilotStartupRestore() {
    var state = AgentState()
    state.reconcileResearchPilot(.init(scope: "pilot", activities: ["session": .working]), now: 1)
    state.reconcileResearchPilot(.init(scope: "pilot", activities: ["session": .idle], announceEndings: false), now: 100_000)
    #expect(state.sessions.isEmpty)
    #expect(state.displayCommand(now: 100_000) == .idle)
}

@Test("inspect the running local Research Pilot without writing task state",
    .enabled(if: ProcessInfo.processInfo.environment["NUPHYBAR_RESEARCH_PILOT_LIVE"] == "1"))
func researchPilotLiveObservation() async throws {
    let home = try pilotHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let real = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".pipilot")
    for name in ["local-connection.json", "host-control.json"] {
        try Data(contentsOf: real.appending(path: name))
            .write(to: home.appending(path: ".pipilot").appending(path: name), options: .atomic)
    }
    let snapshot = try #require(await ResearchPilotClient(home: home).snapshot())
    #expect(snapshot.enabled)
    #expect(snapshot.owner?.status() == .alive)
}

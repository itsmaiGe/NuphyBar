import Foundation
import Testing
@testable import AgentLightCore

@Test("state persists across short-lived hook helper processes")
func statePersistsAcrossInstances() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let url = directory.appending(path: "state.json")
    defer { try? FileManager.default.removeItem(at: directory) }

    let first = AgentStateFile(url: url)
    #expect(try first.apply(.init(provider: .codex, sessionID: "one", status: .working), now: 100)
            == .working)

    let second = AgentStateFile(url: url)
    #expect(try second.apply(.init(provider: .claudeCode, sessionID: "two", status: .complete), now: 101)
            == nil)

    let snapshot = try second.load()
    #expect(snapshot.sessions.count == 2)
}

@Test("repeated lifecycle events are coalesced instead of resending BLE frames")
func repeatedEventsAreCoalesced() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = AgentStateFile(url: directory.appending(path: "state.json"))

    #expect(try file.apply(.init(provider: .codex, sessionID: "one", status: .working), now: 100)
            == .working)
    #expect(try file.apply(.init(provider: .codex, sessionID: "one", status: .working), now: 101)
            == nil)
}

@Test("a missing state file starts empty")
func missingStateStartsEmpty() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }

    let file = AgentStateFile(url: directory.appending(path: "state.json"))
    #expect(try file.load() == AgentState())
}

@Test("ending one session preserves other active sessions")
func endingOneSessionPreservesOthers() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = AgentStateFile(url: directory.appending(path: "state.json"))

    _ = try file.apply(.init(provider: .codex, sessionID: "one", status: .working), now: 100)
    _ = try file.apply(.init(provider: .claudeCode, sessionID: "two", status: .waiting), now: 101)

    _ = try file.apply(.init(provider: .codex, sessionID: "one", status: .idle), now: 102)

    #expect(try file.load().sessions.count == 1)
}

@Test("a damaged state file is reported and preserved")
func damagedStateIsPreserved() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let url = directory.appending(path: "state.json")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("not-json".utf8).write(to: url)

    let file = AgentStateFile(url: url)
    #expect(throws: AgentStateFileError.self) {
        try file.apply(.init(provider: .codex, sessionID: "one", status: .working), now: 100)
    }
    #expect(try Data(contentsOf: url) == Data("not-json".utf8))
}

@Test("duplicate active events skip rewriting the state file")
func duplicateActiveEventsSkipRewrite() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = AgentStateFile(url: directory.appending(path: "state.json"))

    let first = try file.recordDetailed(.init(provider: .claudeCode, sessionID: "s1", status: .working), now: 100)
    #expect(first.persisted)
    let firstSnap = try #require(try file.loadSnapshot(ifChangedFrom: nil))

    let dup = try file.recordDetailed(.init(provider: .claudeCode, sessionID: "s1", status: .working), now: 105)
    #expect(!dup.persisted)
    #expect(try file.loadSnapshot(ifChangedFrom: firstSnap.stamp) == nil)

    // After the 60-second heartbeat throttle, duplicate active events refresh updatedAt.
    let heartbeat = try file.recordDetailed(.init(provider: .claudeCode, sessionID: "s1", status: .working), now: 165)
    #expect(heartbeat.persisted)
    #expect(try file.load().sessions[.init(provider: .claudeCode, sessionID: "s1")]?.updatedAt == 165)
}

@Test("an event without an owner clears a stale prior process owner instead of inheriting it")
func unownedEventClearsPreviousOwner() throws {
    var state = AgentState()
    let oldOwner = AgentProcessOwner(pid: 12345, startedSeconds: 10, startedMicroseconds: 20)
    state.apply(.init(provider: .codex, sessionID: "s1", status: .working, owner: oldOwner), now: 100)
    let key = AgentSessionKey(provider: .codex, sessionID: "s1")
    #expect(state.sessions[key]?.owner == oldOwner)

    let changed = state.applyEvent(.init(provider: .codex, sessionID: "s1", status: .working, owner: nil), now: 105)
    #expect(changed)
    #expect(state.sessions[key]?.owner == nil)
}

@Test("process owner matching recognizes Codex and managed Claude binaries")
func processOwnerExecutableMatching() {
    let home = URL(fileURLWithPath: "/Users/tester")
    #expect(AgentProcessOwner.matchesExecutable(URL(fileURLWithPath: "/opt/homebrew/bin/codex"), provider: .codex, home: home))
    #expect(AgentProcessOwner.matchesExecutable(URL(fileURLWithPath: "/Users/tester/.local/share/claude/versions/2.1.12"), provider: .claudeCode, home: home))
    #expect(!AgentProcessOwner.matchesExecutable(URL(fileURLWithPath: "/usr/local/bin/2.1.12"), provider: .claudeCode, home: home))
    #expect(AgentProcessOwner(pid: getpid(), startedSeconds: 0, startedMicroseconds: 0).status() == .exited)
}

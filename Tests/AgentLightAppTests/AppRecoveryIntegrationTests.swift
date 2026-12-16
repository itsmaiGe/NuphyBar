import AgentLightCore
import AgentLightHID
import AppKit
import Darwin
import Foundation
import Testing
@testable import AgentLightApp

private actor RecordingKeyboard: KeyboardControlling {
    private(set) var commands: [AgentLightCommand] = []
    private let idleSentFlag = TestClock<Bool>(false)
    var sentIdleOnTermination: Bool { idleSentFlag.read() }
    func connectionStates() -> AsyncStream<NuPhyHIDConnectionState> { AsyncStream { $0.finish() } }
    func refresh() {}
    func rebuildSession() {}
    func send(_ command: AgentLightCommand, connection: HIDConnectionIdentity) throws { commands.append(command) }
    nonisolated func sendIdleBestEffort() { idleSentFlag.set(true) }
}

private final class TestClock<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func read() -> Value { lock.withLock { value } }
    func set(_ next: Value) { lock.withLock { value = next } }
}

private func profile(for productName: String) -> NuPhyHIDDeviceProfile {
    switch productName {
    case "NuPhy Halo75 V2 NuphyBar": .halo75V2USB
    case "AULA-F99Pro 5.0": .aulaF99ProBluetooth
    case "NuPhy Air60 V2-1": .air60V2Bluetooth
    default: .halo75V2Bluetooth
    }
}

/// A temporary journal and an app wired to it, without background monitors.
@MainActor
private struct Harness {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let clock = TestClock<Double>(100)
    let uptime = TestClock<TimeInterval>(0)
    let owners = TestClock<AgentOwnerStatus>(.alive)
    let keyboard = RecordingKeyboard()
    let journal: TaskJournal
    let app: AppModel

    init(lifecycleCenter: NotificationCenter? = nil) {
        journal = TaskJournal(url: folder.appending(path: "events.ndjson"))
        let owners = owners
        let engine = TaskEngine(journal: journal, snapshotURL: folder.appending(path: "tasks.json"),
                                ownerStatus: { _ in owners.read() })
        let clock = clock, uptime = uptime
        app = AppModel(keyboard: keyboard, engine: engine, checkAccess: { .granted },
                       now: { clock.read() }, uptime: { uptime.read() }, diagnostics: RecoveryDiagnostics(),
                       startMonitoring: false, lifecycleCenter: lifecycleCenter)
    }

    func append(_ provider: AgentProvider, _ session: String, turn: String? = nil, _ signal: TaskSignal,
                at: Double, owner: AgentProcessOwner? = nil, transcript: String? = nil) throws {
        try journal.append(TaskEvent(provider: provider, sessionID: session, taskID: turn, signal: signal, at: at,
                                     owner: owner, transcriptPath: transcript))
    }

    func connect(_ productName: String = "NuPhy Halo75 V2-1") {
        app.handleKeyboardConnection(.connected(productName: productName, profile: profile(for: productName),
            delivery: .ready(HIDConnectionIdentity(sessionID: UUID(), deviceID: 1))))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    func waitForCommands(_ count: Int) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline {
            if await keyboard.commands.count >= count, app.deliveryState.inFlight == nil { return }
            await Task.yield()
        }
        Issue.record("the app did not send expected \(count) commands; got \(await keyboard.commands)")
    }

    func settle() async {
        try? await Task.sleep(for: .milliseconds(60))
    }
}

@MainActor
@Test("five-second reconciliation renews Halo USB while Bluetooth stays quiet", arguments: [
    "NuPhy Halo75 V2 NuphyBar", "NuPhy Halo75 V2-1", "NuPhy Air60 V2-1",
])
func appRenewsOnlyHaloUSB(productName: String) async throws {
    let h = Harness()
    defer { h.cleanUp() }
    try h.append(.codex, "long-task", turn: "t", .begin, at: 1)
    h.connect(productName)
    await h.waitForCommands(1)
    h.uptime.set(301)
    h.app.applyAgentStateIfChanged()
    if productName == "NuPhy Halo75 V2 NuphyBar" {
        await h.waitForCommands(2)
        #expect(await h.keyboard.commands == [.working, .working])
    } else {
        await h.settle()
        #expect(await h.keyboard.commands == [.working])
    }
}

@MainActor
@Test("an ending that happened while disconnected is delivered as idle on reconnect, without an old flash",
      arguments: ["NuPhy Halo75 V2-1", "AULA-F99Pro 5.0"])
func appRestoresLatestState(productName: String) async throws {
    let h = Harness()
    defer { h.cleanUp() }
    try h.append(.codex, "test", turn: "t", .begin, at: 1)
    h.connect(productName)
    await h.waitForCommands(1)
    h.app.handleKeyboardConnection(.disconnected)
    try h.append(.codex, "test", turn: "t", .end(.completed), at: 50)
    h.connect(productName)
    if productName == "AULA-F99Pro 5.0" {
        // AULA returns to its stock effect by itself; nothing is sent for idle.
        await h.settle()
        #expect(await h.keyboard.commands == [.working])
    } else {
        await h.waitForCommands(2)
        #expect(await h.keyboard.commands == [.working, .idle])
    }
}

@MainActor
@Test("R5: each completion flashes green for 15 seconds, then the remaining work shows red again")
func parallelCompletionFlashes() async throws {
    let h = Harness()
    defer { h.cleanUp() }
    try h.append(.codex, "long", turn: "a", .begin, at: 99)
    try h.append(.claudeCode, "short", .begin, at: 99)
    h.connect()
    await h.waitForCommands(1)
    try h.append(.claudeCode, "short", .end(.completed), at: 100)
    h.app.applyAgentStateIfChanged()
    await h.waitForCommands(2)
    h.clock.set(115)
    h.app.applyAgentStateIfChanged()
    await h.waitForCommands(3)
    #expect(await h.keyboard.commands == [.working, .complete, .working])
}

@MainActor
@Test("a Claude Stop hook completes the task without any transcript evidence")
func claudeStopIsAuthoritative() async throws {
    let h = Harness()
    defer { h.cleanUp() }
    try h.append(.claudeCode, "c", .begin, at: 99, transcript: "/nonexistent.jsonl")
    h.connect()
    await h.waitForCommands(1)
    try h.append(.claudeCode, "c", .end(.completed), at: 100)
    h.app.applyAgentStateIfChanged()
    await h.waitForCommands(2)
    h.clock.set(115)
    h.app.applyAgentStateIfChanged()
    await h.waitForCommands(3)
    #expect(await h.keyboard.commands == [.working, .complete, .idle])
}

@MainActor
@Test("R6: an exited owning process ends its active task")
func exitedOwnerEndsTask() async throws {
    let h = Harness()
    defer { h.cleanUp() }
    try h.append(.codex, "crashed", turn: "t", .begin, at: 99,
                 owner: AgentProcessOwner(pid: 99999, startedSeconds: 1, startedMicroseconds: 1))
    h.connect()
    await h.waitForCommands(1)
    h.owners.set(.exited)
    h.app.applyAgentStateIfChanged()
    await h.waitForCommands(2)
    #expect(await h.keyboard.commands == [.working, .idle])
}

@MainActor
@Test("R1/R7: an automation turn without a user request never lights the keyboard")
func automationStaysIdle() async throws {
    let h = Harness()
    defer { h.cleanUp() }
    h.connect()
    await h.waitForCommands(1)
    for (offset, signal) in [TaskSignal.activity(.toolRunning), .activity(.working), .end(.completed)].enumerated() {
        try h.append(.codex, "automation", turn: "heartbeat", signal, at: 99 + Double(offset) / 10)
    }
    h.app.applyAgentStateIfChanged()
    await h.settle()
    #expect(await h.keyboard.commands == [.idle])
}

@MainActor
@Test("app termination sends best-effort idle when keyboard is connected and ready")
func terminationSendsIdle() async {
    let h = Harness()
    defer { h.cleanUp() }
    h.connect()
    h.app.prepareForTermination()
    #expect(await h.keyboard.sentIdleOnTermination)
}

@MainActor
@Test("no NuPhy write happens while the Mac sleeps; the latest state is sent after wake")
func noWritesWhileSleeping() async throws {
    let center = NotificationCenter()
    let h = Harness(lifecycleCenter: center)
    defer { h.cleanUp() }
    h.connect()
    await h.waitForCommands(1)
    center.post(name: NSWorkspace.willSleepNotification, object: nil)
    // A dark-wake request reports work while the system is asleep.
    try h.append(.codex, "s", turn: "t", .begin, at: 100)
    h.app.applyAgentStateIfChanged()
    await h.settle()
    #expect(await h.keyboard.commands == [.idle])
    center.post(name: NSWorkspace.didWakeNotification, object: nil)
    h.connect()
    await h.waitForCommands(2)
    #expect(await h.keyboard.commands == [.idle, .working])
}

@MainActor
@Test("quitting never sends the AULA factory-effect report")
func terminationSkipsAULAIdle() async {
    let h = Harness()
    defer { h.cleanUp() }
    h.connect("AULA-F99Pro 5.0")
    h.app.prepareForTermination()
    #expect(await h.keyboard.sentIdleOnTermination == false)
}

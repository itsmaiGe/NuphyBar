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

@MainActor
@Test("five-second reconciliation renews Halo USB while Bluetooth stays quiet", arguments: [
    "NuPhy Halo75 V2 NuphyBar", "NuPhy Halo75 V2-1", "NuPhy Air60 V2-1",
])
func appRenewsOnlyHaloUSB(productName: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = AgentStateFile(url: folder.appending(path: "state.json"))
    _ = try file.apply(.init(provider: .codex, sessionID: "long-task", status: .working), now: 1)
    let keyboard = RecordingKeyboard()
    let clock = TestClock<TimeInterval>(0)
    let app = AppModel(keyboard: keyboard, stateFile: file, checkAccess: { .granted },
        now: { 100 }, uptime: { clock.read() }, diagnostics: RecoveryDiagnostics(), startMonitoring: false)
    app.handleKeyboardConnection(.connected(productName: productName, profile: profile(for: productName),
        delivery: .ready(HIDConnectionIdentity(sessionID: UUID(), deviceID: 1))))
    await waitForCommands(1, keyboard: keyboard)
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while app.deliveryState.inFlight != nil, ContinuousClock.now < deadline { await Task.yield() }
    #expect(app.deliveryState.inFlight == nil)
    clock.set(301)
    app.applyAgentStateIfChanged()
    if productName == "NuPhy Halo75 V2 NuphyBar" {
        await waitForCommands(2, keyboard: keyboard)
        #expect(await keyboard.commands == [.working, .working])
    } else {
        try? await Task.sleep(for: .milliseconds(40))
        #expect(app.deliveryState.inFlight == nil)
        #expect(await keyboard.commands == [.working])
    }
}

@MainActor
private func waitForCommands(_ count: Int, keyboard: RecordingKeyboard) async {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while ContinuousClock.now < deadline {
        if await keyboard.commands.count >= count { return }
        await Task.yield()
    }
    Issue.record("the app did not send expected \(count) commands; got \(await keyboard.commands)")
}

@MainActor
@Test("the app reads offline completion and delivers idle on reconnect", arguments: ["NuPhy Halo75 V2-1", "AULA-F99Pro 5.0"])
func appRestoresLatestPersistedState(productName: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = AgentStateFile(url: folder.appending(path: "state.json"))
    _ = try file.apply(.init(provider: .codex, sessionID: "test", status: .working), now: 1)
    let keyboard = RecordingKeyboard()
    let app = AppModel(keyboard: keyboard, stateFile: file, checkAccess: { .granted },
        now: { 100 }, diagnostics: RecoveryDiagnostics(), startMonitoring: false)
    let devProfile = profile(for: productName)
    app.handleKeyboardConnection(.connected(productName: productName, profile: devProfile,
        delivery: .ready(HIDConnectionIdentity(sessionID: UUID(), deviceID: 1))))
    await waitForCommands(1, keyboard: keyboard)
    app.handleKeyboardConnection(.disconnected)
    _ = try file.apply(.init(provider: .codex, sessionID: "test", status: .complete), now: 50)
    app.handleKeyboardConnection(.connected(productName: productName, profile: devProfile,
        delivery: .ready(HIDConnectionIdentity(sessionID: UUID(), deviceID: 1))))
    if devProfile == .aulaF99ProBluetooth {
        // AULA returns to its stock effect by itself; nothing is sent for idle.
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await keyboard.commands == [.working])
    } else {
        await waitForCommands(2, keyboard: keyboard)
        #expect(await keyboard.commands == [.working, .idle])
    }
}

@MainActor
@Test("polling reads changed contents even when the file timestamp is unchanged", arguments: ["NuPhy Halo75 V2-1", "AULA-F99Pro 5.0"])
func appReadsChangedContents(productName: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = AgentStateFile(url: folder.appending(path: "state.json"))
    _ = try file.apply(.init(provider: .codex, sessionID: "test", status: .working), now: 1)
    let originalDate = try file.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    let keyboard = RecordingKeyboard()
    let app = AppModel(keyboard: keyboard, stateFile: file, checkAccess: { .granted },
        now: { 100 }, diagnostics: RecoveryDiagnostics(), startMonitoring: false)
    app.handleKeyboardConnection(.connected(productName: productName, profile: profile(for: productName),
        delivery: .ready(HIDConnectionIdentity(sessionID: UUID(), deviceID: 1))))
    await waitForCommands(1, keyboard: keyboard)
    _ = try file.apply(.init(provider: .codex, sessionID: "test", status: .waiting), now: 1)
    if let originalDate {
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: file.url.path)
    }
    app.applyAgentStateIfChanged()
    await waitForCommands(2, keyboard: keyboard)
    #expect(await keyboard.commands == [.working, .waiting])
}

@MainActor
@Test("polling detects an in-place same-length overwrite with restored mtime")
func appDetectsInPlaceSameLengthOverwrite() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = AgentStateFile(url: folder.appending(path: "state.json"))
    _ = try file.apply(.init(provider: .codex, sessionID: "test", status: .working), now: 1)
    let originalDate = try file.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    let keyboard = RecordingKeyboard()
    let app = AppModel(keyboard: keyboard, stateFile: file, checkAccess: { .granted },
        now: { 100 }, diagnostics: RecoveryDiagnostics(), startMonitoring: false)
    app.handleKeyboardConnection(.connected(productName: "NuPhy Halo75 V2-1", profile: .halo75V2Bluetooth,
        delivery: .ready(HIDConnectionIdentity(sessionID: UUID(), deviceID: 1))))
    await waitForCommands(1, keyboard: keyboard)

    let originalText = try String(contentsOf: file.url, encoding: .utf8)
    let replaced = originalText.replacingOccurrences(of: "\"working\"", with: "\"waiting\"")
    #expect(replaced.utf8.count == originalText.utf8.count)
    let fd = Darwin.open(file.url.path, O_WRONLY)
    #expect(fd >= 0)
    _ = Array(replaced.utf8).withUnsafeBytes { Darwin.pwrite(fd, $0.baseAddress, $0.count, 0) }
    Darwin.close(fd)
    if let originalDate {
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: file.url.path)
    }
    app.applyAgentStateIfChanged()
    await waitForCommands(2, keyboard: keyboard)
    #expect(await keyboard.commands == [.working, .waiting])
}

@MainActor
@Test("expiring a higher-priority session reveals an updated hidden session")
func hiddenSessionUpdateRevealedOnExpiry() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = AgentStateFile(url: folder.appending(path: "state.json"))
    _ = try file.apply(.init(provider: .claudeCode, sessionID: "a", status: .error), now: 100)
    _ = try file.apply(.init(provider: .codex, sessionID: "b", status: .working), now: 100)
    let clock = TestClock<Int64>(100)
    let keyboard = RecordingKeyboard()
    let app = AppModel(keyboard: keyboard, stateFile: file, checkAccess: { .granted },
        now: { clock.read() }, diagnostics: RecoveryDiagnostics(), startMonitoring: false)
    app.handleKeyboardConnection(.connected(productName: "NuPhy Halo75 V2-1", profile: .halo75V2Bluetooth,
        delivery: .ready(HIDConnectionIdentity(sessionID: UUID(), deviceID: 1))))
    await waitForCommands(1, keyboard: keyboard)
    #expect(await keyboard.commands == [.error])

    // Hidden session changes while masked by higher-priority error.
    _ = try file.apply(.init(provider: .codex, sessionID: "b", status: .waiting), now: 110)
    clock.set(116)
    app.applyAgentStateIfChanged()
    await waitForCommands(2, keyboard: keyboard)
    #expect(await keyboard.commands == [.error, .waiting])
}

@MainActor
@Test("exited owning process cleans up stale active work automatically")
func exitedOwnerRemovesStaleSession() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let ownerState = TestClock<AgentOwnerStatus>(.alive)
    let file = AgentStateFile(url: folder.appending(path: "state.json"), ownerStatus: { _ in ownerState.read() })
    let fakeOwner = AgentProcessOwner(pid: 99999, startedSeconds: 1, startedMicroseconds: 1)
    _ = try file.apply(.init(provider: .codex, sessionID: "crashed", status: .working, owner: fakeOwner), now: 100)
    let keyboard = RecordingKeyboard()
    let app = AppModel(keyboard: keyboard, stateFile: file, checkAccess: { .granted },
        now: { 100 }, diagnostics: RecoveryDiagnostics(), startMonitoring: false)
    app.handleKeyboardConnection(.connected(productName: "NuPhy Halo75 V2-1", profile: .halo75V2Bluetooth,
        delivery: .ready(HIDConnectionIdentity(sessionID: UUID(), deviceID: 1))))
    await waitForCommands(1, keyboard: keyboard)
    #expect(await keyboard.commands == [.working])

    ownerState.set(.exited)
    app.applyAgentStateIfChanged()
    await waitForCommands(2, keyboard: keyboard)
    #expect(await keyboard.commands == [.working, .idle])
}

@MainActor
@Test("owner reconciliation failure still delivers the freshly loaded snapshot")
func reconcileFailureDoesNotDropSnapshot() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: folder)
    }
    let stateURL = folder.appending(path: "state.json")
    let fakeOwner = AgentProcessOwner(pid: 99999, startedSeconds: 1, startedMicroseconds: 1)
    let file = AgentStateFile(url: stateURL, ownerStatus: { _ in .exited })
    _ = try file.apply(.init(provider: .codex, sessionID: "s1", status: .working, owner: fakeOwner), now: 100)
    // Remove lock file and make directory read-only so reconcileExitedOwners write-lock fails.
    try? FileManager.default.removeItem(at: folder.appending(path: "state.lock"))
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)

    let keyboard = RecordingKeyboard()
    let app = AppModel(keyboard: keyboard, stateFile: file, checkAccess: { .granted },
        now: { 100 }, diagnostics: RecoveryDiagnostics(), startMonitoring: false)
    app.handleKeyboardConnection(.connected(productName: "NuPhy Halo75 V2-1", profile: .halo75V2Bluetooth,
        delivery: .ready(HIDConnectionIdentity(sessionID: UUID(), deviceID: 1))))
    await waitForCommands(1, keyboard: keyboard)
    #expect(await keyboard.commands == [.working])
}

@MainActor
@Test("app termination sends best-effort idle when keyboard is connected and ready")
func terminationSendsIdle() async {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = AgentStateFile(url: folder.appending(path: "state.json"))
    let keyboard = RecordingKeyboard()
    let app = AppModel(keyboard: keyboard, stateFile: file, checkAccess: { .granted },
        now: { 100 }, diagnostics: RecoveryDiagnostics(), startMonitoring: false)
    app.handleKeyboardConnection(.connected(productName: "NuPhy Halo75 V2-1", profile: .halo75V2Bluetooth,
        delivery: .ready(HIDConnectionIdentity(sessionID: UUID(), deviceID: 1))))
    app.prepareForTermination()
    #expect(await keyboard.sentIdleOnTermination)
}

@MainActor
@Test("no NuPhy write happens while the Mac sleeps; the latest state is sent after wake")
func noWritesWhileSleeping() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = AgentStateFile(url: folder.appending(path: "state.json"))
    let center = NotificationCenter()
    let keyboard = RecordingKeyboard()
    let app = AppModel(keyboard: keyboard, stateFile: file, checkAccess: { .granted },
        now: { 100 }, diagnostics: RecoveryDiagnostics(), startMonitoring: false, lifecycleCenter: center)
    app.handleKeyboardConnection(.connected(productName: "NuPhy Halo75 V2-1", profile: .halo75V2Bluetooth,
        delivery: .ready(HIDConnectionIdentity(sessionID: UUID(), deviceID: 1))))
    await waitForCommands(1, keyboard: keyboard)
    center.post(name: NSWorkspace.willSleepNotification, object: nil)
    // A dark-wake automation reports work while the system is asleep.
    _ = try file.apply(.init(provider: .codex, sessionID: "s", status: .working), now: 100)
    app.applyAgentStateIfChanged()
    try? await Task.sleep(for: .milliseconds(150))
    #expect(await keyboard.commands == [.idle])
    center.post(name: NSWorkspace.didWakeNotification, object: nil)
    app.handleKeyboardConnection(.connected(productName: "NuPhy Halo75 V2-1", profile: .halo75V2Bluetooth,
        delivery: .ready(HIDConnectionIdentity(sessionID: UUID(), deviceID: 1))))
    await waitForCommands(2, keyboard: keyboard)
    #expect(await keyboard.commands == [.idle, .working])
}

@MainActor
@Test("quitting never sends the AULA factory-effect report")
func terminationSkipsAULAIdle() async {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let keyboard = RecordingKeyboard()
    let app = AppModel(keyboard: keyboard, stateFile: AgentStateFile(url: folder.appending(path: "state.json")),
        checkAccess: { .granted }, now: { 100 }, diagnostics: RecoveryDiagnostics(), startMonitoring: false)
    app.handleKeyboardConnection(.connected(productName: "AULA-F99Pro 5.0", profile: .aulaF99ProBluetooth,
        delivery: .ready(HIDConnectionIdentity(sessionID: UUID(), deviceID: 1))))
    app.prepareForTermination()
    #expect(await keyboard.sentIdleOnTermination == false)
}

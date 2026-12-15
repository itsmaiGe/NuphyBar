import AgentLightCore
import AgentLightHID
import AppKit
import Foundation
import Observation
import OSLog

private let hidLogger = Logger(subsystem: "com.maige.NuphyBar", category: "HID")
private let agentStateLogger = Logger(subsystem: "com.maige.NuphyBar", category: "AgentState")

private actor StateFileReader {
    private let stateFile: AgentStateFile
    private let diagnostics: RecoveryDiagnostics
    private var lastStamp: AgentStateFileStamp?
    private var lastState = AgentState()

    init(stateFile: AgentStateFile, diagnostics: RecoveryDiagnostics) {
        self.stateFile = stateFile
        self.diagnostics = diagnostics
    }

    func read(force: Bool, reconcileOwners: Bool) throws -> AgentState? {
        if let snapshot = try stateFile.loadSnapshot(ifChangedFrom: force ? nil : lastStamp) {
            lastStamp = snapshot.stamp
            lastState = snapshot.state
            if reconcileOwners {
                reconcileOwnersBestEffort()
            }
            return lastState
        }
        if reconcileOwners, reconcileOwnersBestEffort() {
            return lastState
        }
        return nil
    }

    @discardableResult
    private func reconcileOwnersBestEffort() -> Bool {
        do {
            guard let reconciled = try stateFile.reconcileExitedOwners(in: lastState) else { return false }
            lastStamp = reconciled.stamp
            lastState = reconciled.state
            return true
        } catch {
            diagnostics.recordAsync("state.owner.reconcile_failed", fields: [
                "error": String(describing: type(of: error)),
            ])
            return false
        }
    }
}

@MainActor
@Observable
final class AppModel {
    var keyboardModel: String?
    var keyboardProfile: NuPhyHIDDeviceProfile?
    var isConnected = false
    var keyboardError: String?
    var agentStateError: String?
    var isDeliveryReady = false
    var integrationError: String?
    var diagnosticsError: String?
    var integrationStatuses: [AgentProvider: IntegrationStatus] = [:]
    var hidAccessState: NuPhyHIDAccessState = .unknown
    var integrationNoticeProvider: AgentProvider?

    private let keyboard: any KeyboardControlling
    private let stateReader: StateFileReader
    private let checkAccess: @Sendable () -> NuPhyHIDAccessState
    private let now: @Sendable () -> Int64
    private let uptime: @Sendable () -> TimeInterval
    private let diagnostics: RecoveryDiagnostics
    private let integrations: IntegrationController
    @ObservationIgnored private(set) var deliveryState = AgentCommandDeliveryState()
    @ObservationIgnored private var agentStateObservation: AgentStateChangeObservation?
    @ObservationIgnored private var cachedState = AgentState()
    @ObservationIgnored private var hasLoadedState = false
    @ObservationIgnored private var stateRevision: UInt64 = 0
    @ObservationIgnored private var scheduledExpiration: Int64?
    @ObservationIgnored private var isReloadingState = false
    @ObservationIgnored private var isExportingDiagnostics = false
    @ObservationIgnored private var pendingReload = (queued: false, forceRead: false, forceDelivery: false, reconcileOwners: false)
    @ObservationIgnored private var stateReloadTask: Task<Void, Never>?
    @ObservationIgnored private var agentExpirationTask: Task<Void, Never>?
    @ObservationIgnored private var agentFallbackTask: Task<Void, Never>?
    @ObservationIgnored private var aulaRealtimeRGBKeepaliveTask: Task<Void, Never>?
    @ObservationIgnored private var keyboardConnectionTask: Task<Void, Never>?
    @ObservationIgnored private var integrationNoticeTask: Task<Void, Never>?
    @ObservationIgnored private var lifecycleMonitor: SystemLifecycleMonitor?
    private var aulaDelivery: AULADeliveryController?
    var aulaNotice: String? { isAULA ? aulaDelivery?.notice : nil }
    private var isAULA: Bool { keyboardProfile == .aulaF99ProBluetooth }
    private var isHaloUSB: Bool { keyboardProfile == .halo75V2USB }

    init(
        keyboard: any KeyboardControlling = KeyboardController(),
        stateFile: AgentStateFile = AgentStateFile(),
        checkAccess: @escaping @Sendable () -> NuPhyHIDAccessState = { NuPhyHIDTransport.accessState },
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) },
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        diagnostics: RecoveryDiagnostics = .shared,
        startMonitoring: Bool = true,
        lifecycleCenter: NotificationCenter? = nil
    ) {
        self.keyboard = keyboard
        self.stateReader = StateFileReader(stateFile: stateFile, diagnostics: diagnostics)
        self.checkAccess = checkAccess
        self.now = now
        self.uptime = uptime
        self.diagnostics = diagnostics
        let helperPath = Bundle.main.bundleURL
            .appending(path: "Contents/Helpers/agent-light")
            .path
        integrations = IntegrationController(helperPath: helperPath)
        aulaDelivery = AULADeliveryController(keyboard: keyboard, environment: { [weak self] in
            self?.lifecycleMonitor?.pauseReason()
        }, diagnostics: diagnostics)
        diagnostics.recordAsync("app.started", fields: [
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
            "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development",
            "source": Bundle.main.object(forInfoDictionaryKey: "NuphyBarSourceRevision") as? String ?? "development",
        ])
        if startMonitoring || lifecycleCenter != nil {
            lifecycleMonitor = SystemLifecycleMonitor(
                center: lifecycleCenter ?? NSWorkspace.shared.notificationCenter,
                screenSleeping: lifecycleCenter == nil ? CGDisplayIsAsleep(CGMainDisplayID()) != 0 : false,
                resumeHandler: { [weak self] in self?.rebuildHIDSessionAfterWake() },
                powerChanged: { [weak self] in
                    guard let self, self.isAULA else { return }
                    self.evaluateDelivery()
                }
            )
        }
        if startMonitoring {
            startKeyboardConnectionObserver()
            refreshConnection()
            refreshIntegrations()
            startAgentMonitor()
        }
    }

    deinit {
        stateReloadTask?.cancel()
        agentExpirationTask?.cancel()
        agentFallbackTask?.cancel()
        aulaRealtimeRGBKeepaliveTask?.cancel()
        keyboardConnectionTask?.cancel()
        integrationNoticeTask?.cancel()
    }

    func refreshConnection() {
        hidAccessState = checkAccess()
        if hidAccessState != .granted {
            isConnected = false
            isDeliveryReady = false
            deliveryState.connect(nil)
            aulaDelivery?.connect(nil)
            keyboardModel = nil
            keyboardProfile = nil
            keyboardError = nil
            updateAULARealtimeRGBKeepalive()
        }
        Task { await keyboard.refresh() }
    }

    func requestHIDAccess() {
        _ = NuPhyHIDTransport.requestAccess()
        hidAccessState = NuPhyHIDTransport.accessState
        if hidAccessState == .granted {
            refreshConnection()
        } else {
            openInputMonitoringSettings()
        }
    }

    func openInputMonitoringSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    func exportRecoveryDiagnostics() {
        guard !isExportingDiagnostics else { return }
        isExportingDiagnostics = true
        Task {
            defer { isExportingDiagnostics = false }
            do {
                let data = try await diagnostics.exportAsync()
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "NuphyBar-recovery-diagnostics.json"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try await Task.detached(priority: .utility) {
                    try data.write(to: url, options: .atomic)
                }.value
                diagnosticsError = nil
            } catch {
                diagnosticsError = "诊断导出失败：\(error.localizedDescription)"
            }
        }
    }

    func prepareForTermination() {
        guard hidAccessState == .granted, isConnected, isDeliveryReady else { return }
        // AULA returns to its stock effect by itself; its factory-effect report blocks typing.
        if isAULA { return }
        keyboard.sendIdleBestEffort()
    }

    func refreshIntegrations() {
        Task { integrationStatuses = await integrations.statuses() }
    }

    func toggleIntegration(_ provider: AgentProvider) {
        let shouldInstall = integrationStatuses[provider] == .available
        Task {
            do {
                try await integrations.setInstalled(shouldInstall, provider: provider)
                integrationStatuses = await integrations.statuses()
                showIntegrationNotice(for: provider)
                integrationError = nil
            } catch {
                integrationError = "接入失败：\(error.localizedDescription)"
            }
        }
    }

    private func startAgentMonitor() {
        do {
            agentStateObservation = try AgentStateChangeNotification.observe { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleStateReload(forceRead: false, reconcileOwners: false)
                }
            }
        } catch {
            agentStateLogger.error(
                "Could not register Agent state notifications: \(String(describing: error), privacy: .public)"
            )
        }
        agentFallbackTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                self?.scheduleStateReload(forceRead: false, reconcileOwners: true)
            }
        }
        scheduleStateReload(forceRead: true, reconcileOwners: true)
    }

    private func startKeyboardConnectionObserver() {
        keyboardConnectionTask = Task { [weak self] in
            guard let states = await self?.keyboard.connectionStates() else { return }
            for await state in states {
                guard !Task.isCancelled else { return }
                self?.handleKeyboardConnection(state)
            }
        }
    }

    private func rebuildHIDSessionAfterWake() {
        if isAULA {
            scheduleStateReload(forceRead: true, reconcileOwners: true)
            return
        }
        isDeliveryReady = false
        deliveryState.connect(nil)
        hidLogger.info("Mac woke from sleep; rebuilding the keyboard HID session")
        Task { await keyboard.rebuildSession() }
    }

    func handleKeyboardConnection(_ state: NuPhyHIDConnectionState) {
        hidAccessState = checkAccess()
        if case .connected(_, let profile, .ready(let identity)) = state {
            aulaDelivery?.connect(profile == .aulaF99ProBluetooth ? identity : nil)
            deliveryState.connect(identity)
        } else {
            aulaDelivery?.connect(nil)
            deliveryState.connect(nil)
        }
        switch state {
        case .disconnected:
            isConnected = false
            isDeliveryReady = false
            keyboardModel = nil
            keyboardProfile = nil
            keyboardError = NuPhyHIDError.deviceNotConnected.localizedDescription
        case .connected(let productName, let profile, .recovering(let error)):
            keyboardModel = productName
            keyboardProfile = profile
            isConnected = true
            isDeliveryReady = false
            keyboardError = error.localizedDescription
        case .connected(let productName, let profile, .rebuilding):
            keyboardModel = productName
            keyboardProfile = profile
            isConnected = true
            isDeliveryReady = false
            keyboardError = nil
        case .connected(let productName, let profile, .ready):
            keyboardModel = productName
            keyboardProfile = profile
            isConnected = true
            isDeliveryReady = true
            keyboardError = nil
            hidLogger.info("Keyboard HID session is ready")
            scheduleStateReload(forceRead: true, reconcileOwners: true)
        case .unavailable(let error):
            isConnected = false
            isDeliveryReady = false
            keyboardModel = nil
            keyboardProfile = nil
            keyboardError = error == .permissionDenied ? nil : error.localizedDescription
        }
        updateAULARealtimeRGBKeepalive()
    }

    func applyAgentStateIfChanged(force: Bool = false) {
        scheduleStateReload(forceRead: false, forceDelivery: force, reconcileOwners: true)
    }

    private func scheduleStateReload(
        forceRead: Bool,
        forceDelivery: Bool = false,
        reconcileOwners: Bool = false
    ) {
        if isReloadingState {
            pendingReload.queued = true
            pendingReload.forceRead = pendingReload.forceRead || forceRead
            pendingReload.forceDelivery = pendingReload.forceDelivery || forceDelivery
            pendingReload.reconcileOwners = pendingReload.reconcileOwners || reconcileOwners
            return
        }
        isReloadingState = true
        stateReloadTask = Task { [weak self] in
            guard let self else { return }
            var shouldDrainPending = false
            defer {
                isReloadingState = false
                if shouldDrainPending && pendingReload.queued {
                    let next = pendingReload
                    pendingReload = (false, false, false, false)
                    scheduleStateReload(
                        forceRead: next.forceRead,
                        forceDelivery: next.forceDelivery,
                        reconcileOwners: next.reconcileOwners
                    )
                }
            }
            do {
                let updated = try await stateReader.read(force: forceRead, reconcileOwners: reconcileOwners)
                guard !Task.isCancelled else { return }
                agentStateError = nil
                if let updated {
                    if !hasLoadedState || updated != cachedState {
                        hasLoadedState = true
                        cachedState = updated
                        stateRevision &+= 1
                        diagnostics.recordAsync("state.target.changed", fields: [
                            "revision": String(stateRevision),
                        ])
                    }
                }
                evaluateDelivery(force: forceDelivery)
            } catch {
                guard !Task.isCancelled else { return }
                if agentStateError != error.localizedDescription {
                    agentStateLogger.error("Cannot read Agent state: \(String(describing: error), privacy: .public)")
                }
                agentStateError = error.localizedDescription
            }
            shouldDrainPending = true
        }
    }

    private func evaluateDelivery(force: Bool = false) {
        let now = now()
        let presentation = cachedState.presentation(now: now)
        scheduleAgentExpiration(presentation.nextExpiration, now: now)

        let command = Self.visibleCommand(presentation.command, profile: keyboardProfile)

        if isAULA {
            guard hidAccessState == .granted else { return }
            aulaDelivery?.update(command, refresh: force)
            return
        }
        // No NuPhy writes while the Mac sleeps (including dark wakes); wake rebuilds the session and resends.
        if lifecycleMonitor?.isSystemSleeping == true { return }
        deliveryState.update(command: command, revision: stateRevision)
        // USB firmware expires active states after 15 minutes; renew every five minutes.
        guard hidAccessState == .granted, isConnected, isDeliveryReady,
              let attempt = deliveryState.begin(
                force: force && command != .idle,
                refreshInterval: isHaloUSB ? 5 * 60 : nil,
                now: uptime()
              ) else { return }
        diagnostics.recordAsync("delivery.requested", fields: [
            "revision": String(stateRevision),
            "command": String(describing: attempt.target.command),
            "connection": attempt.connection.selectionID.uuidString,
        ])
        Task {
            do {
                try await keyboard.send(attempt.target.command, connection: attempt.connection)
                if deliveryState.finish(attempt, succeeded: true, now: uptime()) {
                    keyboardError = nil
                }
            } catch {
                if deliveryState.finish(attempt, succeeded: false, now: uptime()) {
                    keyboardError = error.localizedDescription
                }
                hidLogger.error("Keyboard state send failed: \(String(describing: error), privacy: .public)")
            }
            evaluateDelivery()
        }
    }

    /// Collapses commands that look identical on the connected keyboard, so a tool call
    /// inside a red task does not cause another Bluetooth write. Report encoding is unchanged.
    static func visibleCommand(_ command: AgentLightCommand, profile: NuPhyHIDDeviceProfile?) -> AgentLightCommand {
        switch (profile, command) {
        case (.halo75V2Bluetooth, .toolRunning), (.halo75V2Bluetooth, .outputting),
             (.air60V2Bluetooth, .toolRunning), (.air60V2Bluetooth, .outputting),
             (.aulaF99ProBluetooth, .toolRunning):
            return .working
        default:
            return command
        }
    }

    private func scheduleAgentExpiration(_ expiration: Int64?, now: Int64) {
        guard expiration != scheduledExpiration else { return }
        agentExpirationTask?.cancel()
        scheduledExpiration = expiration
        guard let expiration else {
            agentExpirationTask = nil
            return
        }

        let delay = max(0, expiration - now)
        agentExpirationTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self else { return }
            agentExpirationTask = nil
            scheduledExpiration = nil
            scheduleStateReload(forceRead: true, reconcileOwners: false)
        }
    }

    private func updateAULARealtimeRGBKeepalive() {
        aulaRealtimeRGBKeepaliveTask?.cancel()
        aulaRealtimeRGBKeepaliveTask = nil
        guard hidAccessState == .granted, isConnected, isDeliveryReady, isAULA else { return }

        aulaRealtimeRGBKeepaliveTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.hidAccessState == .granted, self.isConnected,
                      self.isDeliveryReady, self.isAULA else { return }
                // Pure in-memory keepalive + secure-input check; zero disk I/O.
                self.evaluateDelivery(force: true)
            }
        }
    }

    private func showIntegrationNotice(for provider: AgentProvider) {
        integrationNoticeProvider = provider
        integrationNoticeTask?.cancel()
        integrationNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.integrationNoticeProvider = nil
        }
    }
}

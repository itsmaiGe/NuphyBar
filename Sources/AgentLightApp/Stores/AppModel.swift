import AgentLightCore
import AgentLightHID
import AppKit
import Foundation
import Observation
import OSLog

private let hidLogger = Logger(subsystem: "com.maige.NuphyBar", category: "HID")
private let agentStateLogger = Logger(subsystem: "com.maige.NuphyBar", category: "AgentState")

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
    private let engine: TaskEngine
    private let checkAccess: @Sendable () -> NuPhyHIDAccessState
    private let now: @Sendable () -> Double
    private let uptime: @Sendable () -> TimeInterval
    private let diagnostics: RecoveryDiagnostics
    private let integrations: IntegrationController
    @ObservationIgnored private(set) var deliveryState = AgentCommandDeliveryState()
    @ObservationIgnored private var agentStateObservation: AgentStateChangeObservation?
    @ObservationIgnored private(set) var presentation = TaskBoardPresentation(command: .idle, nextChange: nil)
    @ObservationIgnored private var stateRevision: UInt64 = 0
    @ObservationIgnored private var scheduledExpiration: Double?
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var isExportingDiagnostics = false
    @ObservationIgnored private var pendingRefresh = (queued: false, reconcile: false, forceDelivery: false)
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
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
        engine: TaskEngine? = nil,
        checkAccess: @escaping @Sendable () -> NuPhyHIDAccessState = { NuPhyHIDTransport.accessState },
        now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 },
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        diagnostics: RecoveryDiagnostics = .shared,
        startMonitoring: Bool = true,
        lifecycleCenter: NotificationCenter? = nil
    ) {
        self.keyboard = keyboard
        self.engine = engine ?? TaskEngine(diagnostics: diagnostics)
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
        refreshTask?.cancel()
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
            // Hooks post this after appending an event; read the journal right away.
            agentStateObservation = try AgentStateChangeNotification.observe { [weak self] in
                Task { @MainActor [weak self] in
                    self?.requestRefresh(reconcile: false)
                }
            }
        } catch {
            agentStateLogger.error(
                "Could not register Agent state notifications: \(String(describing: error), privacy: .public)"
            )
        }
        // Recovery for missed notifications, exited owners and lost ending hooks.
        agentFallbackTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                self?.requestRefresh(reconcile: true)
            }
        }
        requestRefresh(reconcile: true)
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
            requestRefresh(reconcile: true)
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
            requestRefresh(reconcile: true)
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
        requestRefresh(reconcile: true, forceDelivery: force)
    }

    /// Serialized refresh: read new hook events (and optionally run recovery), then deliver.
    private func requestRefresh(reconcile: Bool, forceDelivery: Bool = false) {
        if isRefreshing {
            pendingRefresh.queued = true
            pendingRefresh.reconcile = pendingRefresh.reconcile || reconcile
            pendingRefresh.forceDelivery = pendingRefresh.forceDelivery || forceDelivery
            return
        }
        isRefreshing = true
        refreshTask = Task { [weak self] in
            guard let self else { return }
            defer {
                isRefreshing = false
                if pendingRefresh.queued, !Task.isCancelled {
                    let next = pendingRefresh
                    pendingRefresh = (false, false, false)
                    requestRefresh(reconcile: next.reconcile, forceDelivery: next.forceDelivery)
                }
            }
            do {
                let now = now()
                _ = reconcile ? try await engine.reconcile(now: now) : try await engine.ingest(now: now)
                agentStateError = nil
            } catch {
                if agentStateError != error.localizedDescription {
                    agentStateLogger.error("Cannot read Agent tasks: \(String(describing: error), privacy: .public)")
                }
                agentStateError = error.localizedDescription
            }
            guard !Task.isCancelled else { return }
            await updatePresentation(forceDelivery: forceDelivery)
        }
    }

    private func updatePresentation(forceDelivery: Bool = false) async {
        let updated = await engine.presentation(now: now())
        if updated.command != presentation.command {
            stateRevision &+= 1
            diagnostics.recordAsync("state.target.changed", fields: [
                "revision": String(stateRevision), "command": String(describing: updated.command),
            ])
        }
        presentation = updated
        evaluateDelivery(force: forceDelivery)
    }

    private func evaluateDelivery(force: Bool = false) {
        scheduleAgentExpiration(presentation.nextChange, now: now())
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

    /// Ends a completion flash on time; this is presentation only, never task lifecycle.
    private func scheduleAgentExpiration(_ expiration: Double?, now: Double) {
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
            await updatePresentation()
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

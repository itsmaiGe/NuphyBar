import AgentLightCore
import CoreGraphics
import Foundation
import IOKit.hid
import IOKit.hidsystem

public enum NuPhyHIDAccessState: Equatable, Sendable {
    case granted
    case denied
    case unknown
}

public enum NuPhyHIDError: LocalizedError, CustomStringConvertible, Equatable, Sendable {
    case permissionDenied
    case managerOpenFailed(IOReturn)
    case deviceNotConnected
    case reportFailed(IOReturn)
    case connectionChanged
    case cancellationTimedOut

    public var description: String {
        switch self {
        case .permissionDenied: "keyboard HID access has not been granted"
        case .managerOpenFailed(let status): "could not open the HID manager (\(hex(status)))"
        case .deviceNotConnected: "no compatible keyboard is connected"
        case .reportFailed(let status): "sending a keyboard report failed (\(hex(status)))"
        case .connectionChanged: "the keyboard connection changed before delivery"
        case .cancellationTimedOut: "the HID manager did not finish cancelling"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .permissionDenied: "需要允许 NuphyBar 访问键盘 HID 接口"
        case .managerOpenFailed: "无法访问 macOS HID 设备管理器"
        case .deviceNotConnected: "未找到已连接的 NuphyBar 兼容键盘"
        case .reportFailed: "无法向键盘发送灯光状态"
        case .connectionChanged: "键盘连接已变化，正在同步最新状态"
        case .cancellationTimedOut: "键盘连接清理超时，等待系统释放接口"
        }
    }

    private func hex(_ status: IOReturn) -> String {
        "0x" + String(UInt32(bitPattern: status), radix: 16)
    }
}

public struct HIDConnectionIdentity: Equatable, Sendable {
    public let sessionID: UUID
    public let deviceID: UInt64
    public let selectionID: UUID

    public init(sessionID: UUID, deviceID: UInt64, selectionID: UUID = UUID()) {
        self.sessionID = sessionID
        self.deviceID = deviceID
        self.selectionID = selectionID
    }
}

public enum NuPhyHIDDeliveryState: Equatable, Sendable {
    case ready(HIDConnectionIdentity)
    case rebuilding
    case recovering(NuPhyHIDError)
}

public enum NuPhyHIDDeviceProfile: Int, Equatable, Sendable {
    case halo75V2USB = 0
    case halo75V2Bluetooth = 1
    case air60V2Bluetooth = 2
    case aulaF99ProBluetooth = 3
}

public enum NuPhyHIDConnectionState: Equatable, Sendable {
    case disconnected
    case connected(productName: String, profile: NuPhyHIDDeviceProfile, delivery: NuPhyHIDDeliveryState)
    case unavailable(NuPhyHIDError)
}

public final class NuPhyHIDTransport: @unchecked Sendable {
    static var deviceMatchingProperties: [[String: Any]] {
        [
            [
                kIOHIDTransportKey as String: "Bluetooth Low Energy",
                kIOHIDDeviceUsagePageKey as String: 1,
                kIOHIDDeviceUsageKey as String: 6,
                kIOHIDVendorIDKey as String: 0x19F5,
            ],
            [
                kIOHIDTransportKey as String: "Bluetooth Low Energy",
                kIOHIDDeviceUsagePageKey as String: 1,
                kIOHIDDeviceUsageKey as String: 6,
                kIOHIDVendorIDKey as String: 0x3554,
            ],
            [
                kIOHIDVendorIDKey as String: 0x19F5,
                kIOHIDProductIDKey as String: 0x32F5,
            ],
        ]
    }

    public let connectionStates: AsyncStream<NuPhyHIDConnectionState>

    private struct SelectedDevice {
        let device: any HIDDeviceHandle
        let properties: HIDDeviceProperties
        let profile: NuPhyHIDDeviceProfile
        let identity: HIDConnectionIdentity

        var trimmedName: String {
            properties.productName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "兼容键盘"
        }
    }

    private let queue = DispatchQueue(label: "com.maige.NuphyBar.HID")
    private let queueKey = DispatchSpecificKey<Bool>()
    private let stateContinuation: AsyncStream<NuPhyHIDConnectionState>.Continuation
    private let makeManager: HIDManagerFactory
    private let checkAccess: @Sendable () -> NuPhyHIDAccessState
    private let diagnostics: RecoveryDiagnostics
    private let transmissionLock: AgentLightTransmissionLock
    private let schedule: @Sendable (DispatchQueue, TimeInterval, DispatchWorkItem) -> Void
    private var manager: (any HIDManagerSession)?
    private var activeSessionID: UUID?
    private var lastAULASuccess: (connection: HIDConnectionIdentity, command: AgentLightCommand, time: TimeInterval)?
    private var lastBLEMask: (connection: HIDConnectionIdentity, mask: UInt8)?
    private var cancellingSessionID: UUID?
    private var selectedDevice: SelectedDevice?
    private var recoveryDevice: (productName: String, profile: NuPhyHIDDeviceProfile)?
    private var currentState: NuPhyHIDConnectionState?
    private var reconnectBackoff = HIDReconnectBackoff()
    private var restartWorkItem: DispatchWorkItem?
    private var pendingRestartDelay: TimeInterval?
    private var cancellationWatchdog: DispatchWorkItem?
    private var isStopped = false
    /// Devices of the current session whose IOKit object is known to be gone. IOKit may still
    /// list a removed device during its removal callback; it must not be selected again.
    private var goneDevices: Set<UInt64> = []
    /// A newly selected keyboard is announced as ready only after it stays connected this long,
    /// so the app never writes while the key that woke the keyboard is still being delivered.
    static let connectionSettleDelay: TimeInterval = 2

    public convenience init() {
        self.init(checkAccess: { Self.accessState }, diagnostics: .shared, makeManager: { queue, callbacks in
            try SystemHIDManager(queue: queue, callbacks: callbacks)
        })
    }

    init(
        checkAccess: @escaping @Sendable () -> NuPhyHIDAccessState,
        diagnostics: RecoveryDiagnostics = RecoveryDiagnostics(),
        transmissionLock: AgentLightTransmissionLock = AgentLightTransmissionLock(),
        makeManager: @escaping HIDManagerFactory,
        schedule: @escaping @Sendable (DispatchQueue, TimeInterval, DispatchWorkItem) -> Void = {
            queue, delay, item in queue.asyncAfter(deadline: .now() + delay, execute: item)
        }
    ) {
        self.checkAccess = checkAccess
        self.diagnostics = diagnostics
        self.transmissionLock = transmissionLock
        self.makeManager = makeManager
        self.schedule = schedule
        let stream = AsyncStream<NuPhyHIDConnectionState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        connectionStates = stream.stream
        stateContinuation = stream.continuation
        queue.setSpecific(key: queueKey, value: true)
        queue.sync { startManager() }
    }

    deinit {
        stateContinuation.finish()
        if DispatchQueue.getSpecific(key: queueKey) == true {
            stopManager()
        } else {
            queue.sync { stopManager() }
        }
    }

    private func stopManager() {
        isStopped = true
        restartWorkItem?.cancel()
        restartWorkItem = nil
        pendingRestartDelay = nil
        cancellationWatchdog?.cancel()
        cancelManager()
    }

    public static var accessState: NuPhyHIDAccessState {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: .granted
        case kIOHIDAccessTypeDenied: .denied
        default: .unknown
        }
    }

    @discardableResult
    public static func requestAccess() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    static func isCompatible(
        productName: String?,
        transport: String?,
        maxOutputReportSize: Int?,
        usagePage: Int? = nil,
        usage: Int? = nil,
        vendorID: Int? = nil,
        productID: Int? = nil
    ) -> Bool {
        profile(
            productName: productName, transport: transport, maxOutputReportSize: maxOutputReportSize,
            usagePage: usagePage, usage: usage, vendorID: vendorID, productID: productID
        ) != nil
    }

    static func profile(
        productName: String?,
        transport: String?,
        maxOutputReportSize: Int?,
        usagePage: Int?,
        usage: Int?,
        vendorID: Int?,
        productID: Int?
    ) -> NuPhyHIDDeviceProfile? {
        guard let productName, let maxOutputReportSize else { return nil }
        let name = productName.trimmingCharacters(in: .whitespacesAndNewlines)

        if transport == "Bluetooth Low Energy",
           name.caseInsensitiveCompare("AULA-F99Pro 5.0") == .orderedSame,
           vendorID == 0x3554, productID == 0xFA07, usagePage == 0x01, usage == 0x06,
           maxOutputReportSize >= AULAF99ProRealtimeProtocol.reportLength {
            return .aulaF99ProBluetooth
        }

        guard name.range(of: "NuPhy", options: [.anchored, .caseInsensitive]) != nil else { return nil }

        if transport == "USB",
           name.caseInsensitiveCompare("NuPhy Halo75 V2 NuphyBar") == .orderedSame,
           vendorID == 0x19F5, productID == 0x32F5, usagePage == 0xFF60, usage == 0x61,
           maxOutputReportSize >= Halo75V2RawHIDProtocol.reportLength {
            return .halo75V2USB
        }

        if transport == "Bluetooth Low Energy", maxOutputReportSize >= 2, vendorID == 0x19F5 {
            if productID == 0x3246, isBluetoothProduct(name, model: "Halo75 V2") {
                return .halo75V2Bluetooth
            }
            if isBluetoothProduct(name, model: "Air60 V2") {
                return .air60V2Bluetooth
            }
        }
        return nil
    }

    private static func profile(for properties: HIDDeviceProperties) -> NuPhyHIDDeviceProfile? {
        profile(
            productName: properties.productName,
            transport: properties.transport,
            maxOutputReportSize: properties.maxOutputReportSize,
            usagePage: properties.usagePage,
            usage: properties.usage,
            vendorID: properties.vendorID,
            productID: properties.productID
        )
    }

    private static func isBluetoothProduct(_ productName: String, model: String) -> Bool {
        let baseName = "NuPhy \(model)"
        if productName.caseInsensitiveCompare(baseName) == .orderedSame { return true }
        return (1...3).contains {
            productName.caseInsensitiveCompare("\(baseName)-\($0)") == .orderedSame
        }
    }

    public func refresh() {
        queue.async { [weak self] in self?.refreshManager() }
    }

    public var connectionState: NuPhyHIDConnectionState? {
        queue.sync { currentState }
    }

    public func rebuildSession() {
        queue.async { [weak self] in self?.rebuildManagerSession() }
    }

    public func describe() throws -> String {
        try queue.sync {
            guard let selectedDevice else { throw NuPhyHIDError.deviceNotConnected }
            let props = selectedDevice.properties
            let name = props.productName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "compatible keyboard"
            let reportDescription = switch selectedDevice.profile {
            case .halo75V2USB: "Raw HID output, report ID 0"
            case .aulaF99ProBluetooth: "AULA real-time RGB output, report ID 0x13"
            case .halo75V2Bluetooth, .air60V2Bluetooth: "Keyboard LED output, report ID 1"
            }
            return [
                "Device: \(name)",
                "Transport: \(props.transport ?? "unknown")",
                "Protocol: \(reportDescription)",
                "Max output report size: \(props.maxOutputReportSize.map(String.init) ?? "unknown") bytes",
            ].joined(separator: "\n")
        }
    }

    @discardableResult
    public func send(
        _ command: AgentLightCommand,
        expectedConnection: HIDConnectionIdentity? = nil
    ) throws -> HIDConnectionIdentity {
        try transmissionLock.withLock {
            try queue.sync {
                guard checkAccess() == .granted else {
                    refreshManager()
                    throw NuPhyHIDError.permissionDenied
                }
                guard let selectedDevice else { throw NuPhyHIDError.deviceNotConnected }
                if let expectedConnection, expectedConnection != selectedDevice.identity {
                    throw NuPhyHIDError.connectionChanged
                }
                do {
                    switch selectedDevice.profile {
                    case .halo75V2USB:
                        try selectedDevice.device.send(Halo75V2RawHIDProtocol.encode(command), reportID: 0)
                    case .halo75V2Bluetooth, .air60V2Bluetooth:
                        let capsLockOn = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
                        let mask = DirectStatusEncoder.encode(command, capsLockOn: capsLockOn)
                        if lastBLEMask?.connection == selectedDevice.identity, lastBLEMask?.mask == mask {
                            return selectedDevice.identity
                        }
                        try selectedDevice.device.send([1, mask], reportID: 1)
                        lastBLEMask = (selectedDevice.identity, mask)
                    case .aulaF99ProBluetooth:
                        try selectedDevice.device.send(
                            AULAF99ProRealtimeProtocol.encode(command),
                            reportID: AULAF99ProRealtimeProtocol.reportID
                        )
                    }
                    reconnectBackoff.reset()
                    let timestamp = ProcessInfo.processInfo.systemUptime
                    let logSuccess = selectedDevice.profile != .aulaF99ProBluetooth
                        || lastAULASuccess?.connection != selectedDevice.identity
                        || lastAULASuccess?.command != command
                        || timestamp - (lastAULASuccess?.time ?? 0) >= 60
                    if logSuccess {
                        if selectedDevice.profile == .aulaF99ProBluetooth {
                            lastAULASuccess = (selectedDevice.identity, command, timestamp)
                        }
                        diagnostics.recordAsync("hid.write.accepted", fields: [
                            "connection": selectedDevice.identity.selectionID.uuidString,
                            "profile": String(describing: selectedDevice.profile),
                            "command": String(describing: command),
                        ])
                    }
                    return selectedDevice.identity
                } catch let error as NuPhyHIDError {
                    lastBLEMask = nil
                    diagnostics.recordAsync("hid.write.failed", fields: [
                        "error": error.description,
                        "connection": selectedDevice.identity.selectionID.uuidString,
                    ])
                    if Self.isDeviceGone(error) {
                        // The selected IOKit object no longer exists (for example a Bluetooth keyboard
                        // that woke and re-enumerated). Drop it and wait for the live device instead of
                        // closing and reopening every keyboard at the moment the user is typing.
                        handleGoneDevice(selectedDevice.device.identifier)
                    } else if selectedDevice.profile != .aulaF99ProBluetooth || error != .reportFailed(kIOReturnNotPermitted) {
                        recoverFromReportFailure(error, productName: selectedDevice.trimmedName, profile: selectedDevice.profile)
                    }
                    throw error
                }
            }
        }
    }

    private func startManager() {
        guard !isStopped, manager == nil, cancellingSessionID == nil else { return }
        guard checkAccess() == .granted else {
            publish(.unavailable(.permissionDenied))
            return
        }

        let sessionID = UUID()
        let callbacks = HIDSessionCallbacks(
            matched: { [weak self] device in self?.handleMatchedDevice(device, sessionID: sessionID) },
            removed: { [weak self] device in self?.handleRemovedDevice(device, sessionID: sessionID) },
            cancelled: { [weak self] in self?.managerDidCancel(sessionID: sessionID) }
        )
        let manager: any HIDManagerSession
        do {
            manager = try makeManager(queue, callbacks)
        } catch {
            publish(.unavailable(error as? NuPhyHIDError ?? .managerOpenFailed(kIOReturnError)))
            scheduleManagerStart(after: reconnectBackoff.nextDelay())
            return
        }

        self.manager = manager
        activeSessionID = sessionID
        goneDevices = []
        manager.activate()
        selectConnectedDevice(from: manager, sessionID: sessionID)
    }

    private func refreshManager() {
        guard checkAccess() == .granted else {
            recoveryDevice = nil
            selectedDevice = nil
            reconnectBackoff.reset()
            pendingRestartDelay = nil
            restartWorkItem?.cancel()
            restartWorkItem = nil
            cancelManager()
            publish(.unavailable(.permissionDenied))
            return
        }

        reconnectBackoff.reset()
        if cancellingSessionID != nil {
            pendingRestartDelay = 0
        } else if let manager, let activeSessionID {
            selectConnectedDevice(from: manager, sessionID: activeSessionID)
        } else {
            restartWorkItem?.cancel()
            restartWorkItem = nil
            startManager()
        }
    }

    private func rebuildManagerSession() {
        guard !isStopped else { return }
        guard checkAccess() == .granted else {
            refreshManager()
            return
        }

        restartWorkItem?.cancel()
        restartWorkItem = nil
        reconnectBackoff.reset()

        let previous = selectedDevice.map { ($0.trimmedName, $0.profile) } ?? recoveryDevice
        selectedDevice = nil
        if let previous {
            recoveryDevice = previous
            publish(.connected(productName: previous.0, profile: previous.1, delivery: .rebuilding))
        }

        if cancellingSessionID != nil {
            pendingRestartDelay = 0
        } else if manager != nil {
            pendingRestartDelay = 0
            cancelManager()
        } else {
            pendingRestartDelay = nil
            startManager()
        }
    }

    private func selectConnectedDevice(from manager: any HIDManagerSession, sessionID: UUID) {
        guard activeSessionID == sessionID else { return }
        let devices = manager.devices
        if let selectedDevice, !devices.contains(where: { $0.identifier == selectedDevice.device.identifier }) {
            self.selectedDevice = nil
        }
        var best: (device: any HIDDeviceHandle, properties: HIDDeviceProperties, profile: NuPhyHIDDeviceProfile)?
        for device in devices where !goneDevices.contains(device.identifier) {
            let props = device.properties
            guard let matched = Self.profile(for: props) else { continue }
            if best == nil || matched.rawValue < best!.profile.rawValue {
                best = (device, props, matched)
            }
        }
        guard let best else {
            selectedDevice = nil
            recoveryDevice = nil
            publish(.disconnected)
            return
        }
        applyMatchedDevice(
            best.device,
            properties: best.properties,
            profile: best.profile,
            sessionID: sessionID,
            verifySelectedPresent: false
        )
    }

    private func handleMatchedDevice(_ device: any HIDDeviceHandle, sessionID: UUID) {
        guard activeSessionID == sessionID else { return }
        goneDevices.remove(device.identifier)
        let props = device.properties
        guard let matchedProfile = Self.profile(for: props) else { return }
        applyMatchedDevice(
            device,
            properties: props,
            profile: matchedProfile,
            sessionID: sessionID,
            verifySelectedPresent: true
        )
    }

    private func applyMatchedDevice(
        _ device: any HIDDeviceHandle,
        properties: HIDDeviceProperties,
        profile matchedProfile: NuPhyHIDDeviceProfile,
        sessionID: UUID,
        verifySelectedPresent: Bool
    ) {
        if verifySelectedPresent, let selectedDevice, let manager,
           !manager.devices.contains(where: { $0.identifier == selectedDevice.device.identifier }) {
            self.selectedDevice = nil
        }
        if let selectedDevice {
            if selectedDevice.device.identifier == device.identifier { return }
            if selectedDevice.profile.rawValue <= matchedProfile.rawValue { return }
        }

        let wasRecovering = recoveryDevice != nil
        let identity = HIDConnectionIdentity(sessionID: sessionID, deviceID: device.identifier)
        let selection = SelectedDevice(device: device, properties: properties, profile: matchedProfile, identity: identity)
        selectedDevice = selection
        lastBLEMask = nil
        recoveryDevice = nil
        if !wasRecovering { reconnectBackoff.reset() }
        publish(.connected(productName: selection.trimmedName, profile: matchedProfile, delivery: .rebuilding))
        diagnostics.recordAsync("hid.connection.settling", fields: [
            "connection": identity.selectionID.uuidString, "profile": String(describing: matchedProfile),
        ])
        let settled = DispatchWorkItem { [weak self] in
            guard let self, self.selectedDevice?.identity == identity else { return }
            self.publish(.connected(productName: selection.trimmedName, profile: matchedProfile, delivery: .ready(identity)))
        }
        schedule(queue, Self.connectionSettleDelay, settled)
    }

    private func handleRemovedDevice(_ device: any HIDDeviceHandle, sessionID: UUID) {
        guard activeSessionID == sessionID,
              let selectedDevice,
              selectedDevice.device.identifier == device.identifier else {
            if activeSessionID == sessionID { goneDevices.insert(device.identifier) }
            return
        }
        goneDevices.insert(device.identifier)
        self.selectedDevice = nil
        recoveryDevice = nil
        reconnectBackoff.reset()
        if let manager {
            selectConnectedDevice(from: manager, sessionID: sessionID)
            return
        }
        publish(.disconnected)
    }

    static func isDeviceGone(_ error: NuPhyHIDError) -> Bool {
        // 0x10000003 is MACH_SEND_INVALID_DEST: the device's port was destroyed.
        error == .reportFailed(0x10000003) || error == .reportFailed(kIOReturnNoDevice)
    }

    private func handleGoneDevice(_ identifier: UInt64) {
        goneDevices.insert(identifier)
        selectedDevice = nil
        diagnostics.recordAsync("hid.device.gone", fields: ["device": String(identifier, radix: 16)])
        if let manager, let activeSessionID {
            selectConnectedDevice(from: manager, sessionID: activeSessionID)
        } else {
            publish(.disconnected)
        }
    }

    private func recoverFromReportFailure(_ error: NuPhyHIDError, productName: String, profile: NuPhyHIDDeviceProfile) {
        recoveryDevice = (productName, profile)
        selectedDevice = nil
        publish(.connected(productName: productName, profile: profile, delivery: .recovering(error)))
        pendingRestartDelay = reconnectBackoff.nextDelay()
        cancelManager()
    }

    private func cancelManager() {
        guard let manager, let activeSessionID else { return }
        self.manager = nil
        self.activeSessionID = nil
        selectedDevice = nil
        cancellingSessionID = activeSessionID
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, self.cancellingSessionID == activeSessionID, !self.isStopped else { return }
            self.publish(.unavailable(.cancellationTimedOut))
        }
        cancellationWatchdog?.cancel()
        cancellationWatchdog = watchdog
        schedule(queue, 10, watchdog)
        manager.cancel()
    }

    private func managerDidCancel(sessionID: UUID) {
        guard cancellingSessionID == sessionID else { return }
        cancellationWatchdog?.cancel()
        cancellationWatchdog = nil
        cancellingSessionID = nil
        guard let delay = pendingRestartDelay, !isStopped else { return }
        pendingRestartDelay = nil
        scheduleManagerStart(after: delay)
    }

    private func scheduleManagerStart(after delay: TimeInterval) {
        guard !isStopped else { return }
        restartWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restartWorkItem = nil
            self.startManager()
        }
        restartWorkItem = workItem
        schedule(queue, delay, workItem)
    }

    private func publish(_ state: NuPhyHIDConnectionState) {
        guard state != currentState else { return }
        currentState = state
        diagnostics.recordAsync("hid.connection", fields: ["state": String(describing: state)])
        stateContinuation.yield(state)
    }
}

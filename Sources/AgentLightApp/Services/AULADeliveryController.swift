import AgentLightCore
import AgentLightHID
import Foundation
import IOKit.hid
import Observation

@MainActor
@Observable
final class AULADeliveryController {
    private(set) var notice: String?
    private let keyboard: any KeyboardControlling
    private let environment: @MainActor () -> AULAPauseReason?
    private let clock: @MainActor () -> TimeInterval
    private let diagnostics: RecoveryDiagnostics
    private var connection: HIDConnectionIdentity?
    private var command: AgentLightCommand = .idle
    private var accepted: AgentLightCommand?
    private var generation: UInt64 = 0
    private(set) var inFlight = false
    private var retryAt: TimeInterval = 0
    private var lastPause: AULAPauseReason?

    init(
        keyboard: any KeyboardControlling,
        environment: @escaping @MainActor () -> AULAPauseReason?,
        clock: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        diagnostics: RecoveryDiagnostics = .shared
    ) {
        self.keyboard = keyboard
        self.environment = environment
        self.clock = clock
        self.diagnostics = diagnostics
    }

    func connect(_ identity: HIDConnectionIdentity?) {
        guard connection != identity else { return }
        connection = identity
        generation &+= 1
        accepted = nil
        retryAt = 0
        notice = nil
    }

    func update(_ target: AgentLightCommand, refresh: Bool = false) {
        if command != target { command = target; generation &+= 1 }
        let pause = environment()
        if pause != lastPause {
            generation &+= 1
            accepted = nil
            retryAt = 0
            lastPause = pause
            diagnostics.recordAsync("aula.pause.changed", fields: ["reason": pause?.rawValue ?? "resumed"])
        }
        if let pause { notice = pause.message; return }
        guard clock() >= retryAt else { return }
        guard let connection, !inFlight else { return }
        if target == .idle {
            // The keyboard returns to its stock effect by itself once real-time refreshes stop.
            // The factory-effect report (0x03) is never sent: it blocks typing for seconds.
            if accepted != .idle {
                accepted = .idle
                diagnostics.recordAsync("aula.idle", fields: ["connection": connection.selectionID.uuidString])
            }
            notice = nil
            return
        }
        guard accepted != target || (refresh && target != .idle) else { notice = nil; return }
        let attemptGeneration = generation
        inFlight = true
        Task {
            // Recheck after scheduling, before admitting a hardware write.
            guard self.connection == connection, generation == attemptGeneration, environment() == nil else {
                inFlight = false
                update(command)
                return
            }
            do {
                try await keyboard.send(target, connection: connection)
                inFlight = false
                // A changed target does not undo a successful write on the same connection.
                if self.connection == connection, environment() == nil {
                    if accepted != target {
                        diagnostics.recordAsync("aula.delivery.accepted", fields: [
                            "command": String(describing: target), "connection": connection.selectionID.uuidString,
                        ])
                    }
                    accepted = target
                    if generation == attemptGeneration { notice = nil }
                }
                update(command)
            } catch {
                inFlight = false
                guard self.connection == connection, generation == attemptGeneration else {
                    update(command)
                    return
                }
                accepted = nil
                retryAt = clock() + 30
                if let pause = environment() {
                    notice = pause.message
                } else if error as? NuPhyHIDError == .reportFailed(kIOReturnNotPermitted) {
                    notice = AULAPauseReason.accessDenied.message
                } else {
                    notice = error.localizedDescription
                }
                diagnostics.recordAsync("aula.delivery.failed", fields: ["error": error.localizedDescription])
            }
        }
    }
}

@preconcurrency import AppKit
import Carbon

enum AULAPauseReason: String {
    case sleeping, secureInput, accessDenied

    var message: String {
        switch self {
        case .sleeping: "AULA 灯光已暂停，屏幕唤醒后自动恢复"
        case .secureInput: "系统安全输入已开启，AULA 灯光将在解除后自动恢复"
        case .accessDenied: "系统暂不允许 AULA 灯光写入，30 秒后重试"
        }
    }
}

typealias AULAPowerMonitor = SystemLifecycleMonitor

@MainActor
final class SystemLifecycleMonitor {
    private let center: NotificationCenter
    private var observers: [NSObjectProtocol] = []
    private var sleeping = false
    private var screenSleeping: Bool

    init(
        center: NotificationCenter = NSWorkspace.shared.notificationCenter,
        screenSleeping: Bool = CGDisplayIsAsleep(CGMainDisplayID()) != 0,
        resumeHandler: (@MainActor @Sendable () -> Void)? = nil,
        powerChanged: (@MainActor () -> Void)? = nil
    ) {
        self.center = center
        self.screenSleeping = screenSleeping
        let notifications: [Notification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.screensDidWakeNotification,
        ]
        for name in notifications {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch name {
                    case NSWorkspace.willSleepNotification: self.sleeping = true
                    case NSWorkspace.didWakeNotification: self.sleeping = false
                    case NSWorkspace.screensDidSleepNotification: self.screenSleeping = true
                    case NSWorkspace.screensDidWakeNotification: self.screenSleeping = false
                    default: break
                    }
                    powerChanged?()
                    if name == NSWorkspace.didWakeNotification {
                        resumeHandler?()
                    }
                }
            })
        }
    }

    convenience init(
        center: NotificationCenter = NSWorkspace.shared.notificationCenter,
        screenSleeping: Bool = CGDisplayIsAsleep(CGMainDisplayID()) != 0,
        changed: @escaping @MainActor () -> Void
    ) {
        self.init(center: center, screenSleeping: screenSleeping, resumeHandler: nil, powerChanged: changed)
    }

    /// Between willSleep and didWake, including dark wakes. No keyboard writes happen then,
    /// so a write can never be the reason the Mac leaves sleep.
    var isSystemSleeping: Bool { sleeping }

    func pauseReason(secureInput: Bool = IsSecureEventInputEnabled()) -> AULAPauseReason? {
        if sleeping || screenSleeping { return .sleeping }
        return secureInput ? .secureInput : nil
    }

    deinit {
        for observer in observers {
            center.removeObserver(observer)
        }
    }
}

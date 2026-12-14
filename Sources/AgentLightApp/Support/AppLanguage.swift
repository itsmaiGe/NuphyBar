import Foundation
import SwiftUI

enum AppText {
    case settings, quit, window, closeWindow, agentTab, keyboardTab, aboutTab
    case agentIntegrations, codexApprovalRequired, unavailable, connect, pending, remove, connected
    case connectionStatus, lightStatus, bluetoothConnected, wiredConnected, checkAgain, allowAccess
    case compatibleKeyboard, checkingKeyboard, accessRequired, keyboardNotFound, keyboardRecovering
    case keyboardSendFailed, recoveryDiagnostics, exportDiagnostics
    case working, blueFlow, thinking, redBreath, toolRunning, solidRed, outputting, yellowBreath
    case waiting, amberFlash, permissionRequired, blueFastBreath, taskComplete, greenBreath, solidGreen
    case error, redFlash, idle, factoryEffect
    case fullKeyboardRed, fullKeyboardYellow, fullKeyboardBlue, fullKeyboardGreen
    case language, launchAtLogin, launchAtLoginApproval, launchAtLoginFailed, aboutDescription, followOnX

    var copy: (zh: String, en: String) {
        switch self {
        case .settings: ("设置", "Settings")
        case .quit: ("退出", "Quit")
        case .window: ("窗口", "Window")
        case .closeWindow: ("关闭窗口", "Close Window")
        case .agentTab: ("Agent", "Agent")
        case .keyboardTab: ("键盘", "Keyboard")
        case .aboutTab: ("关于", "About")
        case .agentIntegrations: ("Agent 接入", "Agent Integrations")
        case .codexApprovalRequired: (
            "Codex Hooks 尚未获准运行。请在 Codex 的 /hooks 中确认，然后重新打开任务。",
            "Codex hooks need approval. Confirm them in Codex /hooks, then reopen the task."
        )
        case .unavailable: ("未检测到", "Not Found")
        case .connect: ("接入", "Connect")
        case .pending: ("待确认", "Pending")
        case .remove: ("移除", "Remove")
        case .connected: ("已接入", "Connected")
        case .connectionStatus: ("连接状态", "Connection")
        case .lightStatus: ("灯光状态", "Light Status")
        case .bluetoothConnected: ("蓝牙已连接", "Bluetooth Connected")
        case .wiredConnected: ("有线已连接", "USB Connected")
        case .checkAgain: ("重新检测", "Check Again")
        case .allowAccess: ("允许访问", "Allow Access")
        case .compatibleKeyboard: ("兼容键盘", "Compatible Keyboard")
        case .checkingKeyboard: ("正在检查键盘…", "Checking keyboard…")
        case .accessRequired: ("需要键盘访问权限", "Keyboard access required")
        case .keyboardNotFound: ("未找到兼容键盘", "No compatible keyboard found")
        case .keyboardRecovering: ("正在恢复键盘连接…", "Recovering keyboard connection…")
        case .keyboardSendFailed: ("灯光发送失败", "Light status delivery failed")
        case .recoveryDiagnostics: ("恢复诊断", "Recovery Diagnostics")
        case .exportDiagnostics: ("导出", "Export")
        case .working: ("工作中", "Working")
        case .blueFlow: ("蓝色流光", "Blue Flow")
        case .thinking: ("正在思考", "Thinking")
        case .redBreath: ("红色慢呼吸", "Slow Red Breath")
        case .toolRunning: ("执行工具", "Tool Running")
        case .solidRed: ("红色常亮", "Solid Red")
        case .outputting: ("正在输出", "Outputting")
        case .yellowBreath: ("黄色慢呼吸", "Slow Yellow Breath")
        case .waiting: ("等待操作", "Waiting")
        case .amberFlash: ("琥珀闪烁", "Amber Flash")
        case .permissionRequired: ("等待确认", "Permission Required")
        case .blueFastBreath: ("蓝色快呼吸", "Fast Blue Breath")
        case .taskComplete: ("任务完成", "Complete")
        case .greenBreath: ("绿色呼吸", "Green Breath")
        case .solidGreen: ("绿色常亮", "Solid Green")
        case .error: ("发生错误", "Error")
        case .redFlash: ("红色快闪", "Fast Red Flash")
        case .idle: ("待机", "Idle")
        case .factoryEffect: ("恢复原厂灯效", "Factory Effect")
        case .fullKeyboardRed: ("整键红色常亮", "Full-key Red")
        case .fullKeyboardYellow: ("整键黄色常亮", "Full-key Yellow")
        case .fullKeyboardBlue: ("整键蓝色常亮", "Full-key Blue")
        case .fullKeyboardGreen: ("整键绿色常亮", "Full-key Green")
        case .language: ("语言", "Language")
        case .launchAtLogin: ("开机时自动启动", "Launch at Login")
        case .launchAtLoginApproval: ("需要在系统设置的登录项中允许 NuphyBar", "Allow NuphyBar in System Settings > Login Items")
        case .launchAtLoginFailed: ("无法更改开机自启：", "Could not change launch at login:")
        case .aboutDescription: ("让兼容键盘显示本机 Agent 状态", "Show local Agent status on compatible keyboards")
        case .followOnX: ("作者麦格 · 在 X 上关注我", "Maige · Follow me on X")
        }
    }
}

enum AppLanguage: String, CaseIterable, Identifiable {
    static let storageKey = "appLanguage"

    case simplifiedChinese = "zh-Hans"
    case english = "en"

    var id: String { rawValue }
    var nativeName: String { self == .simplifiedChinese ? "简体中文" : "English" }
    var locale: Locale { Locale(identifier: rawValue) }

    static var current: AppLanguage {
        UserDefaults.standard.string(forKey: storageKey).flatMap(AppLanguage.init) ?? .simplifiedChinese
    }

    func text(_ key: AppText) -> String {
        self == .simplifiedChinese ? key.copy.zh : key.copy.en
    }

    func integrationSaved(providerName: String) -> String {
        self == .simplifiedChinese
            ? "更改已保存，请重新打开 \(providerName) 任务。"
            : "Changes saved. Reopen your \(providerName) task."
    }
}

private struct AppLanguageEnvironmentKey: EnvironmentKey {
    static let defaultValue = AppLanguage.simplifiedChinese
}

extension EnvironmentValues {
    var appLanguage: AppLanguage {
        get { self[AppLanguageEnvironmentKey.self] }
        set { self[AppLanguageEnvironmentKey.self] = newValue }
    }
}

extension Notification.Name {
    static let nuphyBarLanguageDidChange = Notification.Name("NuphyBarLanguageDidChange")
}

import AgentLightHID
import SwiftUI

struct KeyboardSettingsView: View {
    @Environment(\.appLanguage) private var language
    @Bindable var model: AppModel

    var body: some View {
        SettingsPage {
            SettingsGroup(title: language.text(.connectionStatus)) {
                HStack(spacing: 9) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(NuphyBarTheme.secondaryText)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(keyboardName)
                            .font(.system(size: SettingsLayout.primaryTextSize, weight: .medium))
                        HStack(spacing: 5) {
                            Circle()
                                .fill(statusColor)
                                .frame(width: 6, height: 6)
                            Text(statusText)
                                .font(.system(size: SettingsLayout.secondaryTextSize))
                                .foregroundStyle(NuphyBarTheme.secondaryText)
                        }
                    }

                    Spacer()

                    if model.hidAccessState == .granted {
                        Button(language.text(.checkAgain)) { model.refreshConnection() }
                            .font(.system(size: SettingsLayout.actionTextSize))
                            .controlSize(.small)
                    } else {
                        Button(language.text(.allowAccess)) { model.requestHIDAccess() }
                            .font(.system(size: SettingsLayout.actionTextSize))
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    }
                }
                .frame(height: 44)

                Divider()

                HStack {
                    Text(language.text(.recoveryDiagnostics))
                        .font(.system(size: SettingsLayout.primaryTextSize))
                    Spacer()
                    Button(language.text(.exportDiagnostics)) { model.exportRecoveryDiagnostics() }
                        .font(.system(size: SettingsLayout.actionTextSize))
                        .controlSize(.small)
                }
                .frame(height: 36)
            }

            SettingsGroup(title: language.text(.lightStatus)) {
                LightStatusList(profile: lightingProfile)
            }

            if let notice = model.aulaNotice { SettingsNotice(text: notice, isError: false) }
            if let keyboardError = model.keyboardError { SettingsNotice(text: keyboardError, isError: true) }
            if let agentStateError = model.agentStateError { SettingsNotice(text: agentStateError, isError: true) }
            if let diagnosticsError = model.diagnosticsError { SettingsNotice(text: diagnosticsError, isError: true) }
        }
    }

    private var keyboardName: String {
        model.keyboardModel?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? language.text(.compatibleKeyboard)
    }

    private var statusColor: Color {
        if model.aulaNotice != nil { return .orange }
        if model.keyboardError != nil { return .red }
        if model.isDeliveryReady { return .green }
        return model.hidAccessState == .granted ? .orange : .red
    }

    private var statusText: String {
        if let notice = model.aulaNotice { return notice }
        if model.isConnected {
            if model.keyboardError != nil { return language.text(.keyboardSendFailed) }
            if !model.isDeliveryReady { return language.text(.keyboardRecovering) }
            return language.text(lightingProfile == .halo75USB ? .wiredConnected : .bluetoothConnected)
        }
        switch model.hidAccessState {
        case .unknown: return language.text(.checkingKeyboard)
        case .denied: return language.text(.accessRequired)
        case .granted: return language.text(.keyboardNotFound)
        }
    }

    private var lightingProfile: KeyboardLightingProfile {
        model.keyboardProfile.map(KeyboardLightingProfile.init)
            ?? KeyboardLightingProfile(productName: model.keyboardModel)
    }
}

enum KeyboardLightingProfile: Equatable {
    case air60Bluetooth
    case halo75Bluetooth
    case halo75USB
    case aulaF99ProBluetooth

    init(profile: NuPhyHIDDeviceProfile) {
        switch profile {
        case .halo75V2USB: self = .halo75USB
        case .halo75V2Bluetooth: self = .halo75Bluetooth
        case .air60V2Bluetooth: self = .air60Bluetooth
        case .aulaF99ProBluetooth: self = .aulaF99ProBluetooth
        }
    }

    init(productName: String?) {
        guard let name = productName?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            self = .air60Bluetooth
            return
        }
        if name.caseInsensitiveCompare("NuPhy Halo75 V2 NuphyBar") == .orderedSame {
            self = .halo75USB
        } else if name.caseInsensitiveCompare("AULA-F99Pro 5.0") == .orderedSame {
            self = .aulaF99ProBluetooth
        } else if name.range(of: #"^NuPhy Halo75 V2(?:-[1-3])?$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            self = .halo75Bluetooth
        } else {
            self = .air60Bluetooth
        }
    }
}

private struct LightStatusList: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.isSettingsWindowVisible) private var isWindowVisible
    let profile: KeyboardLightingProfile

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 9) {
                    strip(item.effect)
                        .frame(width: 18)

                    Text(language.text(item.title))
                        .font(.system(size: SettingsLayout.primaryTextSize, weight: .regular))

                    Spacer()

                    Text(language.text(item.detail))
                        .font(.system(size: SettingsLayout.secondaryTextSize))
                        .foregroundStyle(NuphyBarTheme.secondaryText)
                }
                .frame(height: SettingsLayout.lightRowHeight)
            }
        }
    }

    @ViewBuilder
    private func strip(_ effect: LightStripEffect) -> some View {
        let size = CGSize(width: 7, height: 26)
        if effect.isAnimated {
            TimelineView(.animation(minimumInterval: 1.0 / 12.0, paused: !isWindowVisible)) { timeline in
                LightStripPreview(effect: effect, time: timeline.date.timeIntervalSinceReferenceDate, size: size)
            }
        } else {
            LightStripPreview(effect: effect, time: 0, size: size)
        }
    }

    private var rows: [(effect: LightStripEffect, title: AppText, detail: AppText)] {
        let active: [(LightStripEffect, AppText, AppText)] = switch profile {
        case .halo75USB: [
            (.thinking, .thinking, .redBreath),
            (.toolRunning, .toolRunning, .solidRed),
            (.outputting, .outputting, .yellowBreath),
            (.permissionRequired, .permissionRequired, .blueFastBreath),
            (.solidGreen, .taskComplete, .solidGreen),
            (.error, .error, .redFlash),
        ]
        case .halo75Bluetooth: [
            (.thinking, .working, .redBreath),
            (.permissionRequired, .waiting, .blueFastBreath),
            (.solidGreen, .taskComplete, .solidGreen),
        ]
        case .air60Bluetooth: [
            (.working, .working, .blueFlow),
            (.waiting, .waiting, .amberFlash),
            (.complete, .taskComplete, .greenBreath),
        ]
        case .aulaF99ProBluetooth: [
            (.toolRunning, .working, .fullKeyboardRed),
            (.toolRunning, .toolRunning, .fullKeyboardRed),
            (.solidYellow, .outputting, .fullKeyboardYellow),
            (.solidBlue, .permissionRequired, .fullKeyboardBlue),
            (.solidGreen, .taskComplete, .fullKeyboardGreen),
            (.toolRunning, .error, .fullKeyboardRed),
        ]
        }
        return active + [(.idle, .idle, .factoryEffect)]
    }
}

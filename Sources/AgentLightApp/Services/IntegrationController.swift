import AgentLightCore
import AppKit
import Foundation

enum IntegrationStatus: Sendable, Equatable {
    case unavailable
    case available
    case needsReview
    case installed
}

actor IntegrationController {
    private let installer: IntegrationInstaller
    private let homeURL = FileManager.default.homeDirectoryForCurrentUser
    private var didMigrate = false

    init(helperPath: String) {
        self.installer = IntegrationInstaller(helperPath: helperPath)
    }

    func statuses() -> [AgentProvider: IntegrationStatus] {
        if !didMigrate {
            didMigrate = true
            try? installer.migrateLegacyArtifacts()
        }
        return Dictionary(uniqueKeysWithValues: AgentProvider.allCases.map { provider in
            if installer.isInstalled(provider) {
                return (provider, installer.isCodexTrusted(provider) ? .installed : .needsReview)
            }
            return (provider, isAvailable(provider) ? .available : .unavailable)
        })
    }

    func setInstalled(_ installed: Bool, provider: AgentProvider) throws {
        if installed {
            try installer.install(provider)
        } else {
            try installer.uninstall(provider)
        }
    }

    private func isAvailable(_ provider: AgentProvider) -> Bool {
        let fm = FileManager.default
        let paths: [String] = switch provider {
        case .codex: [homeURL.appending(path: ".codex").path]
        case .claudeCode: [homeURL.appending(path: ".claude").path]
        case .openCode: [
            homeURL.appending(path: ".config/opencode").path,
            "/opt/homebrew/bin/opencode", "/usr/local/bin/opencode",
        ]
        case .grokBuild: [homeURL.appending(path: ".grok").path]
        case .hermes: [
            homeURL.appending(path: ".hermes").path,
            homeURL.appending(path: ".local/bin/hermes").path,
            "/opt/homebrew/bin/hermes", "/usr/local/bin/hermes",
        ]
        case .openClaw: [
            homeURL.appending(path: ".openclaw").path,
            homeURL.appending(path: ".local/bin/openclaw").path,
            "/opt/homebrew/bin/openclaw", "/usr/local/bin/openclaw",
        ]
        case .antigravity: [homeURL.appending(path: ".gemini/antigravity").path]
        }
        if provider == .antigravity,
           NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity") != nil {
            return true
        }
        return paths.contains { fm.fileExists(atPath: $0) }
    }
}

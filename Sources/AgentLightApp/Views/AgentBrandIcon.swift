import AppKit
import AgentLightCore
import SwiftUI

struct AgentBrandIcon: View {
    @MainActor private static var imageCache: [AgentProvider: NSImage] = [:]

    let provider: AgentProvider
    var size: CGFloat = 24

    var body: some View {
        Group {
            if provider == .openCode {
                OpenCodeBrandMark()
            } else if let image = Self.cachedImage(for: provider) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                ResourceFallbackMark(provider: provider)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @MainActor
    private static func cachedImage(for provider: AgentProvider) -> NSImage? {
        if let cached = imageCache[provider] { return cached }
        guard let asset = AgentBrandAsset.forProvider(provider),
              let url = Bundle.main.url(forResource: asset.name, withExtension: asset.extension),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = provider == .codex
        imageCache[provider] = image
        return image
    }
}

struct AgentBrandAsset: Equatable {
    let name: String
    let `extension`: String

    static func forProvider(_ provider: AgentProvider) -> AgentBrandAsset? {
        switch provider {
        case .codex: AgentBrandAsset(name: "Codex", extension: "png")
        case .claudeCode: AgentBrandAsset(name: "ClaudeCode", extension: "png")
        case .openCode: nil
        case .grokBuild: AgentBrandAsset(name: "GrokBuild", extension: "svg")
        case .hermes: AgentBrandAsset(name: "Hermes", extension: "png")
        case .openClaw: AgentBrandAsset(name: "OpenClaw", extension: "png")
        case .antigravity: AgentBrandAsset(name: "Antigravity", extension: "png")
        }
    }
}

private struct ResourceFallbackMark: View {
    let provider: AgentProvider

    var body: some View {
        switch provider {
        case .codex:
            Image(systemName: "sparkle").font(.system(size: 17, weight: .semibold))
        case .claudeCode:
            Text("A")
                .font(.system(size: 18, weight: .bold, design: .serif))
                .foregroundStyle(Color(red: 0.83, green: 0.39, blue: 0.25))
        case .grokBuild, .hermes, .openClaw, .antigravity:
            Image(systemName: "app.dashed").font(.system(size: 17, weight: .regular))
        case .openCode:
            EmptyView()
        }
    }
}

struct OpenCodeBrandPalette: Equatable {
    let primaryRGB: UInt32
    let secondaryRGB: UInt32

    static let light = OpenCodeBrandPalette(primaryRGB: 0x211E1E, secondaryRGB: 0xCFCECD)
    static let dark = OpenCodeBrandPalette(primaryRGB: 0xF1ECEC, secondaryRGB: 0x4B4646)
}

private struct OpenCodeBrandMark: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 300
            let xOffset = (size.width - 300 * scale) / 2
            let yOffset = (size.height - 300 * scale) / 2
            let palette = colorScheme == .dark ? OpenCodeBrandPalette.dark : .light
            let rect: (CGFloat, CGFloat, CGFloat, CGFloat) -> Path = { x, y, w, h in
                Path(CGRect(x: xOffset + x * scale, y: yOffset + y * scale, width: w * scale, height: h * scale))
            }
            let primary = Color(rgb: palette.primaryRGB)
            for (x, y, w, h) in [(30, 0, 240, 60), (30, 60, 60, 60), (210, 60, 60, 60), (30, 120, 240, 180)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                context.fill(rect(x, y, w, h), with: .color(primary))
            }
            context.fill(rect(90, 120, 120, 120), with: .color(Color(rgb: palette.secondaryRGB)))
        }
    }
}

private extension Color {
    init(rgb: UInt32) {
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
    }
}

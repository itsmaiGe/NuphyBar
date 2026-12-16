import Darwin
import Foundation

/// Process facts captured once by a hook process.
public struct AgentProcessContext: Equatable, Sendable {
    /// The agent process that ran the hook (exact pid and start time).
    public var owner: AgentProcessOwner?
    /// Another agent runs above the owner in the process tree, so this task is part of that agent's work.
    public var nested: Bool
    /// The owner is the Codex app server started by the Codex or ChatGPT desktop app.
    public var codexDesktopServer: Bool
    /// When the hook process started, in seconds since 1970. Hooks start in the agent's event
    /// order even when they finish out of order, so this is the event time.
    public var invocationTime: Double?

    public init(owner: AgentProcessOwner? = nil, nested: Bool = false, codexDesktopServer: Bool = false,
                invocationTime: Double? = nil) {
        self.owner = owner
        self.nested = nested
        self.codexDesktopServer = codexDesktopServer
        self.invocationTime = invocationTime
    }

    static let desktopHosts = [
        "/ChatGPT.app/Contents/MacOS/ChatGPT",
        "/Codex.app/Contents/MacOS/Codex",
        "/Codex (Aperitif).app/Contents/MacOS/Codex (Aperitif)",
    ]

    public static func capture(provider: AgentProvider) -> AgentProcessContext {
        var context = AgentProcessContext()
        if let info = AgentProcessOwner.information(getpid()) {
            context.invocationTime = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
        }
        let resolved = resolve(ancestry(from: getppid()), provider: provider)
        context.owner = resolved.owner
        context.nested = resolved.nested
        context.codexDesktopServer = resolved.codexDesktopServer
        return context
    }

    /// Picks the nearest process of `provider` as the owner and classifies what runs above it.
    static func resolve(_ chain: [Ancestor], provider: AgentProvider) -> AgentProcessContext {
        var context = AgentProcessContext()
        guard let index = chain.firstIndex(where: {
            AgentProcessOwner.matchesExecutable(URL(fileURLWithPath: $0.path), provider: provider)
        }) else { return context }
        context.owner = chain[index].owner
        let above = chain[(index + 1)...]
        context.codexDesktopServer = provider == .codex
            && above.first.map { parent in desktopHosts.contains { parent.path.hasSuffix($0) } } == true
        // Only another kind of agent makes this task part of someone else's work. Codex CLI, for
        // example, runs its hooks under a child `codex` app-server process of the same CLI.
        context.nested = above.contains { isAgentExecutable(URL(fileURLWithPath: $0.path), other: provider) }
        return context
    }

    /// Executables of agents, other than `provider`, that can start other agents.
    static func isAgentExecutable(_ url: URL, other provider: AgentProvider) -> Bool {
        (provider != .codex && AgentProcessOwner.matchesExecutable(url, provider: .codex))
            || (provider != .claudeCode && AgentProcessOwner.matchesExecutable(url, provider: .claudeCode))
    }

    struct Ancestor {
        let path: String
        let owner: AgentProcessOwner
    }

    static func ancestry(from start: Int32) -> [Ancestor] {
        var result: [Ancestor] = []
        var pid = start
        for _ in 0..<64 {
            guard pid > 1, let info = AgentProcessOwner.information(pid), let path = executablePath(pid) else { break }
            result.append(Ancestor(path: path, owner: AgentProcessOwner.identity(pid, info)))
            let parent = Int32(info.pbi_ppid)
            guard parent != pid else { break }
            pid = parent
        }
        return result
    }

    static func executablePath(_ pid: Int32) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let size = path.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard size > 0 else { return nil }
        return String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

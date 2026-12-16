import AgentLightCore
import AgentLightHID
import Darwin
import Foundation

@main
struct AgentLightCLI {
    static func main() {
        do {
            let request = try CommandLineRequest.parse(Array(CommandLine.arguments.dropFirst()))

            switch request {
            case .describe:
                print(try NuPhyHIDTransport().describe())
            case .send(let command):
                try NuPhyHIDTransport().send(command)
            case .hook(let provider, let eventName):
                let context = AgentProcessContext.capture(provider: provider)
                let payload = FileHandle.standardInput.readDataToEndOfFile()
                if let event = try HookEventMapper.map(
                    provider: provider,
                    eventName: eventName,
                    payload: payload,
                    at: context.invocationTime ?? Date().timeIntervalSince1970,
                    context: context
                ) {
                    try record(event, eventName: eventName)
                }
                if let response = HookEventMapper.response(provider: provider, eventName: eventName) {
                    FileHandle.standardOutput.write(response + Data("\n".utf8))
                }
            case .event(let provider, let sessionID, let signal):
                try record(TaskEvent(provider: provider, sessionID: sessionID, signal: signal,
                                     at: Date().timeIntervalSince1970), eventName: nil)
            }
        } catch {
            RecoveryDiagnostics.shared.record("helper.failed", fields: ["error": String(describing: type(of: error))])
            fputs("agent-light: \(error)\n", stderr)
            exit(1)
        }
    }

    /// Hooks only append the event. The menu bar app owns task state and HID access.
    private static func record(_ event: TaskEvent, eventName: String?) throws {
        try TaskJournal().append(event)
        AgentStateChangeNotification.post()
        // Tool progress is frequent; only task boundaries are worth a diagnostics write here.
        switch event.signal {
        case .activity, .implicitActivity: return
        case .begin, .end, .sessionEnded: break
        }
        var fields = [
            "provider": event.provider.rawValue,
            "session": RecoveryDiagnostics.anonymousID(event.sessionID),
            "turn": event.taskID.map(RecoveryDiagnostics.anonymousID) ?? "unavailable",
            "signal": String(describing: event.signal),
        ]
        if let eventName { fields["event"] = eventName }
        RecoveryDiagnostics.shared.record("hook.appended", fields: fields)
    }
}

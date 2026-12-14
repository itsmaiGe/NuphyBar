import Dispatch
import Foundation
import Testing
@testable import AgentLightCore

@Test("an appended event is readable before listeners are woken")
func appendedEventIsReadableBeforeNotification() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = TaskJournal(url: directory.appending(path: "events.ndjson"))
    let received = DispatchSemaphore(value: 0)
    let observation = try AgentStateChangeNotification.observe(
        on: DispatchQueue(label: "com.maige.NuphyBar.Tests.AgentStateNotification")
    ) {
        if (try? journal.read(after: nil).events.contains { $0.sessionID == "notification-test" }) == true {
            received.signal()
        }
    }

    try journal.append(TaskEvent(provider: .codex, sessionID: "notification-test", taskID: "t",
                                 signal: .begin, at: 100))
    AgentStateChangeNotification.post()
    #expect(received.wait(timeout: .now() + 1) == .success)
    withExtendedLifetime(observation) {}
}

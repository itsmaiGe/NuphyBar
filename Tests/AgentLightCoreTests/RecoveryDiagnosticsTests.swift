import Foundation
import Testing
@testable import AgentLightCore

@Test("recovery diagnostics retain only a bounded recent history")
func boundedRecoveryHistory() throws {
    let journal = RecoveryDiagnostics(capacity: 2)
    for index in 0..<4 { journal.record("event", fields: ["index": String(index)]) }
    let entries = try JSONDecoder().decode([RecoveryDiagnostics.Entry].self, from: journal.export())
    #expect(entries.count == 2)
    #expect(entries.first?.fields["index"] == "2")
}

@Test("helper and app diagnostics share a bounded persistent journal")
func sharedRecoveryHistory() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "diagnostics.json")
    let helper = RecoveryDiagnostics(url: url, capacity: 2)
    let app = RecoveryDiagnostics(url: url, capacity: 2)
    helper.record("hook.received")
    app.record("state.read")
    helper.record("state.persisted")
    let entries = try JSONDecoder().decode([RecoveryDiagnostics.Entry].self, from: app.export())
    #expect(entries.map(\.event) == ["state.read", "state.persisted"])
    let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    #expect(permissions == 0o600)
}

@Test("diagnostic identifiers are stable and do not contain the source identity")
func anonymizedRecoveryIdentity() {
    let id = RecoveryDiagnostics.anonymousID("private-session-id")
    #expect(id.count == 16)
    #expect(id == RecoveryDiagnostics.anonymousID("private-session-id"))
    #expect(id != RecoveryDiagnostics.anonymousID("different-session-id"))
}

@Test("concurrent diagnostic writers do not drop entries and preserve permissions")
func concurrentDiagnosticWrites() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "diagnostics.json")
    await withTaskGroup(of: Void.self) { group in
        for i in 0..<24 {
            group.addTask {
                RecoveryDiagnostics(url: url, capacity: 64).record("evt", fields: ["i": "\(i)"])
            }
        }
    }
    let exported = try RecoveryDiagnostics(url: url, capacity: 64).export()
    let entries = try JSONDecoder().decode([RecoveryDiagnostics.Entry].self, from: exported)
    #expect(entries.count == 24)
    let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    #expect(permissions == 0o600)
}

@Test("legacy JSON array diagnostics migrate cleanly and rotation preserves capacity")
func legacyMigrationAndRotation() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: "diagnostics.json")
    let legacy = [RecoveryDiagnostics.Entry(time: 1, event: "legacy", fields: [:])]
    try JSONEncoder().encode(legacy).write(to: url)

    let journal = RecoveryDiagnostics(url: url, capacity: 4, rotationBytes: 1024)
    for i in 0..<30 {
        journal.record("event-\(i)", fields: ["payload": String(repeating: "x", count: 80)])
    }
    let entries = try JSONDecoder().decode([RecoveryDiagnostics.Entry].self, from: journal.export())
    #expect(entries.count == 4)
    #expect(entries.map(\.event) == ["event-26", "event-27", "event-28", "event-29"])
}

@Test("async diagnostic records flush before export")
func asyncDiagnosticRecordsFlush() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "diagnostics.json")
    let journal = RecoveryDiagnostics(url: url, capacity: 10)
    journal.recordAsync("first")
    journal.recordAsync("second")
    let data = try await journal.exportAsync()
    let entries = try JSONDecoder().decode([RecoveryDiagnostics.Entry].self, from: data)
    #expect(entries.map(\.event) == ["first", "second"])
}

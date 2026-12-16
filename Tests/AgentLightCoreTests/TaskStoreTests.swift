import Foundation
import Testing
@testable import AgentLightCore

private func folder() -> URL {
    FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
}

private func event(_ session: String, turn: String? = nil, _ signal: TaskSignal, at: Double,
                   provider: AgentProvider = .codex, owner: AgentProcessOwner? = nil) -> TaskEvent {
    TaskEvent(provider: provider, sessionID: session, taskID: turn, signal: signal, at: at, owner: owner)
}

@Test("the journal returns only complete new lines and survives truncation")
func journalReadsIncrementally() throws {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let journal = TaskJournal(url: dir.appending(path: "events.ndjson"))
    #expect(try journal.read(after: nil).events.isEmpty)
    try journal.append(event("a", turn: "1", .begin, at: 1))
    try journal.append(event("a", turn: "1", .end(.completed), at: 2))
    var batch = try journal.read(after: nil)
    #expect(batch.events.map(\.signal) == [.begin, .end(.completed)])
    // A partial line written by a hook that has not finished yet is left for the next read.
    let handle = try FileHandle(forWritingTo: journal.url)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(#"{"provider":"codex""#.utf8))
    try handle.close()
    let partial = try journal.read(after: batch.cursor)
    #expect(partial.events.isEmpty)
    #expect(partial.cursor == batch.cursor)
    // Compaction only happens when nothing new was appended.
    #expect(try journal.compact(through: batch.cursor) == batch.cursor)
    try FileManager.default.removeItem(at: journal.url)
    try journal.append(event("b", .begin, at: 3))
    batch = try journal.read(after: batch.cursor) // replaced file: read from the start
    #expect(batch.events.map(\.sessionID) == ["b"])
    let compacted = try journal.compact(through: batch.cursor)
    #expect(compacted.offset == 0)
    try journal.append(event("c", .begin, at: 4))
    #expect(try journal.read(after: compacted).events.map(\.sessionID) == ["c"])
}

@Test("concurrent appenders never lose or interleave events")
func journalConcurrentAppends() async throws {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let journal = TaskJournal(url: dir.appending(path: "events.ndjson"))
    try await withThrowingTaskGroup(of: Void.self) { group in
        for writer in 0..<8 {
            group.addTask {
                for index in 0..<100 {
                    try journal.append(event("w\(writer)", turn: "t\(index)", .activity(.working), at: Double(index)))
                }
            }
        }
        try await group.waitForAll()
    }
    let batch = try journal.read(after: nil)
    #expect(batch.events.count == 800)
    #expect(batch.rejected == 0)
}

@Test("the store resumes active tasks after a restart and compacts the journal")
func storeRestartAndCompaction() throws {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let journal = TaskJournal(url: dir.appending(path: "events.ndjson"))
    let snapshot = dir.appending(path: "tasks.json")
    var store = TaskStore(journal: journal, snapshotURL: snapshot, ownerStatus: { _ in .alive })
    try journal.append(event("long", turn: "t", .begin, at: 1))
    // Enough finished work to cross the compaction threshold.
    var index = 0
    while (try FileManager.default.attributesOfItem(atPath: journal.url.path)[.size] as? Int ?? 0)
            < Int(TaskStore.compactionThreshold) {
        try journal.append(event("s\(index % 5)", turn: "x\(index)", .begin, at: Double(2 + index)))
        try journal.append(event("s\(index % 5)", turn: "x\(index)", .end(.completed), at: Double(2 + index) + 0.5))
        index += 1
    }
    try store.ingest(now: 10_000)
    #expect(try FileManager.default.attributesOfItem(atPath: journal.url.path)[.size] as? Int == 0)
    #expect(store.board.activeTasks.keys.map(\.sessionID) == ["long"])
    #expect(try FileManager.default.attributesOfItem(atPath: snapshot.path)[.posixPermissions] as? Int == 0o600)

    store = TaskStore(journal: journal, snapshotURL: snapshot, ownerStatus: { _ in .alive })
    #expect(store.board.activeTasks.keys.map(\.sessionID) == ["long"])
    try journal.append(event("long", turn: "t", .end(.completed), at: 10_001))
    try store.ingest(now: 10_001)
    #expect(store.board.activeTasks.isEmpty)
    #expect(store.presentation(now: 10_001).command == .complete)
}

@Test("replaying the same journal twice does not restart ended tasks")
func storeReplayIsIdempotent() throws {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let journal = TaskJournal(url: dir.appending(path: "events.ndjson"))
    try journal.append(event("a", turn: "1", .begin, at: 1))
    try journal.append(event("a", turn: "1", .end(.completed), at: 2))
    try journal.append(event("c", .begin, at: 3, provider: .claudeCode))
    try journal.append(event("c", .end(.completed), at: 4, provider: .claudeCode))
    let store = TaskStore(journal: journal, snapshotURL: dir.appending(path: "tasks.json"),
                          ownerStatus: { _ in .alive })
    let batch = try journal.read(after: nil)
    try store.apply(batch.events, now: 100)
    try store.apply(batch.events, now: 100) // a crash between saving and compaction replays the journal
    #expect(store.board.activeTasks.isEmpty)
}

@Test("implicit activity starts a task for agents without a request signal")
func implicitActivity() {
    var board = TaskBoard()
    board.apply(event("h", .implicitActivity(.working), at: 1, provider: .hermes), now: 1)
    #expect(board.presentation(now: 1).command == .working)
    board.apply(event("h", .implicitActivity(.waiting), at: 2, provider: .hermes), now: 2)
    #expect(board.presentation(now: 2).command == .waiting)
    board.apply(event("h", .end(.completed), at: 3, provider: .hermes), now: 3)
    board.apply(event("h", .implicitActivity(.working), at: 2.5, provider: .hermes), now: 3) // late
    #expect(board.presentation(now: 3).command == .complete)
    #expect(board.activeTasks.isEmpty)
}

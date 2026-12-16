import Foundation
import Testing
@testable import AgentLightCore

// Requirement-level scenarios for the task lifecycle core. Times are seconds.
// R-numbers refer to the user's requirements:
// R1 idle without a user task, R2 red/blue/green/idle, R3 stop equals completion,
// R4 no duration limit, R5 parallel tasks are independent, R6 recovery when the agent process exits,
// R7 opening apps and background work do not light.

private func event(_ provider: AgentProvider = .codex, session: String = "s1", turn: String? = nil,
                   _ signal: TaskSignal, at: Double, owner: AgentProcessOwner? = nil,
                   nested: Bool = false) -> TaskEvent {
    TaskEvent(provider: provider, sessionID: session, taskID: turn, signal: signal, at: at,
              owner: owner, nested: nested)
}

@Test("R1/R7: signals without a user start never light the keyboard")
func strayActivityIsIgnored() {
    var board = TaskBoard()
    // A Codex scheduled automation emits tool and stop hooks without UserPromptSubmit.
    for (offset, signal) in [TaskSignal.activity(.toolRunning), .activity(.working), .end(.completed)].enumerated() {
        board.apply(event(turn: "auto", signal, at: 100 + Double(offset)), now: 100 + Double(offset))
        #expect(board.presentation(now: 100 + Double(offset)).command == .idle)
    }
    // Opening an agent and ending its session without a request.
    board.apply(event(.claudeCode, session: "open-only", .sessionEnded, at: 110), now: 110)
    #expect(board.presentation(now: 110).command == .idle)
    #expect(board.sessions.isEmpty)
}

@Test("R2: a request is red, an approval is blue, the ending is green for 15 seconds, then idle")
func basicLifecycle() {
    var board = TaskBoard()
    board.apply(event(turn: "t1", .begin, at: 100), now: 100)
    #expect(board.presentation(now: 100).command == .working)
    board.apply(event(turn: "t1", .activity(.waiting), at: 101), now: 101)
    #expect(board.presentation(now: 101).command == .waiting)
    board.apply(event(turn: "t1", .activity(.working), at: 102), now: 102)
    #expect(board.presentation(now: 102).command == .working)
    board.apply(event(turn: "t1", .end(.completed), at: 110), now: 110)
    let shown = board.presentation(now: 110)
    #expect(shown.command == .complete)
    #expect(shown.nextChange == 125)
    #expect(board.presentation(now: 124.9).command == .complete)
    #expect(board.presentation(now: 125).command == .idle)
}

@Test("R3: a manual stop is shown exactly like a completion")
func interruptFlashesGreen() {
    var board = TaskBoard()
    board.apply(event(.claudeCode, .begin, at: 100), now: 100)
    let result = board.apply(event(.claudeCode, .end(.interrupted), at: 105), now: 105)
    #expect(result.ended.first?.flashed == true)
    #expect(board.presentation(now: 105).command == .complete)
    #expect(board.presentation(now: 120).command == .idle)
}

@Test("R4: an active task has no duration limit")
func longTasksStayActive() {
    var board = TaskBoard()
    board.apply(event(turn: "long", .begin, at: 100), now: 100)
    let ninetyDays = 100 + 90 * 24 * 3600.0
    #expect(board.presentation(now: ninetyDays).command == .working)
    #expect(board.activeTasks.count == 1)
}

@Test("R5: one task ending flashes green while another keeps working, then red returns")
func parallelCompletionFlashes() {
    var board = TaskBoard()
    board.apply(event(.codex, session: "a", turn: "ta", .begin, at: 100), now: 100)
    board.apply(event(.claudeCode, session: "b", .begin, at: 101), now: 101)
    board.apply(event(.claudeCode, session: "b", .end(.completed), at: 104), now: 104)
    #expect(board.presentation(now: 104).command == .complete)
    #expect(board.presentation(now: 119).command == .working)
    #expect(board.activeTasks.keys.map(\.sessionID) == ["a"])
}

@Test("R5: an approval request takes priority over another task's green flash")
func waitingBeatsFlash() {
    var board = TaskBoard()
    board.apply(event(.codex, session: "a", turn: "ta", .begin, at: 100), now: 100)
    board.apply(event(.claudeCode, session: "b", .begin, at: 101), now: 101)
    board.apply(event(.claudeCode, session: "b", .end(.completed), at: 104), now: 104)
    board.apply(event(.codex, session: "a", turn: "ta", .activity(.waiting), at: 105), now: 105)
    #expect(board.presentation(now: 105).command == .waiting)
}

@Test("late signals from an ended task cannot restart it")
func lateSignalsAreFenced() {
    var board = TaskBoard()
    board.apply(event(turn: "t1", .begin, at: 100), now: 100)
    board.apply(event(turn: "t1", .end(.completed), at: 110), now: 110)
    // A tool hook that started before the stop but finished after it.
    board.apply(event(turn: "t1", .activity(.working), at: 109), now: 111)
    // A duplicated start for the closed turn.
    board.apply(event(turn: "t1", .begin, at: 112), now: 112)
    #expect(board.activeTasks.isEmpty)
    // A Claude start delivered after its own stop (no turn ids, ordered by emission time).
    board.apply(event(.claudeCode, session: "c", .begin, at: 200), now: 200)
    board.apply(event(.claudeCode, session: "c", .end(.completed), at: 205), now: 205)
    board.apply(event(.claudeCode, session: "c", .begin, at: 199), now: 206)
    #expect(board.activeTasks.isEmpty)
    #expect(board.presentation(now: 230).command == .idle)
}

@Test("a new request in the same session replaces an unfinished one without a flash")
func supersededTaskDoesNotFlash() {
    var board = TaskBoard()
    board.apply(event(.claudeCode, .begin, at: 100), now: 100)
    let result = board.apply(event(.claudeCode, .begin, at: 150), now: 150)
    #expect(result.ended.map(\.reason) == [TaskEndReason.superseded])
    #expect(result.ended.first?.flashed == false)
    #expect(board.presentation(now: 150).command == .working)
    #expect(board.activeTasks.values.first?.beganAt == 150)
}

@Test("R6: an exited owner ends only its own tasks, without a flash")
func ownerExitEndsOnlyOwnedTasks() {
    var board = TaskBoard()
    let dead = AgentProcessOwner(pid: 10, startedSeconds: 1, startedMicroseconds: 0)
    let alive = AgentProcessOwner(pid: 11, startedSeconds: 1, startedMicroseconds: 0)
    board.apply(event(.claudeCode, session: "dead", .begin, at: 100, owner: dead), now: 100)
    board.apply(event(.codex, session: "alive", turn: "t", .begin, at: 100, owner: alive), now: 100)
    board.apply(event(.codex, session: "unknown", turn: "u", .begin, at: 100), now: 100)
    let ended = board.endTasks(now: 200) { $0 == dead ? .exited : .alive }
    #expect(ended.map(\.key.sessionID) == ["dead"])
    #expect(ended.first?.flashed == false)
    #expect(Set(board.activeTasks.keys.map(\.sessionID)) == ["alive", "unknown"])
    #expect(board.presentation(now: 200).command == .working)
}

@Test("a failure flashes the error state for 15 seconds")
func failureFlash() {
    var board = TaskBoard()
    board.apply(event(.claudeCode, .begin, at: 100), now: 100)
    board.apply(event(.claudeCode, .end(.failed), at: 101), now: 101)
    #expect(board.presentation(now: 101).command == .error)
    #expect(board.presentation(now: 116).command == .idle)
}

@Test("nested tasks show as work but do not flash when they end")
func nestedTasksDoNotFlash() {
    var board = TaskBoard()
    board.apply(event(.claudeCode, session: "child", .begin, at: 100, nested: true), now: 100)
    #expect(board.presentation(now: 100).command == .working)
    board.apply(event(.claudeCode, session: "child", .end(.completed), at: 101, nested: true), now: 101)
    #expect(board.presentation(now: 101).command == .idle)
}

@Test("tool detail is preserved for USB effects while every active detail is still work")
func activityDetail() {
    var board = TaskBoard()
    board.apply(event(turn: "t", .begin, at: 100), now: 100)
    board.apply(event(turn: "t", .activity(.toolRunning), at: 101), now: 101)
    #expect(board.presentation(now: 101).command == .toolRunning)
    #expect(board.presentation(now: 101).command.isActive)
}

@Test("bookkeeping for closed sessions is bounded; active tasks are never pruned")
func boundedBookkeeping() {
    var board = TaskBoard()
    for index in 0..<100 {
        let turn = "t\(index)"
        board.apply(event(turn: turn, .begin, at: Double(index * 10)), now: Double(index * 10))
        board.apply(event(turn: turn, .end(.completed), at: Double(index * 10 + 1)), now: Double(index * 10 + 1))
    }
    #expect(board.sessions.values.first?.endedTaskIDs.count == TaskBoard.endedTaskIDLimit)
    board.apply(event(.claudeCode, session: "active", .begin, at: 2000), now: 2000)
    board.prune(now: 2000 + TaskBoard.ledgerRetention + 1)
    #expect(board.sessions.keys.map(\.sessionID) == ["active"])
}

@Test("the board survives a JSON round trip")
func boardCodable() throws {
    var board = TaskBoard()
    board.apply(event(turn: "t", .begin, at: 100, owner: .init(pid: 5, startedSeconds: 1, startedMicroseconds: 2)), now: 100)
    board.apply(event(.claudeCode, session: "b", .begin, at: 100), now: 100)
    board.apply(event(.claudeCode, session: "b", .end(.completed), at: 101), now: 101)
    let decoded = try JSONDecoder().decode(TaskBoard.self, from: JSONEncoder().encode(board))
    #expect(decoded == board)
}

@Test("a new request ends a completion flash immediately; progress in other tasks does not")
func newRequestEndsFlash() {
    var board = TaskBoard()
    board.apply(event(.codex, session: "a", turn: "1", .begin, at: 100), now: 100)
    board.apply(event(.claudeCode, session: "b", .begin, at: 100), now: 100)
    board.apply(event(.claudeCode, session: "b", .end(.completed), at: 101), now: 101)
    board.apply(event(.codex, session: "a", turn: "1", .activity(.toolRunning), at: 102), now: 102)
    #expect(board.presentation(now: 102).command == .complete)
    board.apply(event(.claudeCode, session: "b", .begin, at: 103), now: 103)
    #expect(board.presentation(now: 103).command == .toolRunning) // red: task a is in a tool call
    #expect(board.presentation(now: 103).nextChange == nil)
    // The same holds when nothing else is running.
    board.apply(event(.claudeCode, session: "b", .end(.completed), at: 104), now: 104)
    board.apply(event(.codex, session: "a", turn: "1", .end(.completed), at: 104), now: 104)
    #expect(board.presentation(now: 105).command == .complete)
    board.apply(event(.codex, session: "a", turn: "2", .begin, at: 106), now: 106)
    #expect(board.presentation(now: 106).command == .working)
}

@Test("Codex CLI's own app-server child is not nesting; another agent above is")
func nestingIgnoresSameAgent() {
    func ancestor(_ path: String, _ pid: Int32) -> AgentProcessContext.Ancestor {
        .init(path: path, owner: AgentProcessOwner(pid: pid, startedSeconds: 1, startedMicroseconds: 0))
    }
    let daemon = "/Users/u/.codex/packages/app-server-daemon/releases/0.177.4/bin/codex"
    let cli = "/opt/homebrew/lib/node_modules/@openai/codex/vendor/bin/codex"
    let cliChain = [ancestor("/bin/zsh", 5), ancestor(daemon, 4), ancestor(cli, 3), ancestor("/bin/zsh", 2),
                    ancestor("/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", 1)]
    let cliContext = AgentProcessContext.resolve(cliChain, provider: .codex)
    #expect(cliContext.owner?.pid == 4)
    #expect(cliContext.nested == false)
    #expect(cliContext.codexDesktopServer == false)

    let desktop = AgentProcessContext.resolve([
        ancestor("/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", 3),
        ancestor("/Applications/ChatGPT.app/Contents/Frameworks/Codex Framework.framework/Versions/1/Helpers/Codex (Aperitif).app/Contents/MacOS/Codex (Aperitif)", 2),
    ], provider: .codex)
    #expect(desktop.codexDesktopServer)
    #expect(desktop.nested == false)

    let claudeInsideCodex = AgentProcessContext.resolve(
        [ancestor("/usr/local/bin/claude", 9), ancestor("/bin/zsh", 8), ancestor(cli, 7)], provider: .claudeCode)
    #expect(claudeInsideCodex.owner?.pid == 9)
    #expect(claudeInsideCodex.nested)
}

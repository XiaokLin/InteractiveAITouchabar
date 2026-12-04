import Foundation

@main
struct SessionTests {
    static func main() throws {
        let tests = SessionTests()
        try tests.testHermesChangesItsModelWithoutChangingHarness()
        try tests.testClaudeModelSwitchPreservesPermissionState()
        try tests.testApprovalOutranksPinAndOldestWaitGoesFirst()
        tests.testClosedSessionRejectsLateEventsAndCanResume()
        try tests.testAdapterRecognizesCodexThreadAndNormalTerminalFromEnvironment()
        tests.testCodexSubagentRequestDoesNotTakeOverParentModel()
        tests.testCompletedSessionSurvivesExitButExpires()
        try tests.testClaudeReplyFallbackReadsModelOnly()
        tests.testDemoShowsTwoModelsThenApproval()
        print("9 session tests passed.")
    }

    private func require<T>(_ value: T?, line: UInt = #line) throws -> T {
        guard let value else {
            throw NSError(domain: "SessionTests", code: Int(line),
                          userInfo: [NSLocalizedDescriptionKey: "Expected a value at line \(line)."])
        }
        return value
    }

    private let time = Date(timeIntervalSince1970: 1_800_000_000)

    private func testHermesChangesItsModelWithoutChangingHarness() throws {
        var ledger = SessionLedger()
        ledger.apply(try require(Hooks.event(.hermes, [
            "session_id": "hermes-1", "hook_event_name": "pre_llm_call", "model": "deepseek/deepseek-v4"
        ], environment: [:], time: time)))
        ledger.apply(try require(Hooks.event(.hermes, [
            "session_id": "hermes-1", "hook_event_name": "pre_llm_call", "model": "anthropic/claude-sonnet-5"
        ], environment: [:], time: time.addingTimeInterval(1))))
        let session = try require(ledger.visible(at: time.addingTimeInterval(2)).first)
        precondition(session.harness == .hermes)
        precondition(session.phase == .working)
        precondition(ModelMark(session.model).shortName == "S")
        precondition(session.phaseSince == time)
    }

    private func testClaudeModelSwitchPreservesPermissionState() throws {
        var ledger = SessionLedger()
        ledger.apply(SessionEvent(harness: .claude, sessionID: "one", change: .phase(.waiting), time: time))
        ledger.apply(try require(Hooks.event(.claude, [
            "session_id": "one", "hook_event_name": "PostModelSwitch", "to_model": "claude-opus-5-5"
        ], environment: [:], time: time.addingTimeInterval(1))))
        let session = try require(ledger.visible(at: time.addingTimeInterval(2)).first)
        precondition(session.model == "claude-opus-5-5")
        precondition(session.phase == .waiting)
        precondition(session.phaseSince == time)
    }

    private func testApprovalOutranksPinAndOldestWaitGoesFirst() throws {
        var ledger = SessionLedger()
        ledger.apply(SessionEvent(harness: .hermes, sessionID: "same", change: .phase(.working), time: time))
        ledger.apply(SessionEvent(harness: .codex, sessionID: "same", change: .phase(.waiting), time: time))
        ledger.apply(SessionEvent(harness: .claude, sessionID: "same", change: .phase(.waiting),
                                  time: time.addingTimeInterval(1)))
        ledger.apply(SessionEvent(harness: .codex, sessionID: "same", change: .phase(.waiting),
                                  time: time.addingTimeInterval(2)))
        let sessions = ledger.visible(at: time.addingTimeInterval(3))
        precondition(sessions.count == 3)
        precondition(SessionLedger.focus(sessions, pin: "hermes:same")?.id == "codex:same")
    }

    private func testClosedSessionRejectsLateEventsAndCanResume() {
        var ledger = SessionLedger()
        ledger.apply(SessionEvent(harness: .codex, sessionID: "one", change: .phase(.working), time: time))
        ledger.apply(SessionEvent(harness: .codex, sessionID: "one", change: .end, time: time.addingTimeInterval(2)))
        ledger.apply(SessionEvent(harness: .codex, sessionID: "one", change: .phase(.working), time: time.addingTimeInterval(1)))
        ledger.apply(SessionEvent(harness: .codex, sessionID: "one", change: .phase(.done), time: time.addingTimeInterval(3)))
        precondition(ledger.visible(at: time.addingTimeInterval(3)).isEmpty)
        ledger.apply(SessionEvent(harness: .codex, sessionID: "one", change: .phase(.ready), time: time.addingTimeInterval(4)))
        precondition(ledger.visible(at: time.addingTimeInterval(5)).first?.phase == .ready)
    }

    private func testAdapterRecognizesCodexThreadAndNormalTerminalFromEnvironment() throws {
        let id = "29301019-2ecd-49c7-ba28-6bf4accfce0d"
        let fields: [String: Any] = [
            "hook_event_name": "PreModelRequest", "session_id": id, "model": "gpt-6.2",
            "cwd": "/Users/example/private/repo", "prompt": "stay out of state"
        ]
        let desktop = try require(Hooks.event(.codex, fields, environment: ["__CFBundleIdentifier": "com.openai.codex"]))
        let terminal = try require(Hooks.event(.codex, fields, environment: ["TERM_PROGRAM": "Apple_Terminal"]))
        precondition(desktop.destination == .codexThread(id))
        precondition(terminal.destination == .application("com.apple.Terminal"))
        precondition(desktop.project == "repo")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(directory: directory)
        try store.record(desktop)
        let snapshot = try String(contentsOf: directory.appendingPathComponent("sessions.json"), encoding: .utf8)
        precondition(!snapshot.contains("stay out of state"))
        precondition(!snapshot.contains("private"))
        precondition(store.load().visible().first?.model == "gpt-6.2")
    }

    private func testCodexSubagentRequestDoesNotTakeOverParentModel() {
        precondition(Hooks.event(.codex, [
            "hook_event_name": "PreModelRequest", "session_id": "parent",
            "agent_id": "child", "agent_type": "explorer", "model": "gpt-6.1-luna"
        ], environment: [:]) == nil)
    }

    private func testCompletedSessionSurvivesExitButExpires() {
        var ledger = SessionLedger()
        ledger.apply(SessionEvent(harness: .claude, sessionID: "job", change: .phase(.done),
                                  model: "claude-sonnet-4-6", time: time))
        ledger.apply(SessionEvent(harness: .claude, sessionID: "job", change: .end,
                                  time: time.addingTimeInterval(1)))
        ledger.apply(SessionEvent(harness: .claude, sessionID: "job", change: .updateModel,
                                  model: "claude-opus-4-8", time: time.addingTimeInterval(2)))
        let session = ledger.visible(at: time.addingTimeInterval(3)).first
        precondition(session?.phase == .done)
        precondition(session?.model == "claude-sonnet-4-6")
        precondition(ledger.visible(at: time.addingTimeInterval(3600)).isEmpty)
    }

    private func testClaudeReplyFallbackReadsModelOnly() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let content = String(repeating: "x", count: 300_000) + "\n" + """
        {"type":"assistant","message":{"role":"assistant","model":"claude-opus-4-8"}}
        {"type":"user","message":{"role":"user","model":"should-not-be-used"}}
        {"type":"assistant","message":{"role":"assistant","model":"claude-sonnet-4-6"}}
        {"type":"assistant","isSidechain":true,"message":{"role":"assistant","model":"claude-haiku-4-5"}}
        {"type":"assistant","message":{"role":"assistant","model":"<synthetic>"}}
        malformed line
        """
        try content.write(to: file, atomically: true, encoding: .utf8)
        precondition(Hooks.latestClaudeReplyModel(at: file) == "claude-sonnet-4-6")
    }

    private func testDemoShowsTwoModelsThenApproval() {
        let first = DemoScenario.deepSeek
        let steps = [first, first.next, first.next.next]
        let focus = steps.map { SessionLedger.focus($0.sessions, pin: DemoScenario.pinnedSession) }
        precondition(focus.map { ModelMark($0?.model).shortName } == ["DS", "S", "GPT"])
        precondition(focus.last.flatMap { $0 }?.phase == .waiting)
    }
}

import Foundation
import Testing
@testable import InteractiveAITouchabar

struct SessionTests {
    private let time = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func testHermesChangesItsModelWithoutChangingHarness() throws {
        var ledger = SessionLedger()
        ledger.apply(try #require(Hooks.event(.hermes, [
            "session_id": "hermes-1", "hook_event_name": "pre_llm_call", "model": "deepseek/deepseek-v4"
        ], environment: [:], time: time)))
        ledger.apply(try #require(Hooks.event(.hermes, [
            "session_id": "hermes-1", "hook_event_name": "pre_llm_call", "model": "anthropic/claude-sonnet-5"
        ], environment: [:], time: time.addingTimeInterval(1))))
        let session = try #require(ledger.visible(at: time.addingTimeInterval(2)).first)
        #expect(session.harness == .hermes)
        #expect(session.phase == .working)
        #expect(ModelMark(session.model).shortName == "S")
        #expect(session.phaseSince == time)
    }

    @Test func testClaudeModelSwitchPreservesPermissionState() throws {
        var ledger = SessionLedger()
        ledger.apply(SessionEvent(harness: .claude, sessionID: "one", change: .phase(.waiting), time: time))
        ledger.apply(try #require(Hooks.event(.claude, [
            "session_id": "one", "hook_event_name": "PostModelSwitch", "to_model": "claude-opus-5-5"
        ], environment: [:], time: time.addingTimeInterval(1))))
        let session = try #require(ledger.visible(at: time.addingTimeInterval(2)).first)
        #expect(session.model == "claude-opus-5-5")
        #expect(session.phase == .waiting)
        #expect(session.phaseSince == time)
    }

    @Test func testApprovalOutranksPinAndOldestWaitGoesFirst() throws {
        var ledger = SessionLedger()
        ledger.apply(SessionEvent(harness: .hermes, sessionID: "same", change: .phase(.working), time: time))
        ledger.apply(SessionEvent(harness: .codex, sessionID: "same", change: .phase(.waiting), time: time))
        ledger.apply(SessionEvent(harness: .claude, sessionID: "same", change: .phase(.waiting),
                                  time: time.addingTimeInterval(1)))
        ledger.apply(SessionEvent(harness: .codex, sessionID: "same", change: .phase(.waiting),
                                  time: time.addingTimeInterval(2)))
        let sessions = ledger.visible(at: time.addingTimeInterval(3))
        #expect(sessions.count == 3)
        #expect(SessionLedger.focus(sessions, pin: "hermes:same")?.id == "codex:same")
    }

    @Test func testClosedSessionRejectsLateEventsAndCanResume() {
        var ledger = SessionLedger()
        ledger.apply(SessionEvent(harness: .codex, sessionID: "one", change: .phase(.working), time: time))
        ledger.apply(SessionEvent(harness: .codex, sessionID: "one", change: .end, time: time.addingTimeInterval(2)))
        ledger.apply(SessionEvent(harness: .codex, sessionID: "one", change: .phase(.working), time: time.addingTimeInterval(1)))
        ledger.apply(SessionEvent(harness: .codex, sessionID: "one", change: .phase(.done), time: time.addingTimeInterval(3)))
        #expect(ledger.visible(at: time.addingTimeInterval(3)).isEmpty)
        ledger.apply(SessionEvent(harness: .codex, sessionID: "one", change: .phase(.ready), time: time.addingTimeInterval(4)))
        #expect(ledger.visible(at: time.addingTimeInterval(5)).first?.phase == .ready)
    }

    @Test func testAdapterRecognizesCodexThreadAndNormalTerminalFromEnvironment() throws {
        let id = "29301019-2ecd-49c7-ba28-6bf4accfce0d"
        let fields: [String: Any] = [
            "hook_event_name": "PreModelRequest", "session_id": id, "model": "gpt-6.2",
            "cwd": "/Users/example/private/repo", "prompt": "stay out of state"
        ]
        let desktop = try #require(Hooks.event(.codex, fields, environment: ["__CFBundleIdentifier": "com.openai.codex"]))
        let terminal = try #require(Hooks.event(.codex, fields, environment: ["TERM_PROGRAM": "Apple_Terminal"]))
        #expect(desktop.destination == .codexThread(id))
        #expect(terminal.destination == .application("com.apple.Terminal"))
        #expect(desktop.project == "repo")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(directory: directory)
        try store.record(desktop)
        let snapshot = try String(contentsOf: directory.appendingPathComponent("sessions.json"), encoding: .utf8)
        #expect(!snapshot.contains("stay out of state"))
        #expect(!snapshot.contains("private"))
        #expect(store.load().visible().first?.model == "gpt-6.2")
    }

    @Test func testCodexSubagentRequestDoesNotTakeOverParentModel() {
        #expect(Hooks.event(.codex, [
            "hook_event_name": "PreModelRequest", "session_id": "parent",
            "agent_id": "child", "agent_type": "explorer", "model": "gpt-6.1-luna"
        ], environment: [:]) == nil)
    }
}

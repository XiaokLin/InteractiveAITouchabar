import Foundation
import CoreGraphics

@main
struct SessionTests {
    static func main() throws {
        let tests = SessionTests()
        try tests.testLegacyLedgerDropsOnlyUnsupportedHarness()
        try tests.testFreshPromptVerifiesOnlySelectedHarness()
        try tests.testClaudeModelSwitchPreservesPermissionState()
        try tests.testApprovalOutranksPinAndOldestWaitGoesFirst()
        tests.testClosedSessionRejectsLateEventsAndCanResume()
        try tests.testAdapterRecognizesCodexThreadAndNormalTerminalFromEnvironment()
        tests.testCodexSubagentRequestDoesNotTakeOverParentModel()
        tests.testCompletedSessionSurvivesExitButExpires()
        try tests.testClaudeReplyFallbackReadsModelOnly()
        tests.testDemoShowsTwoModelsThenApproval()
        try tests.testClaudeUsageTracksTheContextAndQuotas()
        try tests.testCodexReadsUsageFromItsRollout()
        try tests.testClaudeModelSwitchDropsOldContext()
        try tests.testStaleApprovalAndLocalDismissal()
        try tests.testMascotTracksServingModelAndPhase()
        tests.testNewlyOpenedSessionCanReplaceAnOlderFinishedSession()
        tests.testTouchBarPresentationOnEnableAndActivity()
        try tests.testActivityCategoriesAndWaitingState()
        try tests.testIndependentQuotaCacheOrderingAndPersistence()
        try tests.testCodexQuotaReadsTimestampNotFileModification()
        try tests.testSeenSessionsDeprioritizedAndResetOnNewTurn()
        tests.testDisplayModeCycle()
        tests.testStatusPanelStaysUnderMenuBar()
        tests.testStatusPanelFitsSecondaryAndSmallDisplays()
        print("24 session, presentation and panel placement tests passed.")
    }

    private func testStatusPanelStaysUnderMenuBar() {
        let visible = CGRect(x: 0, y: 60, width: 1440, height: 816)
        let anchor = CGRect(x: 1020, y: 876, width: 28, height: 24)
        let frame = StatusPanelPlacement.frame(anchor: anchor, visibleFrame: visible)
        precondition(frame.midX == anchor.midX)
        precondition(frame.maxY == visible.maxY - 6)
        precondition(frame.height == 560 && frame.width == 390)
        precondition(visible.contains(frame))
    }

    private func testStatusPanelFitsSecondaryAndSmallDisplays() {
        let visible = CGRect(x: -800, y: 200, width: 800, height: 420)
        for x in [CGFloat(-800), CGFloat(-28)] {
            let anchor = CGRect(x: x, y: 620, width: 28, height: 24)
            let frame = StatusPanelPlacement.frame(anchor: anchor, visibleFrame: visible)
            precondition(visible.contains(frame))
            precondition(frame.maxY == 614)
            precondition(frame.minY >= visible.minY + 6)
            precondition(frame.minX >= visible.minX + 6 && frame.maxX <= visible.maxX - 6)
        }
    }

    private func testTouchBarPresentationOnEnableAndActivity() {
        var policy = TouchBarPresentationPolicy()
        precondition(!policy.shouldPresent(activityChanged: true, active: true, autoExpand: true, demo: false))
        policy.enabled()
        precondition(policy.shouldPresent(activityChanged: false, active: false, autoExpand: false, demo: false))
        precondition(policy.shouldPresent(activityChanged: false, active: true, autoExpand: false, demo: true))
        policy.didRequest()
        precondition(!policy.shouldPresent(activityChanged: false, active: true, autoExpand: true, demo: false))
        precondition(!policy.shouldPresent(activityChanged: true, active: true, autoExpand: false, demo: false))
        precondition(!policy.shouldPresent(activityChanged: true, active: true, autoExpand: true, demo: true))
        precondition(policy.shouldPresent(activityChanged: true, active: true, autoExpand: true, demo: false))
        policy.disabled()
        precondition(!policy.shouldPresent(activityChanged: true, active: true, autoExpand: true, demo: false))
        policy.enabled()
        precondition(policy.shouldPresent(activityChanged: false, active: false, autoExpand: false, demo: false))
    }

    private func testActivityCategoriesAndWaitingState() throws {
        var ledger = SessionLedger()
        func event(_ name: String, _ tool: String?, _ delta: Double) throws -> SessionEvent {
            var fields: [String: Any] = ["session_id": "a", "hook_event_name": name,
                                         "tool_use_id": "tool-a", "tool_input": ["command": "private command"]]
            if let tool { fields["tool_name"] = tool }
            return try require(Hooks.event(.claude, fields, environment: [:], time: time.addingTimeInterval(delta)))
        }
        ledger.apply(try event("UserPromptSubmit", nil, 0))
        precondition(ledger.sessions["claude:a"]?.activity == .thinking)
        ledger.apply(try event("PreToolUse", "Edit", 1))
        precondition(ledger.sessions["claude:a"]?.activity == .editing)
        ledger.apply(try event("PermissionRequest", "Edit", 2))
        ledger.apply(try event("PreToolUse", "Read", 3))
        precondition(ledger.sessions["claude:a"]?.needsAttention == true)
        var unrelated = try event("PostToolUse", "Read", 3.5)
        unrelated.completedToolID = "tool-b"
        ledger.apply(unrelated)
        precondition(ledger.sessions["claude:a"]?.needsAttention == true)
        ledger.apply(try event("PostToolUse", "Edit", 4))
        precondition(ledger.sessions["claude:a"]?.activity == .thinking)
        ledger.apply(try event("PreToolUse", "Bash", 5))
        precondition(ledger.sessions["claude:a"]?.activity == .terminal)
        ledger.apply(try event("PreToolUse", "AskUserQuestion", 6))
        precondition(ledger.sessions["claude:a"]?.needsAttention == true)
        let snapshot = String(decoding: try JSONEncoder().encode(ledger), as: UTF8.self)
        precondition(!snapshot.contains("private command"))
        let codex = try require(Hooks.event(.codex, ["session_id": "c", "hook_event_name": "PreToolUse", "tool_name": "apply_patch"], environment: [:], time: time))
        precondition(codex.activity == .editing)
    }

    private func testIndependentQuotaCacheOrderingAndPersistence() throws {
        let short = UsageLimit(windowMinutes: 300, usedPercent: 91, resetsAt: time.addingTimeInterval(1000))
        let weekly = UsageLimit(windowMinutes: 10080, usedPercent: 20, resetsAt: time.addingTimeInterval(2000))
        let c = ProviderQuota(limits: [short, weekly], observedAt: time, source: .codexRollout)
        let a = ProviderQuota(limits: [weekly], observedAt: time.addingTimeInterval(10), source: .statusLine)
        var ledger = SessionLedger()
        ledger.observeQuota(c, for: .codex)
        ledger.observeQuota(a, for: .claude)
        ledger.observeQuota(ProviderQuota(limits: [weekly], observedAt: time.addingTimeInterval(-10), source: .codexRollout), for: .codex)
        precondition(ledger.quotas["codex"] == c && ledger.quotas["claude"] == a)
        ledger.prune(at: time.addingTimeInterval(24 * 60 * 60))
        let data = try JSONEncoder().encode(ledger)
        let restored = try JSONDecoder().decode(SessionLedger.self, from: data)
        precondition(restored.quotas["codex"] == c)
        precondition(restored.visible(at: time).isEmpty)
        precondition(!c.stale(at: time.addingTimeInterval(10)))
        precondition(c.stale(at: time.addingTimeInterval(901)))
        precondition(c.stale(at: time.addingTimeInterval(1001)))
        precondition(c.sortedLimits().first?.remainingPercent == 9)
    }

    private func testCodexQuotaReadsTimestampNotFileModification() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let stamp = Date().addingTimeInterval(-7200)
        let formatter = ISO8601DateFormatter()
        let date = formatter.string(from: stamp)
        let line = """
        {"timestamp":"\(date)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"window_minutes":300,"used_percent":77,"resets_at":2000000000}}}}
        """
        try line.write(to: file, atomically: true, encoding: .utf8)
        let quota = try require(Hooks.latestCodexQuota(at: file))
        precondition(abs(quota.observedAt.timeIntervalSince(stamp)) < 1.1)
        precondition(quota.limits.first?.remainingPercent == 23)
        precondition(quota.stale(at: Date()))
    }

    private func testSeenSessionsDeprioritizedAndResetOnNewTurn() throws {
        var ledger = SessionLedger()
        ledger.apply(SessionEvent(harness: .codex, sessionID: "done", change: .phase(.done), time: time))
        ledger.apply(SessionEvent(harness: .claude, sessionID: "ready", change: .phase(.ready), time: time.addingTimeInterval(-1)))
        let finished = try require(ledger.sessions["codex:done"])
        precondition(ledger.acknowledge(finished, at: time.addingTimeInterval(1)))
        precondition(SessionLedger.focus(ledger.visible(at: time.addingTimeInterval(1)), pin: nil)?.id == "claude:ready")
        precondition(!ledger.acknowledge(finished, at: time.addingTimeInterval(2)))
        ledger.apply(SessionEvent(harness: .codex, sessionID: "done", change: .phase(.working), time: time.addingTimeInterval(3)))
        precondition(ledger.sessions["codex:done"]?.acknowledgedAt == nil)
        precondition(SessionLedger.focus(ledger.visible(at: time.addingTimeInterval(3)), pin: nil)?.id == "codex:done")
    }

    private func testDisplayModeCycle() {
        precondition(TouchBarMode.activity.next == .minimal)
        precondition(TouchBarMode.usage.next == .minimal)
        precondition(TouchBarMode.minimal.next == .activity)
    }

    private func require<T>(_ value: T?, line: UInt = #line) throws -> T {
        guard let value else {
            throw NSError(domain: "SessionTests", code: Int(line),
                          userInfo: [NSLocalizedDescriptionKey: "Expected a value at line \(line)."])
        }
        return value
    }

    private let time = Date(timeIntervalSince1970: 1_800_000_000)

    private func testLegacyLedgerDropsOnlyUnsupportedHarness() throws {
        var ledger = SessionLedger()
        ledger.apply(SessionEvent(harness: .codex, sessionID: "one", change: .phase(.working),
                                  model: "gpt-6.2", time: time))
        ledger.apply(SessionEvent(harness: .claude, sessionID: "two", change: .phase(.ready),
                                  model: "claude-sonnet-5", time: time))
        let encoded = try JSONEncoder().encode(ledger)
        var root = try require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var sessions = try require(root["sessions"] as? [String: Any])
        var legacy = try require(sessions["codex:one"] as? [String: Any])
        legacy["harness"] = "hermes"
        legacy["id"] = "hermes:legacy"
        sessions["hermes:legacy"] = legacy
        root["sessions"] = sessions
        root["closed"] = ["hermes:closed": time.timeIntervalSinceReferenceDate]
        // Old snapshots do not have verification metadata.
        root.removeValue(forKey: "lastEvents")
        root.removeValue(forKey: "lastPrompts")
        let data = try JSONSerialization.data(withJSONObject: root)
        let migrated = try JSONDecoder().decode(SessionLedger.self, from: data)
        precondition(migrated.sessions.count == 2)
        precondition(migrated.sessions["codex:one"]?.model == "gpt-6.2")
        precondition(migrated.sessions["claude:two"]?.model == "claude-sonnet-5")
        precondition(!SessionLedger.isSupportedKey("hermes:legacy"))
        precondition(SessionLedger.isSupportedKey("claude:two"))
        let roundTrip = try JSONEncoder().encode(migrated)
        precondition(!String(decoding: roundTrip, as: UTF8.self).contains("hermes"))
    }

    private func testFreshPromptVerifiesOnlySelectedHarness() throws {
        var ledger = SessionLedger()
        let old = try require(Hooks.event(.codex, [
            "session_id": "c", "hook_event_name": "UserPromptSubmit"
        ], environment: [:], time: time))
        ledger.apply(old)
        let start = time.addingTimeInterval(1)
        ledger.apply(try require(Hooks.event(.claude, [
            "session_id": "a", "hook_event_name": "UserPromptSubmit"
        ], environment: [:], time: time.addingTimeInterval(2))))
        ledger.apply(try require(Hooks.event(.codex, [
            "session_id": "c", "hook_event_name": "PostModelRequest"
        ], environment: [:], time: time.addingTimeInterval(3))))
        precondition(!ledger.verifiedPrompt(from: .codex, after: start))
        precondition(ledger.verifiedPrompt(from: .claude, after: start))
        precondition(ledger.lastEvents["codex"]! > start)
        ledger.apply(try require(Hooks.event(.codex, [
            "session_id": "c", "hook_event_name": "UserPromptSubmit"
        ], environment: [:], time: time.addingTimeInterval(4))))
        precondition(ledger.verifiedPrompt(from: .codex, after: start))
        // Evidence is retained even after visible session history expires.
        ledger.prune(at: time.addingTimeInterval(24 * 60 * 60))
        precondition(ledger.sessions.isEmpty && ledger.lastPrompts["codex"] != nil)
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
        ledger.apply(SessionEvent(harness: .codex, sessionID: "pinned", change: .phase(.working), time: time))
        ledger.apply(SessionEvent(harness: .codex, sessionID: "same", change: .phase(.waiting), time: time))
        ledger.apply(SessionEvent(harness: .claude, sessionID: "same", change: .phase(.waiting),
                                  time: time.addingTimeInterval(1)))
        ledger.apply(SessionEvent(harness: .codex, sessionID: "same", change: .phase(.waiting),
                                  time: time.addingTimeInterval(2)))
        let pin = "codex:pinned"
        let sessions = ledger.visible(at: time.addingTimeInterval(3))
        precondition(sessions.count == 3)
        precondition(SessionLedger.focus(sessions, pin: pin)?.id == "codex:same")
        ledger.apply(SessionEvent(harness: .codex, sessionID: "same", change: .phase(.working),
                                  time: time.addingTimeInterval(4)))
        precondition(SessionLedger.focus(ledger.visible(at: time.addingTimeInterval(4)), pin: pin)?.id == "claude:same")
        ledger.apply(try require(Hooks.event(.claude, [
            "session_id": "same", "hook_event_name": "Interrupt"
        ], environment: [:], time: time.addingTimeInterval(5))))
        precondition(SessionLedger.focus(ledger.visible(at: time.addingTimeInterval(5)), pin: pin)?.id == pin)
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
        let first = DemoScenario.sonnet
        let steps = [first, first.next, first.next.next]
        let focus = steps.map { SessionLedger.focus($0.sessions, pin: $0.pinnedSession) }
        precondition(focus.map { ModelMark($0?.model).shortName } == ["S", "GPT", "GPT"])
        precondition(focus.last.flatMap { $0 }?.phase == .waiting)
    }

    private func testClaudeUsageTracksTheContextAndQuotas() throws {
        let data: [String: Any] = [
            "context_window": [
                "context_window_size": 200_000,
                "total_input_tokens": 570_000, "total_output_tokens": 30_000,
                "current_usage": ["input_tokens": 4000, "cache_creation_input_tokens": 8000, "cache_read_input_tokens": 3000]
            ],
            "rate_limits": [
                "five_hour": ["used_percentage": 32.5, "resets_at": time.timeIntervalSince1970 + 240],
                "seven_day": ["used_percentage": 10, "resets_at": time.timeIntervalSince1970 + 11000]
            ]
        ]
        let usage = ReportedUsage.claude(data)
        precondition(usage.context?.remaining == 185_000)
        precondition(usage.sessionTokens == 600_000)
        precondition(usage.activeLimits(at: time).count == 2)
        precondition(usage.activeLimits(at: time.addingTimeInterval(250)).first?.windowMinutes == 10080)
        precondition(ModelMark("anthropic/claude-sonnet-4-6").logo == "claude")
    }

    private func testCodexReadsUsageFromItsRollout() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let body = """
        {"type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":128000,"last_token_usage":{"total_tokens":12800},"total_token_usage":{"total_tokens":250000}},"rate_limits":{"primary":{"used_percent":26.0,"window_minutes":300,"resets_at":1800010000}}}}
        {"type":"event_msg","payload":{"type":"agent_message","message":"ignored by the hook"}}
        """
        try body.write(to: file, atomically: true, encoding: .utf8)
        let usage = try require(Hooks.latestCodexUsage(at: file))
        precondition(usage.context?.remaining == 115_200)
        precondition(usage.sessionTokens == 250_000)
        precondition(usage.limits?.first?.remaining == "74% left")
    }

    private func testClaudeModelSwitchDropsOldContext() throws {
        var ledger = SessionLedger()
        ledger.apply(SessionEvent(harness: .claude, sessionID: "one", change: .phase(.working),
                                  model: "claude-sonnet-5", usage: UsageStats(context: ContextStats(used: 2000, capacity: 64_000)),
                                  time: time))
        ledger.apply(try require(Hooks.event(.claude, [
            "session_id": "one", "hook_event_name": "PostModelSwitch", "to_model": "claude-opus-5-5"
        ], environment: [:], time: time.addingTimeInterval(1))))
        let session = try require(ledger.visible(at: time.addingTimeInterval(2)).first)
        precondition(session.usage?.context == nil)
        precondition(session.model == "claude-opus-5-5")
        precondition(session.phase == .working)
    }

    private func testStaleApprovalAndLocalDismissal() throws {
        var ledger = SessionLedger()
        ledger.apply(SessionEvent(harness: .codex, sessionID: "pin", change: .phase(.working), time: time))
        let request = SessionEvent(harness: .claude, sessionID: "a", change: .phase(.waiting),
                                   requestID: "tool1", time: time)
        ledger.apply(request)
        let wait = try require(ledger.sessions["claude:a"])
        ledger.dismissAlert(id: wait.id, phaseSince: wait.phaseSince, requestID: wait.requestID)
        precondition(ledger.sessions["claude:a"]?.phase == .waiting)
        precondition(SessionLedger.focus(ledger.visible(at: time), pin: "codex:pin")?.id == "codex:pin")
        var duplicate = request
        duplicate.time = time.addingTimeInterval(2)
        ledger.apply(duplicate)
        precondition(ledger.sessions["claude:a"]?.needsAttention == false)
        var fresh = duplicate
        fresh.requestID = "tool2"
        fresh.time = time.addingTimeInterval(3)
        ledger.apply(fresh)
        precondition(ledger.sessions["claude:a"]?.needsAttention == true)
        ledger.dismissAlert(id: wait.id, phaseSince: wait.phaseSince, requestID: wait.requestID)
        precondition(ledger.sessions["claude:a"]?.needsAttention == true)
        let stale = ledger.visible(at: time.addingTimeInterval(1804))
        precondition(stale.first(where: { $0.id == "claude:a" })?.phase == .waiting)
        precondition(SessionLedger.focus(stale, pin: "codex:pin")?.id == "codex:pin")
    }

    private func testMascotTracksServingModelAndPhase() throws {
        var ledger = SessionLedger()
        ledger.apply(SessionEvent(harness: .codex, sessionID: "one", change: .phase(.working),
                                  model: "gpt-6.2-astra", time: time))
        let astra = try require(ledger.visible(at: time).first)
        precondition(SessionMascot(session: astra) == .codex)
        precondition(SessionMascot.motion(for: astra, at: time) == .working)
        precondition(SessionMascot.motion(for: astra, at: time.addingTimeInterval(1500)) == .ready)

        ledger.apply(SessionEvent(harness: .codex, sessionID: "one", change: .end, time: time.addingTimeInterval(19)))
        ledger.apply(SessionEvent(harness: .claude, sessionID: "one", change: .phase(.done),
                                  model: "claude-sonnet-5", time: time.addingTimeInterval(20)))
        let sonnet = try require(ledger.visible(at: time.addingTimeInterval(20)).first)
        precondition(SessionMascot(session: sonnet) == .claude)
        precondition(SessionMascot.motion(for: sonnet, at: time.addingTimeInterval(21)) == .done)
        precondition(SessionMascot.motion(for: sonnet, at: time.addingTimeInterval(81)) == .ready)
    }

    private func testNewlyOpenedSessionCanReplaceAnOlderFinishedSession() {
        var ledger = SessionLedger()
        ledger.apply(SessionEvent(harness: .codex, sessionID: "done", change: .phase(.done), time: time))
        ledger.apply(SessionEvent(harness: .claude, sessionID: "fresh", change: .phase(.ready),
                                  time: time.addingTimeInterval(1)))
        precondition(SessionLedger.focus(ledger.visible(at: time.addingTimeInterval(2)), pin: nil)?.id == "claude:fresh")
    }
}

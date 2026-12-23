import Foundation

enum Hooks {
    static func receive(_ harness: Harness, statusLine: Bool = false) {
        let now = Date()
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard var fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        if statusLine {
            guard let model = fields["model"] as? [String: Any], let id = model["id"] as? String else { return }
            fields["hook_event_name"] = "StatusLine"
            fields["model"] = id
        }
        guard var event = event(harness, fields, time: now) else { return }
        if harness == .claude, event.change == .phase(.done), event.model == nil,
           let path = fields["transcript_path"] as? String {
            event.model = latestClaudeReplyModel(at: URL(fileURLWithPath: path))
        }
        if harness == .codex, let path = fields["transcript_path"] as? String,
           ["PostModelRequest", "Stop", "SessionEnd"].contains(fields["hook_event_name"] as? String ?? "") {
            let log = URL(fileURLWithPath: path)
            event.usage = latestCodexUsage(at: log)
            event.quota = latestCodexQuota(at: log)
            if let settings = latestCodexSettings(at: log),
               event.model == nil || event.model?.split(separator: "/").last == settings.model.split(separator: "/").last {
                event.model = event.model ?? settings.model
                event.effort = event.effort ?? settings.effort
                event.effortObserved = true
            }
        }
        try? SessionStore().record(event)
    }

    static func event(
        _ harness: Harness, _ fields: [String: Any],
        environment: [String: String] = ProcessInfo.processInfo.environment, time: Date = Date()
    ) -> SessionEvent? {
        guard let id = token(fields["session_id"], limit: 160, punctuation: "-_:."),
              let name = fields["hook_event_name"] as? String else { return nil }
        let change: Change
        let toolName = fields["tool_name"] as? String
        var activity: AgentActivity?
        switch (harness, name) {
        case (.codex, "SessionStart"), (.claude, "SessionStart"):
            if fields["source"] as? String == "compact" { return nil }
            change = .phase(.ready)
        case (.codex, "UserPromptSubmit"), (.claude, "UserPromptSubmit"),
             (.codex, "PostToolUse"), (.claude, "PostToolUse"), (.claude, "PostToolUseFailure"):
            change = .phase(.working)
            activity = .thinking
        case (.codex, "PreToolUse"), (.claude, "PreToolUse"):
            let asksUser = ["askuserquestion", "request_user_input", "exitplanmode"].contains(toolName?.lowercased() ?? "")
            change = .phase(asksUser ? .waiting : .working)
            activity = AgentActivity.classify(toolName)
        case (.codex, "PreModelRequest"), (.codex, "PostModelRequest"):
            if let agent = fields["agent_type"] as? String, !["root", "main"].contains(agent) { return nil }
            change = name == "PreModelRequest" ? .phase(.working) : .updateModel
            if name == "PreModelRequest" { activity = .thinking }
        case (.codex, "PermissionRequest"), (.claude, "PermissionRequest"):
            change = .phase(.waiting)
        case (.claude, "Notification"):
            guard fields["notification_type"] as? String == "permission_prompt" else { return nil }
            change = .phase(.waiting)
        case (.codex, "Stop"), (.claude, "Stop"):
            change = .phase(.done)
        case (.codex, "Interrupt"), (.claude, "Interrupt"):
            change = .phase(.interrupted)
        case (.claude, "StopFailure"):
            change = .phase(.failed)
        case (.claude, "PostModelSwitch"), (.claude, "StatusLine"):
            change = .updateModel
        case (.codex, "SessionEnd"), (.claude, "SessionEnd"):
            change = .end
        default:
            return nil
        }

        let model = modelID(fields[name == "PostModelSwitch" ? "to_model" : "model"])
        if name == "StatusLine", model == nil { return nil }
        let usage: UsageStats?
        switch (harness, name) {
        case (.claude, "StatusLine"): usage = ReportedUsage.claude(fields)
        default: usage = nil
        }
        let project = (fields["cwd"] as? String)
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0).lastPathComponent }
            .map { String($0.filter { !$0.isNewline && !$0.isASCIIControl }.prefix(80)) }
            .flatMap { $0.isEmpty ? nil : $0 }
        var event = SessionEvent(
            harness: harness, sessionID: id, change: change, model: model, project: project,
            destination: destination(for: harness, id: id, environment: environment),
            usage: usage,
            requestID: change == .phase(.waiting) ? token(fields["tool_use_id"] ?? fields["call_id"], limit: 160, punctuation: "-_:.") : nil,
            verificationPrompt: name == "UserPromptSubmit", activity: activity,
            toolStarted: name == "PreToolUse",
            completedToolID: ["PostToolUse", "PostToolUseFailure"].contains(name)
                ? token(fields["tool_use_id"] ?? fields["call_id"], limit: 160, punctuation: "-_:.") : nil,
            time: time
        )
        event.resumed = name == "SessionStart" && (fields["source"] as? String) == "resume"
        event.effort = reportedEffort(fields)
        event.effortObserved = name == "StatusLine"
        return event
    }

    // Inspect a bounded tail of the transcript and retain only the model ID.
    static func latestClaudeReplyModel(at file: URL) -> String? {
        lastLogValue(at: file) { entry in
            guard entry["type"] as? String == "assistant", entry["isSidechain"] as? Bool != true,
                  let message = entry["message"] as? [String: Any] else { return nil }
            return modelID(message["model"])
        }
    }

    static func latestCodexUsage(at file: URL) -> UsageStats? {
        lastLogValue(at: file) { entry in
            guard entry["type"] as? String == "event_msg",
                  let payload = entry["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count" else { return nil }
            let usage = ReportedUsage.codex(payload)
            return usage.isEmpty ? nil : usage
        }
    }

    // Use the timestamp in the record, not file mtime or refresh time.
    static func latestCodexQuota(at file: URL) -> ProviderQuota? {
        lastLogValue(at: file) { entry in
            guard entry["type"] as? String == "event_msg",
                  let payload = entry["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count",
                  let stamp = entry["timestamp"] as? String,
                  let limits = ReportedUsage.codex(payload).limits, !limits.isEmpty else { return nil }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let date = formatter.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp)
            guard let date, date <= Date().addingTimeInterval(60) else { return nil }
            return ProviderQuota(limits: limits, observedAt: date, source: .codexRollout)
        }
    }

    // Bounded scan of canonical date directories. Read only local quota records,
    // skip symlinked rollout files, and never persist conversation text.
    static func recentCodexQuota(home: URL, now: Date = Date()) -> ProviderQuota? {
        let fm = FileManager.default
        let calendar = Calendar(identifier: .gregorian)
        var candidates: [(URL, Date)] = []
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let root = home.appendingPathComponent("sessions", isDirectory: true)
        for offset in 0..<8 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: now) else { continue }
            let c = calendar.dateComponents([.year, .month, .day], from: day)
            guard let year = c.year, let month = c.month, let number = c.day else { continue }
            let directory = root.appendingPathComponent(String(format: "%04d/%02d/%02d", year, month, number))
            guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { continue }
            for file in files where file.lastPathComponent.hasPrefix("rollout-") && file.pathExtension == "jsonl" {
                guard let attrs = try? file.resourceValues(forKeys: keys), attrs.isRegularFile == true,
                      attrs.isSymbolicLink != true, let modified = attrs.contentModificationDate else { continue }
                candidates.append((file, modified))
            }
        }
        return candidates.sorted { $0.1 > $1.1 }.prefix(40)
            .compactMap { latestCodexQuota(at: $0.0) }.max { $0.observedAt < $1.observedAt }
    }

    private static func lastLogValue<T>(at file: URL, parse: ([String: Any]) -> T?) -> T? {
        guard file.pathExtension == "jsonl",
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        let limit: UInt64 = 512 * 1024
        let start = end > limit ? end - limit : 0
        do {
            try handle.seek(toOffset: start)
            let data = try handle.read(upToCount: Int(limit)) ?? Data()
            let lines = data.split(separator: 10)
            for line in lines.dropFirst(start == 0 ? 0 : 1).reversed() {
                if let entry = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                   let value = parse(entry) { return value }
            }
        } catch {
            return nil
        }
        return nil
    }

    private static func reportedEffort(_ fields: [String: Any]) -> String? {
        let reasoning = fields["reasoning"] as? [String: Any]
        let effort = fields["effort"] as? [String: Any]
        let rawValues: [Any?] = [fields["reasoning_effort"], fields["effort_level"],
                                fields["effortLevel"], reasoning?["effort"], effort?["level"], fields["effort"]]
        return rawValues.lazy.compactMap { validatedEffort($0) }.first
    }

    private static func validatedEffort(_ raw: Any?) -> String? {
        guard let value = token(raw, limit: 24, punctuation: "-_") else { return nil }
        return value.lowercased()
    }

    // The latest actual turn's model and reasoning effort, not config defaults.
    static func latestCodexSettings(at file: URL) -> (model: String, effort: String?)? {
        lastLogValue(at: file) { entry in
            guard entry["type"] as? String == "turn_context",
                  let payload = entry["payload"] as? [String: Any],
                  let model = modelID(payload["model"]) else { return nil }
            return (model, reportedEffort(payload))
        }
    }

    private static func modelID(_ raw: Any?) -> String? {
        token(raw, limit: 160, punctuation: "-_./:@+[]")
    }

    private static func token(_ raw: Any?, limit: Int, punctuation: String) -> String? {
        guard let value = raw as? String, !value.isEmpty, value.utf8.count <= limit else { return nil }
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || punctuation.contains($0)) }
            ? value : nil
    }

    private static func destination(for harness: Harness, id: String, environment: [String: String]) -> Destination? {
        let app = environment["__CFBundleIdentifier"]
        if harness == .codex,
           ["com.openai.codex", "com.openai.chat"].contains(app),
           UUID(uuidString: id) != nil { return .codexThread(id) }
        let terminals = [
            "Apple_Terminal": "com.apple.Terminal", "iTerm.app": "com.googlecode.iterm2",
            "ghostty": "com.mitchellh.ghostty", "vscode": "com.microsoft.VSCode"
        ]
        if let app = app.flatMap({ token($0, limit: 120, punctuation: "-.") }),
           app.contains("."), app != "com.interactiveaitouchabar.app" {
            return .application(app)
        }
        if let id = environment["TERM_PROGRAM"].flatMap({ terminals[$0] }) { return .application(id) }
        return nil
    }
}

private extension Character {
    var isASCIIControl: Bool {
        asciiValue.map { $0 < 32 || $0 == 127 } ?? false
    }
}

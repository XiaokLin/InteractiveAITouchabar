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
            event.usage = latestCodexUsage(at: URL(fileURLWithPath: path))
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
        switch (harness, name) {
        case (.codex, "SessionStart"), (.claude, "SessionStart"):
            if fields["source"] as? String == "compact" { return nil }
            change = .phase(.ready)
        case (.codex, "UserPromptSubmit"), (.claude, "UserPromptSubmit"),
             (.codex, "PostToolUse"), (.claude, "PostToolUse"), (.claude, "PostToolUseFailure"),
             (.hermes, "pre_llm_call"):
            change = .phase(.working)
        case (.codex, "PreModelRequest"), (.codex, "PostModelRequest"):
            if let agent = fields["agent_type"] as? String, !["root", "main"].contains(agent) { return nil }
            change = name == "PreModelRequest" ? .phase(.working) : .updateModel
        case (.hermes, "pre_api_request"):
            change = .phase(.working)
        case (.hermes, "post_api_request"):
            change = .updateModel
        case (.codex, "PermissionRequest"), (.claude, "PermissionRequest"):
            change = .phase(.waiting)
        case (.claude, "Notification"):
            guard fields["notification_type"] as? String == "permission_prompt" else { return nil }
            change = .phase(.waiting)
        case (.codex, "Stop"), (.claude, "Stop"), (.hermes, "post_llm_call"):
            change = .phase(.done)
        case (.codex, "Interrupt"):
            change = .phase(.interrupted)
        case (.claude, "StopFailure"):
            change = .phase(.failed)
        case (.hermes, "on_session_end"):
            if fields["interrupted"] as? Bool == true {
                change = .phase(.interrupted)
            } else {
                change = .phase(fields["completed"] as? Bool == true ? .done : .failed)
            }
        case (.claude, "PostModelSwitch"), (.claude, "StatusLine"):
            change = .updateModel
        case (.codex, "SessionEnd"), (.claude, "SessionEnd"), (.hermes, "on_session_finalize"):
            change = .end
        default:
            return nil
        }

        let model = modelID(fields[name == "PostModelSwitch" ? "to_model" : "model"])
        if name == "StatusLine", model == nil { return nil }
        let usage: UsageStats?
        switch (harness, name) {
        case (.claude, "StatusLine"): usage = ReportedUsage.claude(fields)
        case (.hermes, "pre_api_request"), (.hermes, "post_api_request"): usage = ReportedUsage.hermes(fields)
        default: usage = nil
        }
        let project = (fields["cwd"] as? String)
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0).lastPathComponent }
            .map { String($0.filter { !$0.isNewline && !$0.isASCIIControl }.prefix(80)) }
            .flatMap { $0.isEmpty ? nil : $0 }
        return SessionEvent(
            harness: harness, sessionID: id, change: change, model: model, project: project,
            destination: destination(for: harness, id: id, environment: environment),
            usage: usage, time: time
        )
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

import Foundation

enum Hooks {
    static func receive(_ harness: Harness) {
        let now = Date()
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let event = event(harness, fields, time: now) else { return }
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
        case (.codex, "PreModelRequest"):
            if let agent = fields["agent_type"] as? String, !["root", "main"].contains(agent) { return nil }
            change = .phase(.working)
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
        case (.claude, "PostModelSwitch"):
            change = .updateModel
        case (.codex, "SessionEnd"), (.claude, "SessionEnd"), (.hermes, "on_session_finalize"):
            change = .end
        default:
            return nil
        }

        let model = token(fields[name == "PostModelSwitch" ? "to_model" : "model"], limit: 160, punctuation: "-_./:@+[]")
        let project = (fields["cwd"] as? String)
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0).lastPathComponent }
            .map { String($0.filter { !$0.isNewline && !$0.isASCIIControl }.prefix(80)) }
            .flatMap { $0.isEmpty ? nil : $0 }
        return SessionEvent(
            harness: harness, sessionID: id, change: change, model: model, project: project,
            destination: destination(for: harness, id: id, environment: environment), time: time
        )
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

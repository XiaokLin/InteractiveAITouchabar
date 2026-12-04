import Darwin
import Foundation

enum Harness: String, Codable, CaseIterable {
    case codex, claude, hermes

    var name: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .hermes: "Hermes"
        }
    }
}

enum Phase: String, Codable, Equatable {
    case ready, working, waiting, done, interrupted, failed

    var label: String {
        switch self {
        case .ready: "Ready"
        case .working: "Working"
        case .waiting: "Needs you"
        case .done: "Done"
        case .interrupted: "Interrupted"
        case .failed: "Stopped with an error"
        }
    }

    var priority: Int {
        switch self {
        case .waiting: 0
        case .working: 1
        case .done, .interrupted, .failed: 2
        case .ready: 3
        }
    }

    var isFinished: Bool {
        self == .done || self == .interrupted || self == .failed
    }

    var lifetime: TimeInterval {
        switch self {
        case .ready, .working, .waiting: 12 * 60 * 60
        case .done, .interrupted, .failed: 60 * 60
        }
    }
}

enum Change: Equatable {
    case phase(Phase)
    case updateModel
    case end
}

enum Destination: Codable, Equatable {
    case codexThread(String)
    case application(String)

    var label: String {
        switch self {
        case .codexThread: "Open Codex thread"
        case .application(let id): "Open " + (terminalNames[id] ?? "host app")
        }
    }

    private var terminalNames: [String: String] {
        [
            "com.apple.Terminal": "Terminal",
            "com.googlecode.iterm2": "iTerm2",
            "com.mitchellh.ghostty": "Ghostty",
            "com.microsoft.VSCode": "VS Code",
            "com.anthropic.claudefordesktop": "Claude"
        ]
    }
}

struct SessionEvent {
    var harness: Harness
    var sessionID: String
    var change: Change
    var model: String? = nil
    var project: String? = nil
    var destination: Destination? = nil
    var usage: UsageStats? = nil
    var time = Date()

    var key: String { harness.rawValue + ":" + sessionID }
}

struct Session: Codable, Equatable, Identifiable {
    let id: String
    let harness: Harness
    var phase: Phase
    var phaseSince: Date
    var updated: Date
    var model: String?
    var project: String?
    var destination: Destination?
    var usage: UsageStats? = nil
    var startedAt: Date? = nil
    var endedAt: Date? = nil

    func elapsed(at now: Date) -> TimeInterval {
        max(0, (endedAt ?? now).timeIntervalSince(startedAt ?? phaseSince))
    }

    var title: String { project ?? harness.name }
    var modelName: String { model ?? "Model unavailable" }
}

struct ModelMark {
    let shortName: String
    let family: String

    var logo: String? {
        switch family {
        case "GPT": "openai"
        case "Opus", "Sonnet", "Haiku", "Fable", "Mythos", "Claude": "claude"
        case "DeepSeek": "deepseek"
        case "Gemini": "gemini"
        default: nil
        }
    }

    init(_ model: String?) {
        guard let model else {
            (shortName, family) = ("AI", "Unknown model")
            return
        }
        let words = model.lowercased().split { !$0.isLetter && !$0.isNumber }
        let known: [(String, String, String)] = [
            ("opus", "O", "Opus"), ("sonnet", "S", "Sonnet"), ("haiku", "H", "Haiku"),
            ("fable", "F", "Fable"), ("mythos", "M", "Mythos"), ("claude", "C", "Claude"),
            ("gpt", "GPT", "GPT"), ("openai", "GPT", "GPT"),
            ("codex", "GPT", "GPT"), ("gemini", "Ge", "Gemini"),
            ("deepseek", "DS", "DeepSeek"), ("qwen", "Q", "Qwen"),
            ("llama", "L", "Llama"), ("mistral", "Mi", "Mistral"),
            ("kimi", "K", "Kimi"), ("glm", "GLM", "GLM"), ("grok", "G", "Grok")
        ]
        if let match = known.first(where: { words.contains(Substring($0.0)) }) {
            (shortName, family) = (match.1, match.2)
        } else {
            let name = model.split(separator: "/").last.map(String.init) ?? model
            (shortName, family) = (String(name.prefix(3)).uppercased(), name)
        }
    }
}

enum SessionMascot: Equatable {
    case claude, codex

    init?(session: Session) {
        switch ModelMark(session.model).logo {
        case "claude": self = .claude
        case "openai": self = .codex
        case nil where session.model == nil && session.harness == .claude: self = .claude
        case nil where session.model == nil && session.harness == .codex: self = .codex
        default: return nil
        }
    }

    static func motion(for session: Session, at now: Date) -> Phase {
        switch session.phase {
        case .working where now.timeIntervalSince(session.updated) < 20 * 60: .working
        case .waiting: .waiting
        case .done where now.timeIntervalSince(session.phaseSince) < 60: .done
        default: .ready
        }
    }
}

struct SessionLedger: Codable {
    private(set) var sessions: [String: Session] = [:]
    private var closed: [String: Date] = [:]

    mutating func apply(_ event: SessionEvent) {
        prune(at: event.time)
        let old = sessions[event.key]
        if let closedAt = closed[event.key] {
            guard event.time > closedAt, event.change == .phase(.ready) || event.change == .phase(.working) else { return }
            closed.removeValue(forKey: event.key)
        }
        guard old.map({ event.time >= $0.updated }) ?? true else { return }

        let modelChanged = old?.model.flatMap { oldModel in
            event.model.map { $0.lowercased().split(separator: "/").last != oldModel.lowercased().split(separator: "/").last }
        } ?? false
        let usage = (old?.usage ?? UsageStats()).merging(event.usage, modelChanged: modelChanged)
        if event.change == .end {
            if var finished = old, finished.phase.isFinished {
                finished.endedAt = event.time
                finished.usage = usage.isEmpty ? nil : usage
                sessions[event.key] = finished
            } else {
                sessions.removeValue(forKey: event.key)
            }
            closed[event.key] = event.time
            return
        }

        var phase = old?.phase ?? .ready
        if case .phase(let newPhase) = event.change { phase = newPhase }
        sessions[event.key] = Session(
            id: event.key, harness: event.harness, phase: phase,
            phaseSince: old?.phase == phase ? old?.phaseSince ?? event.time : event.time,
            updated: event.time,
            model: event.model ?? old?.model,
            project: event.project ?? old?.project,
            destination: event.destination ?? old?.destination,
            usage: usage.isEmpty ? nil : usage,
            startedAt: old?.endedAt == nil ? old?.startedAt ?? old?.phaseSince ?? event.time : event.time
        )
    }

    mutating func prune(at time: Date) {
        sessions = sessions.filter { time.timeIntervalSince($0.value.updated) < $0.value.phase.lifetime }
        closed = closed.filter { time.timeIntervalSince($0.value) < 12 * 60 * 60 }
    }

    func visible(at time: Date = Date()) -> [Session] {
        var current = self
        current.prune(at: time)
        return current.sessions.values.sorted(by: Self.ordered)
    }

    static func focus(_ sessions: [Session], pin: String?) -> Session? {
        let ordered = sessions.sorted(by: ordered)
        return ordered.first(where: { $0.phase == .waiting })
            ?? ordered.first(where: { $0.id == pin })
            ?? ordered.first(where: { $0.phase == .working })
            ?? ordered.max { $0.updated < $1.updated }
    }

    private static func ordered(_ first: Session, _ second: Session) -> Bool {
        if first.phase.priority != second.phase.priority { return first.phase.priority < second.phase.priority }
        if first.phase == .waiting, first.phaseSince != second.phaseSince { return first.phaseSince < second.phaseSince }
        if first.updated != second.updated { return first.updated > second.updated }
        return first.id < second.id
    }
}

struct SessionStore {
    let directory: URL
    private var snapshot: URL { directory.appendingPathComponent("sessions.json") }

    init(directory: URL? = nil) {
        let override = ProcessInfo.processInfo.environment["IAT_STATE_DIR"]
        self.directory = directory ?? override.map { URL(fileURLWithPath: $0, isDirectory: true) } ??
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/InteractiveAITouchabar", isDirectory: true)
    }

    func load() -> SessionLedger {
        guard let data = try? Data(contentsOf: snapshot),
              let ledger = try? JSONDecoder().decode(SessionLedger.self, from: data) else { return SessionLedger() }
        return ledger
    }

    func record(_ event: SessionEvent) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let descriptor = open(directory.appendingPathComponent("sessions.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        defer { flock(descriptor, LOCK_UN) }

        var ledger = load()
        ledger.apply(event)
        let data = try JSONEncoder().encode(ledger)
        try data.write(to: snapshot, options: .atomic)
    }
}

enum DemoScenario: Int {
    case sonnet, codex, approval

    static let pinnedSession = "demo:hermes"
    private static let startedAt = Date().addingTimeInterval(-420)

    var next: DemoScenario {
        switch self {
        case .sonnet: .codex
        case .codex: .approval
        case .approval: .sonnet
        }
    }

    var sessions: [Session] {
        let time = Self.startedAt.addingTimeInterval(Double(rawValue))
        return [
            Session(id: "demo:codex", harness: .codex, phase: self == .approval ? .waiting : .working,
                    phaseSince: time, updated: time, model: "gpt-6.1-sol", project: "Website", destination: nil,
                    usage: UsageStats(context: ContextStats(used: 58_200, capacity: 272_000), sessionTokens: 296_000,
                                      limits: [
                                        UsageLimit(windowMinutes: 300, usedPercent: 24, resetsAt: time.addingTimeInterval(7200)),
                                        UsageLimit(windowMinutes: 10080, usedPercent: 39, resetsAt: time.addingTimeInterval(259_200))
                                      ]),
                    startedAt: Self.startedAt),
            Session(id: "demo:claude", harness: .claude, phase: .done,
                    phaseSince: time, updated: time, model: "claude-opus-5-5", project: "API", destination: nil),
            Session(id: Self.pinnedSession, harness: .hermes, phase: .working,
                    phaseSince: time, updated: time, model: self == .sonnet ? "claude-sonnet-5" : "gpt-6.2-astra",
                    project: "Research", destination: nil,
                    usage: UsageStats(context: ContextStats(used: 27_400, capacity: 128_000), requestTokens: 28_032),
                    startedAt: Self.startedAt)
        ]
    }
}

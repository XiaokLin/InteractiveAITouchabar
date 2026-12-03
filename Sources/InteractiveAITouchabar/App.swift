import AppKit
import SwiftUI

@main
enum InteractiveAITouchabar {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "hook" {
            if let name = arguments.dropFirst().first, let harness = Harness(rawValue: name) { Hooks.receive(harness) }
            return
        }
        if arguments.first == "status" {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(SessionStore().load().visible()) {
                print(String(decoding: data, as: UTF8.self))
            }
            return
        }

        let app = NSApplication.shared
        let delegate = AppDelegate(demo: arguments.contains("--demo"))
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let state: AppState
    private let touchBar = TouchBar()
    private var timer: Timer?

    init(demo: Bool) {
        state = AppState(demo: demo)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let button = status.button else { return }
        button.target = self
        button.action = #selector(togglePopover)
        button.setAccessibilityLabel("Interactive AI Touchbar")
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: SessionPanel(state: state))

        state.onChange = { [weak self] in self?.render() }
        touchBar.onTap = { [weak self] in
            guard let self else { return }
            if let session = state.focus, session.destination != nil, !state.demo {
                state.open(session)
            } else {
                togglePopover()
            }
        }
        touchBar.onHold = { [weak self] in self?.showPopover() }
        state.refresh()
        render()

        let timer = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in self?.state.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if state.demo { DispatchQueue.main.async { [weak self] in self?.showPopover() } }
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        _ = touchBar.setVisible(false)
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil) } else { showPopover() }
    }

    private func showPopover() {
        guard !popover.isShown, let button = status.button else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func render() {
        guard let button = status.button else { return }
        let focus = state.focus
        let mark = ModelMark(focus?.model)
        button.title = focus.map { mark.shortName + " " + $0.phase.indicator } ?? "AI"
        if state.attentionCount > 1 { button.title += String(state.attentionCount) }
        let description = focus.map { "\($0.modelName), \($0.phase.label), \($0.title)" } ?? "No active AI sessions"
        button.toolTip = description
        button.setAccessibilityValue(description)

        if state.showTouchBar {
            if touchBar.setVisible(true) {
                touchBar.update(session: focus, attention: state.attentionCount)
            } else {
                state.setTouchBarUnavailable()
            }
        } else {
            _ = touchBar.setVisible(false)
        }
    }
}

extension Phase {
    var indicator: String {
        switch self {
        case .ready: "·"
        case .working: "◌"
        case .waiting: "!"
        case .done: "✓"
        case .interrupted: "–"
        case .failed: "×"
        }
    }

    var tint: Color {
        switch self {
        case .waiting: .orange
        case .working: .cyan
        case .done: .green
        case .failed: .red
        case .ready, .interrupted: .secondary
        }
    }
}

final class AppState: ObservableObject {
    @Published private(set) var sessions: [Session] = []
    @Published private(set) var pin = UserDefaults.standard.string(forKey: "pin")
    @Published private(set) var demo: Bool
    @Published private(set) var showTouchBar = UserDefaults.standard.bool(forKey: "showTouchBar")
    @Published private(set) var message: String?
    var onChange: (() -> Void)?
    private let store = SessionStore()
    private var demoStep = 0

    init(demo: Bool) { self.demo = demo }

    var focus: Session? { SessionLedger.focus(sessions, pin: pin) }
    var attentionCount: Int { sessions.filter { $0.phase == .waiting }.count }

    func refresh() {
        let next = demo ? demoSessions() : store.load().visible()
        guard sessions != next else { return }
        sessions = next
        onChange?()
    }

    func togglePin(_ session: Session) {
        pin = pin == session.id ? nil : session.id
        if !demo { UserDefaults.standard.set(pin, forKey: "pin") }
        onChange?()
    }

    func toggleDemo() {
        demo.toggle()
        demoStep = 0
        pin = UserDefaults.standard.string(forKey: "pin")
        message = nil
        refresh()
    }

    func advanceDemo() {
        demoStep = (demoStep + 1) % 3
        refresh()
    }

    func toggleTouchBar() {
        message = nil
        showTouchBar.toggle()
        UserDefaults.standard.set(showTouchBar, forKey: "showTouchBar")
        onChange?()
    }

    func setTouchBarUnavailable() {
        showTouchBar = false
        UserDefaults.standard.set(false, forKey: "showTouchBar")
        message = "The Touch Bar Control Strip is unavailable on this Mac."
    }

    func open(_ session: Session) {
        guard let destination = session.destination, !demo else { return }
        switch destination {
        case .codexThread(let id):
            guard let url = URL(string: "codex://threads/\(id)"), NSWorkspace.shared.open(url) else {
                message = "Couldn’t open this Codex thread."
                return
            }
        case .application(let bundleID):
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                running.activate()
            } else {
                message = "This session’s host app is no longer running."
            }
        }
    }

    private func demoSessions() -> [Session] {
        let time = Date(timeIntervalSince1970: 1_800_000_000 + Double(demoStep))
        return [
            Session(id: "demo:codex", harness: .codex, phase: demoStep == 2 ? .waiting : .working,
                    phaseSince: time, updated: time, model: "gpt-6.1-sol", project: "Website", destination: nil),
            Session(id: "demo:claude", harness: .claude, phase: .done,
                    phaseSince: time, updated: time, model: "claude-opus-5-5", project: "API", destination: nil),
            Session(id: "demo:hermes", harness: .hermes, phase: demoStep == 0 ? .ready : .working,
                    phaseSince: time, updated: time, model: demoStep == 0 ? "deepseek-v4" : "claude-sonnet-5",
                    project: "Research", destination: nil)
        ]
    }
}

struct SessionPanel: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if state.sessions.isEmpty {
                Text("No sessions connected")
                    .font(.headline)
                Text("Install the hooks for your harness, then start a new session.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.callout)
                    .padding(.bottom, 4)
            } else {
                if let focus = state.focus { row(focus, focused: true) }
                let others = state.sessions.filter { $0.id != state.focus?.id }
                if !others.isEmpty {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(others) { row($0, focused: false) }
                        }
                    }
                    .frame(height: min(CGFloat(others.count) * 67, 230))
                }
            }
            if let message = state.message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button(state.demo ? "Exit demo" : "Try demo", action: state.toggleDemo)
                if state.demo { Button("Next example", action: state.advanceDemo) }
                Spacer()
                Menu {
                    Toggle("Touch Bar", isOn: Binding(get: { state.showTouchBar }, set: { _ in state.toggleTouchBar() }))
                    Divider()
                    Button("Quit Interactive AI Touchbar") { NSApplication.shared.terminate(nil) }
                } label: {
                    Image(systemName: "gearshape").accessibilityLabel("Settings")
                }
                .fixedSize()
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 360)
    }

    private var header: some View {
        HStack {
            Text(state.demo ? "Demo sessions" : "Agent sessions").font(.headline)
            Spacer()
            if state.attentionCount > 0 {
                Label("\(state.attentionCount) need attention", systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func row(_ session: Session, focused: Bool) -> some View {
        let mark = ModelMark(session.model)
        return HStack(spacing: 10) {
            Text(mark.shortName)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(session.phase.tint)
                .frame(width: 36, height: 36)
                .background(session.phase.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(session.modelName + " · " + session.harness.name)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Label(session.phase.label, systemImage: icon(for: session.phase))
                    .font(.caption2).foregroundStyle(session.phase.tint)
            }
            Spacer(minLength: 0)
            if let destination = session.destination {
                Button { state.open(session) } label: { Image(systemName: "arrow.up.right") }
                    .help(destination.label)
                    .accessibilityLabel(destination.label)
            }
            Button { state.togglePin(session) } label: {
                Image(systemName: state.pin == session.id ? "pin.fill" : "pin")
            }
            .help(state.pin == session.id ? "Unpin session" : "Pin session")
            .accessibilityLabel(state.pin == session.id ? "Unpin session" : "Pin session")
        }
        .padding(8)
        .background(focused ? Color.primary.opacity(0.055) : .clear, in: RoundedRectangle(cornerRadius: 9))
    }

    private func icon(for phase: Phase) -> String {
        switch phase {
        case .ready: "circle"
        case .working: "circle.dotted"
        case .waiting: "exclamationmark.circle.fill"
        case .done: "checkmark.circle"
        case .interrupted: "pause.circle"
        case .failed: "xmark.circle"
        }
    }
}

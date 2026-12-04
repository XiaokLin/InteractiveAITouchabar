import AppKit
import SwiftUI

@main
enum InteractiveAITouchabar {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "hook" {
            if let name = arguments.dropFirst().first {
                if name == "claude-statusline" {
                    Hooks.receive(.claude, statusLine: true)
                } else if let harness = Harness(rawValue: name) {
                    Hooks.receive(harness)
                }
            }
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
        touchBar.onOpen = { [weak self] in
            guard let self else { return }
            if let session = state.focus, session.destination != nil, !state.demo {
                state.open(session)
            } else {
                togglePopover()
            }
        }
        touchBar.onFallback = { [weak self] in self?.showPopover() }
        state.refresh()
        render()

        let timer = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in
            self?.state.refresh()
            self?.touchBar.tick()
        }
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
        let logo = ModelLogo.menuImage(for: mark)
        button.image = logo
        button.imagePosition = .imageLeft
        if state.demo {
            button.title = "Demo"
        } else {
            let stateSuffix = focus?.phase.indicator ?? ""
            button.title = logo == nil ? ([mark.shortName, stateSuffix].filter { !$0.isEmpty }.joined(separator: " ")) : stateSuffix
            if state.attentionCount > 1 { button.title += String(state.attentionCount) }
        }
        let description = focus.map { "\($0.modelName), \($0.phase.label), \($0.title)" } ?? "No active AI sessions"
        button.toolTip = state.demo ? "Demo · " + description : description
        button.setAccessibilityValue(description)

        if state.showTouchBar {
            if touchBar.setVisible(true) {
                touchBar.update(session: focus, attention: state.attentionCount, demo: state.demo,
                                expandOnActivity: state.expandTouchBar)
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
    @Published private(set) var pin: String?
    @Published private(set) var demo: Bool
    @Published private(set) var showTouchBar = UserDefaults.standard.bool(forKey: "showTouchBar")
    @Published private(set) var expandTouchBar = UserDefaults.standard.bool(forKey: "expandTouchBar")
    @Published private(set) var message: String?
    var onChange: (() -> Void)?
    private let store = SessionStore()
    private var demoScenario = DemoScenario.sonnet

    init(demo: Bool) {
        self.demo = demo
        pin = demo ? DemoScenario.pinnedSession : UserDefaults.standard.string(forKey: "pin")
    }

    var focus: Session? { SessionLedger.focus(sessions, pin: pin) }
    var attentionCount: Int { sessions.filter { $0.phase == .waiting }.count }

    func refresh() {
        let next = demo ? demoScenario.sessions : store.load().visible()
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
        demoScenario = .sonnet
        pin = demo ? DemoScenario.pinnedSession : UserDefaults.standard.string(forKey: "pin")
        message = nil
        refresh()
    }

    func advanceDemo() {
        demoScenario = demoScenario.next
        refresh()
    }

    func toggleTouchBar() {
        message = nil
        showTouchBar.toggle()
        UserDefaults.standard.set(showTouchBar, forKey: "showTouchBar")
        onChange?()
    }

    func toggleTouchBarExpansion() {
        expandTouchBar.toggle()
        UserDefaults.standard.set(expandTouchBar, forKey: "expandTouchBar")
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
                Link("Connect your terminal agents", destination: URL(string: "https://github.com/XiaokLin/InteractiveAITouchabar#connect-your-agents")!)
                    .font(.callout)
            } else {
                if let focus = state.focus {
                    row(focus, focused: true)
                    metrics(focus)
                }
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
                Toggle("Touch Bar", isOn: Binding(get: { state.showTouchBar }, set: { _ in state.toggleTouchBar() }))
                    .toggleStyle(.switch)
                Menu {
                    Toggle("Expand Touch Bar during activity",
                           isOn: Binding(get: { state.expandTouchBar }, set: { _ in state.toggleTouchBarExpansion() }))
                        .disabled(!state.showTouchBar)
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
            Group {
                if let logo = ModelLogo.image(for: mark) {
                    Image(nsImage: logo).resizable().scaledToFit().frame(width: 20, height: 20)
                } else {
                    Text(mark.shortName)
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 36, height: 36)
            .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 9))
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

    private func metrics(_ session: Session) -> some View {
        TimelineView(.periodic(from: .now, by: 2)) { timeline in
            let context = session.usage?.context
            let limits = session.usage?.activeLimits(at: timeline.date) ?? []
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    metric("Context window", value: context?.display ?? "Unavailable",
                           detail: context?.remainingLabel.map { $0.replacingOccurrences(of: " left", with: " tokens left") })
                    metric("Session time", value: compactDuration(session.elapsed(at: timeline.date)),
                           detail: session.usage?.sessionTokens.map { compactTokens($0) + " session tokens" }
                               ?? session.usage?.requestTokens.map { compactTokens($0) + " last request" })
                }
                GridRow {
                    if let first = limits.first {
                        metric(first.label, value: first.remaining, detail: first.resetDescription(at: timeline.date))
                        if limits.count > 1 {
                            let second = limits[1]
                            metric(second.label, value: second.remaining, detail: second.resetDescription(at: timeline.date))
                        }
                    } else {
                        metric("Plan limits", value: "Unavailable")
                    }
                }
            }
        }
    }

    private func metric(_ title: String, value: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.callout, design: .monospaced).weight(.semibold))
            if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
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

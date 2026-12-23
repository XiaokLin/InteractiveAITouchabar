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
        if arguments.first == "touchbar-diagnostics" {
            print(TouchBar.diagnostics())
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
                if !state.open(session) { showPopover() }
            } else {
                showPopover()
            }
        }
        touchBar.onFallback = { [weak self] in self?.showPopover() }
        state.onShowTouchBar = { [weak self] in
            guard let self else { return false }
            return touchBar.showDetails()
        }
        state.refresh()
        state.checkConnections()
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
        state.checkConnections()
        let screen = button.window?.screen ?? NSScreen.main
        state.panelBodyHeightLimit = max(120, min(420, (screen?.visibleFrame.height ?? 650) - 160))
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func render() {
        guard let button = status.button else { return }
        let focus = state.focus
        let mark = focus.map { ModelMark(session: $0) } ?? ModelMark(nil)
        let logo = ModelLogo.menuImage(for: mark)
        button.image = logo
        button.imagePosition = .imageLeft
        if state.demo {
            button.title = "Demo"
        } else {
            let stateSuffix = focus.map { $0.phase == .waiting && !$0.needsAttention ? "–" : $0.phase.indicator } ?? ""
            let name = focus?.harness == .claude ? "Claude" : focus?.harness.name ?? "AI"
            button.title = [name, stateSuffix].filter { !$0.isEmpty }.joined(separator: " ")
            if state.attentionCount > 1 { button.title += String(state.attentionCount) }
        }
        let description = focus.map { "\($0.modelName), \($0.phaseLabel), \($0.title)" } ?? "No active AI sessions"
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
    @Published private(set) var showTouchBar = UserDefaults.standard.object(forKey: "showTouchBar") as? Bool
        ?? TouchBar.hardwareDetected
    @Published private(set) var touchBarMessage: String?
    @Published var panelBodyHeightLimit: CGFloat = 420
    @Published private(set) var expandTouchBar = UserDefaults.standard.bool(forKey: "expandTouchBar")
    @Published private(set) var message: String?
    @Published private(set) var connections: [Harness: HookConfiguration] = [:]
    @Published private(set) var connectionError: String?
    @Published private(set) var checkingConnections = false
    @Published private(set) var configuring: Harness?
    @Published private(set) var verified: Set<Harness> = []
    @Published private(set) var verificationPending: [Harness: Date] = [:]
    @Published private(set) var lastEvents: [String: Date] = [:]
    var onChange: (() -> Void)?
    var onShowTouchBar: (() -> Bool)?
    private let store = SessionStore()
    private var demoScenario = DemoScenario.sonnet

    init(demo: Bool) {
        self.demo = demo
        pin = demo ? demoScenario.pinnedSession : Self.livePin()
        verified = Set(Harness.allCases.filter { UserDefaults.standard.bool(forKey: "verified-\($0.rawValue)") })
    }

    private static func livePin() -> String? {
        guard let saved = UserDefaults.standard.string(forKey: "pin") else { return nil }
        guard SessionLedger.isSupportedKey(saved) else {
            UserDefaults.standard.removeObject(forKey: "pin")
            return nil
        }
        return saved
    }

    var focus: Session? { SessionLedger.focus(sessions, pin: pin) }
    var attentionCount: Int { sessions.filter(\.needsAttention).count }

    func refresh() {
        let ledger = store.load()
        if !demo {
            if lastEvents != ledger.lastEvents { lastEvents = ledger.lastEvents }
            for (harness, started) in verificationPending {
                if connections[harness]?.state == .configured,
                   ledger.verifiedPrompt(from: harness, after: started) {
                    verified.insert(harness)
                    UserDefaults.standard.set(true, forKey: "verified-\(harness.rawValue)")
                    verificationPending.removeValue(forKey: harness)
                    message = "\(harness.name) verified. Live events are arriving."
                }
            }
        }
        let next = demo ? demoScenario.sessions : ledger.visible().filter {
            connections[$0.harness]?.state != .disconnected
        }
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
        pin = demo ? demoScenario.pinnedSession : Self.livePin()
        message = nil
        refresh()
        if demo {
            if showTouchBar { requestTouchBar() }
        } else { checkConnections() }
    }

    func advanceDemo() {
        demoScenario = demoScenario.next
        pin = demoScenario.pinnedSession
        refresh()
    }

    func toggleTouchBar() {
        touchBarMessage = nil
        showTouchBar.toggle()
        UserDefaults.standard.set(showTouchBar, forKey: "showTouchBar")
        onChange?()
    }

    func requestTouchBar() {
        if !showTouchBar {
            showTouchBar = true
            UserDefaults.standard.set(true, forKey: "showTouchBar")
            onChange?()
        }
        guard showTouchBar, onShowTouchBar?() == true else {
            touchBarMessage = "Touch Bar presentation API unavailable. Use the menu bar instead."
            return
        }
        touchBarMessage = "Display requested. If the physical bar stays unchanged, check Keyboard → Touch Bar Settings."
    }

    func toggleTouchBarExpansion() {
        expandTouchBar.toggle()
        UserDefaults.standard.set(expandTouchBar, forKey: "expandTouchBar")
        onChange?()
    }

    func setTouchBarUnavailable() {
        showTouchBar = false
        UserDefaults.standard.set(false, forKey: "showTouchBar")
        touchBarMessage = "The Touch Bar presentation API is unavailable. The menu bar still works."
    }

    func checkConnections() {
        guard !checkingConnections, configuring == nil, !demo else { return }
        checkingConnections = true
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try HookSetup.inspect() }
            DispatchQueue.main.async {
                self.checkingConnections = false
                switch result {
                case .success(let configs):
                    self.connectionError = nil
                    self.connections = configs
                    for harness in Harness.allCases where configs[harness]?.state != .configured {
                        self.forgetVerification(harness)
                    }
                    self.refresh()
                case .failure(let error):
                    self.connectionError = error.localizedDescription
                }
            }
        }
    }

    func configure(_ harness: Harness, operation: HookSetup.Operation, statusLine: Bool = false) {
        guard configuring == nil, !checkingConnections, !demo, operation != .status else { return }
        configuring = harness
        message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try HookSetup.run(operation, harness: harness, statusLine: statusLine) }
            DispatchQueue.main.async {
                self.configuring = nil
                switch result {
                case .success:
                    self.forgetVerification(harness)
                    if operation == .install {
                        self.message = harness == .codex
                            ? "Hooks installed. Review and trust them with /hooks or Settings → Hooks, then restart Codex."
                            : "Hooks installed. Restart Claude Code, then verify."
                    } else {
                        self.message = "Disconnected \(harness.name). Existing user hooks were preserved. Restart the agent."
                    }
                case .failure(let error):
                    self.message = error.localizedDescription
                }
                self.checkConnections()
            }
        }
    }

    private func forgetVerification(_ harness: Harness) {
        if verified.contains(harness) { verified.remove(harness) }
        UserDefaults.standard.removeObject(forKey: "verified-\(harness.rawValue)")
        if verificationPending[harness] != nil { verificationPending.removeValue(forKey: harness) }
    }

    func verify(_ harness: Harness) {
        guard !demo, connections[harness]?.state == .configured else { return }
        verificationPending[harness] = Date()
        message = "Send a new prompt in \(harness.name). Only a fresh event from this agent verifies the connection."
    }

    func cancelVerification(_ harness: Harness) {
        verificationPending.removeValue(forKey: harness)
        message = nil
    }

    func dismissAlert(_ session: Session) {
        guard !demo else { return }
        do {
            let paused = try store.dismissAlert(session)
            refresh()
            message = paused ? "Alert paused locally. Resolve the request in the agent; no approval was sent."
                : "This request has already changed. No action was sent."
        } catch {
            message = "Couldn’t pause the alert: \(error.localizedDescription)"
        }
    }

    @discardableResult
    func open(_ session: Session) -> Bool {
        guard let destination = session.destination, !demo else { return false }
        switch destination {
        case .codexThread(let id):
            guard let url = URL(string: "codex://threads/\(id)"), NSWorkspace.shared.open(url) else {
                message = "Couldn’t open this Codex thread."
                return false
            }
            return true
        case .application(let bundleID):
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
               running.activate() {
                return true
            }
            message = "This session’s host app is no longer running or couldn’t be activated."
            return false
        }
    }
}

struct SessionPanel: View {
    @ObservedObject var state: AppState
    @State private var showConnections = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !state.demo && (showConnections || state.sessions.isEmpty) {
                        ConnectionPanel(state: state)
                        Divider()
                    }
                    if state.sessions.isEmpty {
                        Text("No active coding sessions").font(.headline)
                        Text("Launch a connected agent and send a prompt.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        if let focus = state.focus {
                            row(focus, focused: true)
                            metrics(focus)
                        }
                        ForEach(state.sessions.filter { $0.id != state.focus?.id }) {
                            row($0, focused: false)
                        }
                    }
                    if let message = state.message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let message = state.touchBarMessage {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 5)
            }
            // Bound the whole content area rather than just the session list.
            // The header and controls remain on screen even with connections,
            // long messages or many sessions, including small laptop displays.
            .frame(height: bodyHeight)
            Divider()
            HStack {
                Button(state.demo ? "Exit demo" : "Try demo", action: state.toggleDemo)
                if !state.demo && !state.sessions.isEmpty {
                    Button(showConnections ? "Sessions" : "Connections") {
                        showConnections.toggle()
                        if showConnections { state.checkConnections() }
                    }
                }
                if state.demo { Button("Next example", action: state.advanceDemo) }
                Spacer()
                Menu {
                    Toggle("Show during new activity",
                           isOn: Binding(get: { state.expandTouchBar }, set: { _ in state.toggleTouchBarExpansion() }))
                        .disabled(!state.showTouchBar)
                    Divider()
                    Button("Quit Interactive AI Touchbar") { NSApplication.shared.terminate(nil) }
                } label: {
                    Image(systemName: "gearshape").accessibilityLabel("Settings")
                }
                .fixedSize()
            }
            HStack {
                Toggle("Touch Bar", isOn: Binding(get: { state.showTouchBar }, set: { _ in state.toggleTouchBar() }))
                    .toggleStyle(.switch)
                Spacer()
                Button("Show Touch Bar", action: state.requestTouchBar)
            }
            .controlSize(.regular)
        }
        .padding(14)
        .frame(width: 376)
        .controlSize(.small)
    }

    private var bodyHeight: CGFloat {
        let connections = !state.demo && (showConnections || state.sessions.isEmpty)
        let messages = (state.message != nil ? 44 : 0) + (state.touchBarMessage != nil ? 44 : 0)
        let rows = max(0, state.sessions.count - 1)
        let base = state.sessions.isEmpty ? 78 : 216 + CGFloat(rows) * 62
        return min(state.panelBodyHeightLimit, base + CGFloat(messages) + (connections ? 240 : 0))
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
        let mark = ModelMark(session: session)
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
                Label(session.phaseLabel, systemImage: icon(for: session.phase))
                    .font(.caption2).foregroundStyle(session.phase.tint)
            }
            Spacer(minLength: 0)
            if let destination = session.destination {
                Button { state.open(session) } label: { Image(systemName: "arrow.up.right") }
                    .help(destination.label)
                    .accessibilityLabel(destination.label)
            }
            if session.needsAttention && !state.demo {
                Button { state.dismissAlert(session) } label: { Image(systemName: "bell.slash") }
                    .help("Pause this local alert (does not approve the request)")
                    .accessibilityLabel("Pause approval alert")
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
                           detail: session.usage?.sessionTokens.map { compactTokens($0) + " cumulative tokens" }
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
            if let detail {
                Text(detail).font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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

private struct ConnectionPanel: View {
    @ObservedObject var state: AppState
    @State private var enableClaudeStatusLine = false
    @State private var action: SetupAction?

    private struct SetupAction: Identifiable {
        var id: String { harness.rawValue + operation.rawValue }
        let harness: Harness
        let operation: HookSetup.Operation
        var statusLine = false
        var title: String { operation == .uninstall ? "Disconnect" : "Install or repair hooks" }
    }

    private var busy: Bool { state.checkingConnections || state.configuring != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Agent connections").font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Refresh", action: state.checkConnections).disabled(busy)
            }
            if let error = state.connectionError {
                Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Harness.allCases, id: \.self) { agent in
                connectionRow(agent)
            }
            Text("Hook events stay on this Mac. Existing hooks and custom Claude status lines are preserved.")
                .font(.caption2).foregroundStyle(.secondary)
            Link("Manual setup and troubleshooting", destination:
                    URL(string: "https://github.com/XiaokLin/InteractiveAITouchabar#connect-your-agents")!)
                .font(.caption)
        }
        .controlSize(.small)
        .alert(item: $action) { item in
            let file = state.connections[item.harness]?.path ?? "the agent’s user hook configuration"
            let explanation = item.operation == .uninstall
                ? "Remove only this app’s hook commands from " + file + ". Other settings are retained. Restart the agent afterward."
                : "Add this app’s lifecycle hooks to " + file + ". Existing hooks are kept. " +
                  (item.statusLine ? "An unused Claude status line will also be connected. " : "") +
                  "Restart the agent, then verify by sending a new prompt."
            return Alert(title: Text(item.title + " · " + item.harness.name),
                         message: Text(explanation),
                         primaryButton: .default(Text(item.operation == .uninstall ? "Disconnect" : "Install")) {
                             state.configure(item.harness, operation: item.operation, statusLine: item.statusLine)
                         }, secondaryButton: .cancel())
        }
    }

    private func connectionRow(_ harness: Harness) -> some View {
        let config = state.connections[harness]
        let pending = state.verificationPending[harness] != nil
        let isVerified = state.verified.contains(harness)
        let active = state.sessions.contains {
            $0.harness == harness && ($0.phase == .working || $0.needsAttention)
        }
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(harness.name).font(.subheadline.weight(.semibold))
                Spacer()
                Text(connectionLabel(config, pending: pending, verified: isVerified, active: active))
                    .font(.caption)
                    .foregroundStyle(config?.state == .configured && isVerified ? Color.green : Color.secondary)
            }
            if let detail = config?.error {
                Text(detail).font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if harness == .claude, config?.statusline == "unused" {
                Toggle("Enable context and plan limits via an unused status line", isOn: $enableClaudeStatusLine)
                    .font(.caption)
            }
            if config?.statusline == "custom" {
                Text("Custom status line preserved; some usage metrics may be unavailable.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            HStack {
                switch config?.state {
                case .configured:
                    if pending {
                        Button("Cancel test") { state.cancelVerification(harness) }
                        Text("Send a new prompt…").font(.caption2).foregroundStyle(.secondary)
                    } else {
                        Button(isVerified ? "Verify again" : "Verify") { state.verify(harness) }
                        Button("Repair…") { action = SetupAction(harness: harness, operation: .install,
                                                                 statusLine: harness == .claude && enableClaudeStatusLine) }
                    }
                    Button("Disconnect…") { action = SetupAction(harness: harness, operation: .uninstall) }
                case .repair:
                    Button("Repair…") { action = SetupAction(harness: harness, operation: .install,
                                                             statusLine: harness == .claude && enableClaudeStatusLine) }
                    Button("Disconnect…") { action = SetupAction(harness: harness, operation: .uninstall) }
                case .disconnected:
                    Button("Connect…") { action = SetupAction(harness: harness, operation: .install,
                                                              statusLine: harness == .claude && enableClaudeStatusLine) }
                case .error, nil:
                    Text("Check configuration, then Refresh.").font(.caption2).foregroundStyle(.secondary)
                }
            }.disabled(busy)
            if let seen = state.lastEvents[harness.rawValue], config?.state == .configured {
                Text("Last event: " + seen.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(8)
         .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private func connectionLabel(_ config: HookConfiguration?, pending: Bool, verified: Bool, active: Bool) -> String {
        switch config?.state {
        case .configured:
            if pending { return "Awaiting test prompt" }
            if verified { return active ? "Connected · active" : "Connected · idle" }
            return "Installed · verify"
        case .disconnected: return "Not connected"
        case .repair: return "Needs repair"
        case .error: return "Configuration error"
        case nil: return "Not checked"
        }
    }
}

import AppKit
import SwiftUI
import ServiceManagement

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

// A fixed-size, nonactivating status panel avoids NSPopover's intrinsic-size
// negotiation (and off-anchor placement) on newer versions of macOS.
private final class StatusPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// An ordinary, explicitly opened foreground window isolates Apple's public
// responder-chain Touch Bar API from the private global modal bridge.
private final class ForegroundTouchBarProbe: NSView, NSTouchBarDelegate {
    private let probeID = NSTouchBarItem.Identifier("com.interactiveaitouchabar.foreground-probe")
    private let label = NSTextField(wrappingLabelWithString:
        "Keep this window focused and look at your physical Touch Bar. Tap the Native Touch Bar button if it appears. Close this window when finished.")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.alignment = .center
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    override func makeTouchBar() -> NSTouchBar? {
        let bar = NSTouchBar()
        bar.delegate = self
        bar.defaultItemIdentifiers = [probeID]
        return bar
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        guard identifier == probeID else { return nil }
        let item = NSCustomTouchBarItem(identifier: identifier)
        item.view = NSButton(title: "Native Touch Bar — tap me", target: self, action: #selector(confirmed))
        return item
    }

    @objc private func confirmed() {
        label.stringValue = "Physical button confirmed. Apple's foreground Touch Bar works. Close this window to return to the global AI Touch Bar."
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var panel: StatusPanel?
    private var foregroundProbe: NSWindow?
    private var globalClickMonitor: Any?
    private var localEventMonitor: Any?
    private let state: AppState
    private let touchBar = TouchBar()
    private var timer: Timer?
    private var quotaTimer: Timer?
    private var lastTouchBarPanelRequest = Date.distantPast
    private var pendingOutsideDismissal: DispatchWorkItem?

    init(demo: Bool) {
        state = AppState(demo: demo)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let button = status.button else { return }
        button.target = self
        button.action = #selector(statusClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel("Interactive AI Touchbar")
        // Build only on the first deliberate click. No panel appears on launch.
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.scheduleOutsideDismissal()
        }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53, self?.panel?.isKeyWindow == true {
                self?.hidePanel()
                return nil
            }
            return event
        }

        state.onChange = { [weak self] in self?.render() }
        state.onMascotChange = { [weak self] in self?.touchBar.refreshMascot() }
        touchBar.onOpen = { [weak self] selected in
            guard let self else { return }
            if let selected, let session = state.sessions.first(where: { $0.id == selected.id }),
               !state.demo, state.open(session) { return }
            showTouchBarPanel()
        }
        touchBar.onDashboard = { [weak self] in self?.toggleTouchBarDashboard() }
        touchBar.onDetail = { [weak self] _, _ in self?.showTouchBarPanel() }
        state.onShowTouchBar = { [weak self] in
            guard let self else { return false }
            foregroundProbe?.close()
            return touchBar.showDetails()
        }
        state.onTestTouchBar = { [weak self] in
            guard let self else { return false }
            foregroundProbe?.close()
            return touchBar.showTest()
        }
        touchBar.onTestConfirmed = { [weak self] route in
            self?.state.confirmTouchBarTest(route)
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
        let usageTimer = Timer(timeInterval: 5 * 60, repeats: true) { [weak self] _ in
            self?.state.refreshQuotas(manual: false)
        }
        RunLoop.main.add(usageTimer, forMode: .common)
        quotaTimer = usageTimer
        state.refreshQuotas(manual: false)
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        quotaTimer?.invalidate()
        _ = touchBar.setVisible(false)
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let localEventMonitor { NSEvent.removeMonitor(localEventMonitor) }
        hidePanel()
    }

    @objc private func statusClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            hidePanel()
            showStatusMenu(from: sender)
        } else if panel?.isVisible == true {
            hidePanel()
        } else {
            showPopover()
        }
    }

    private func showStatusMenu(from button: NSStatusBarButton) {
        state.refreshLoginStatus()
        state.refreshCodexMascots()
        let menu = NSMenu()
        menu.autoenablesItems = false

        @discardableResult
        func add(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            return item
        }

        add("Open Dashboard", #selector(openDashboard))
        menu.addItem(.separator())
        add("Show Touch Bar", #selector(showGlobalTouchBar))
        add("Hide Touch Bar", #selector(hideGlobalTouchBar)).isEnabled = state.showTouchBar
        let methods = NSMenu(title: "Touch Bar Presentation")
        methods.autoenablesItems = false
        for route in TouchBarRoute.allCases {
            let previous = UserDefaults.standard.string(forKey: "touchBarPreviousRoute") == route.rawValue
            let title = route.title + (previous && state.touchBarRoute != route ? " (previous)" : "")
            let item = methods.addItem(withTitle: title, action: #selector(selectPresentation(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = route.rawValue
            item.state = route == state.touchBarRoute ? .on : .off
        }
        let presentation = NSMenuItem(title: "Touch Bar Presentation", action: nil, keyEquivalent: "")
        presentation.submenu = methods
        menu.addItem(presentation)
        add("Check Physical Touch Bar…", #selector(showForegroundCheck))
        let mascots = NSMenu(title: "Codex mascot")
        mascots.autoenablesItems = false
        let effective = state.codexMascotChoice
        for choice in CodexMascotChoice.allCases {
            let available = state.availableCodexMascots.contains(choice)
            let item = mascots.addItem(withTitle: choice.title + (available ? "" : " (not installed)"),
                                       action: #selector(selectCodexMascot(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.rawValue
            item.state = effective == choice ? .on : .off
            item.isEnabled = available
        }
        let mascotMenu = NSMenuItem(title: "Codex mascot", action: nil, keyEquivalent: "")
        mascotMenu.submenu = mascots
        menu.addItem(mascotMenu)
        menu.addItem(.separator())
        add(state.demo ? "Exit Demo" : "Try Demo", #selector(toggleDemoFromMenu))
        let login = add("Launch at Login", #selector(toggleLoginFromMenu))
        login.state = state.loginStatus == .enabled || state.loginStatus == .requiresApproval ? .on : .off
        menu.addItem(.separator())
        add("Quit Interactive AI Touchbar", #selector(quitFromMenu), key: "q")

        // Let AppKit place and track the native menu. Do not assign a
        // permanent status-item menu, which would intercept the left click.
        let edge = button.isFlipped ? button.bounds.maxY : button.bounds.minY
        button.highlight(true)
        defer { button.highlight(false) }
        menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: edge), in: button)
    }

    @objc private func openDashboard() {
        state.modelSelectionID = nil
        state.detailSelection = nil
        showPopover()
    }
    @objc private func showGlobalTouchBar() { state.requestTouchBar() }
    @objc private func hideGlobalTouchBar() {
        if state.showTouchBar { state.toggleTouchBar() }
    }
    @objc private func selectPresentation(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let route = TouchBarRoute(rawValue: raw) else { return }
        state.setTouchBarRoute(route)
        state.requestTouchBar()
    }
    @objc private func selectCodexMascot(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let choice = CodexMascotChoice(rawValue: raw) else { return }
        state.selectCodexMascot(choice)
    }
    @objc private func toggleDemoFromMenu() { state.toggleDemo() }
    @objc private func toggleLoginFromMenu() { state.toggleLogin() }
    @objc private func quitFromMenu() { NSApp.terminate(nil) }

    @objc private func showForegroundCheck() {
        hidePanel()
        let window: NSWindow
        if let foregroundProbe {
            window = foregroundProbe
        } else {
            let frame = NSRect(x: 0, y: 0, width: 420, height: 140)
            let newWindow = NSWindow(contentRect: frame, styleMask: [.titled, .closable],
                                     backing: .buffered, defer: false)
            newWindow.title = "Physical Touch Bar Check"
            newWindow.isReleasedWhenClosed = false
            newWindow.delegate = self
            let probe = ForegroundTouchBarProbe(frame: frame)
            newWindow.contentView = probe
            newWindow.touchBar = probe.touchBar
            newWindow.center()
            foregroundProbe = newWindow
            window = newWindow
        }
        // The public first-responder check must not compete with our own
        // global modal or Control Strip item. The preference is unchanged.
        _ = touchBar.setVisible(false)
        // Temporarily behave like an ordinary foreground application, not
        // an LSUIElement accessory. Restore menu-bar-only behavior on close.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if let view = window.contentView { window.makeFirstResponder(view) }
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === foregroundProbe {
            foregroundProbe = nil
            NSApp.setActivationPolicy(.accessory)
            render()
        }
    }

    private func cancelOutsideDismissal() {
        pendingOutsideDismissal?.cancel()
        pendingOutsideDismissal = nil
    }

    private func scheduleOutsideDismissal() {
        guard panel?.isVisible == true, Date().timeIntervalSince(lastTouchBarPanelRequest) > 0.35 else { return }
        cancelOutsideDismissal()
        // A system-modal Touch Bar tap can also generate an outside mouse-down.
        // Give its native button action a chance to cancel this dismissal,
        // so a second logo tap does not close and then immediately reopen.
        let dismissal = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pendingOutsideDismissal = nil
            guard Date().timeIntervalSince(lastTouchBarPanelRequest) > 0.35 else { return }
            hidePanel()
        }
        pendingOutsideDismissal = dismissal
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: dismissal)
    }

    private func hidePanel() {
        cancelOutsideDismissal()
        panel?.orderOut(nil)
        state.modelSelectionID = nil
        state.detailSelection = nil
    }

    private func toggleTouchBarDashboard() {
        cancelOutsideDismissal()
        lastTouchBarPanelRequest = Date()
        if panel?.isVisible == true {
            hidePanel()
        } else {
            showTouchBarPanel()
        }
    }

    private func showTouchBarPanel(model: String? = nil, detail: TouchBarDetailSelection? = nil) {
        // Some system-modal Touch Bar actions are delivered alongside an
        // outside-click event. Open the anchored panel on the next main-loop
        // turn and avoid immediately dismissing it on that same event.
        cancelOutsideDismissal()
        lastTouchBarPanelRequest = Date()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            lastTouchBarPanelRequest = Date()
            state.detailSelection = detail
            state.modelSelectionID = model
            showPopover()
        }
    }

    private func showPopover() {
        cancelOutsideDismissal()
        guard panel?.isVisible != true, let button = status.button,
              let window = button.window else { return }
        // Convert the actual status-item button bounds (not a window-relative
        // point) into the coordinate system of the display containing it.
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) })
                ?? window.screen ?? NSScreen.main else { return }
        let frame = StatusPanelPlacement.frame(anchor: anchor, visibleFrame: screen.visibleFrame)
        state.checkConnections()
        state.refreshLoginStatus()
        state.refreshCodexMascots()
        let windowPanel: StatusPanel
        if let panel {
            windowPanel = panel
        } else {
            let newPanel = StatusPanel(contentRect: frame,
                                       styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
            newPanel.isReleasedWhenClosed = false
            newPanel.isFloatingPanel = true
            newPanel.hidesOnDeactivate = false
            newPanel.level = .popUpMenu
            newPanel.hasShadow = true
            newPanel.backgroundColor = .windowBackgroundColor
            newPanel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            let host = NSHostingController(rootView: SessionPanel(state: state))
            host.sizingOptions = []
            newPanel.contentViewController = host
            panel = newPanel
            windowPanel = newPanel
        }
        windowPanel.setFrame(frame, display: true)
        windowPanel.makeKeyAndOrderFront(nil)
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
            // Keep precious menu-bar space; full provider/model names are in the panel.
            button.title = logo == nil ? ["AI", stateSuffix].filter { !$0.isEmpty }.joined(separator: " ") : stateSuffix
            if state.attentionCount > 1 { button.title += String(state.attentionCount) }
        }
        let description = focus.map { "\($0.modelName), \($0.phaseLabel), \($0.title)" } ?? "No active AI sessions"
        button.toolTip = state.demo ? "Demo · " + description : description
        button.setAccessibilityValue(description)

        guard foregroundProbe == nil else { return }
        touchBar.route = state.touchBarRoute
        if state.showTouchBar {
            if touchBar.setVisible(true) {
                touchBar.update(session: focus, quotas: state.quotas,
                                quotaWarning: state.quotaWarning, attention: state.attentionCount, demo: state.demo,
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

struct TouchBarDetailSelection {
    let sessionID: String
    let kind: TouchBarDetail
}

final class AppState: ObservableObject {
    @Published private(set) var sessions: [Session] = []
    @Published private(set) var pin: String?
    @Published private(set) var demo: Bool
    @Published private(set) var showTouchBar = UserDefaults.standard.object(forKey: "showTouchBar") as? Bool
        ?? TouchBar.hardwareDetected
    @Published private(set) var touchBarMessage: String?
    @Published private(set) var touchBarRoute = AppState.initialTouchBarRoute()
    @Published private(set) var expandTouchBar = UserDefaults.standard.bool(forKey: "expandTouchBar")
    @Published private(set) var message: String?
    @Published private(set) var connections: [Harness: HookConfiguration] = [:]
    @Published private(set) var connectionError: String?
    @Published private(set) var checkingConnections = false
    @Published private(set) var configuring: Harness?
    @Published private(set) var verified: Set<Harness> = []
    @Published private(set) var verificationPending: [Harness: Date] = [:]
    @Published private(set) var lastEvents: [String: Date] = [:]
    @Published private(set) var quotas: [String: ProviderQuota] = [:]
    @Published private(set) var refreshingQuotas = false
    @Published private(set) var quotaMessage: String?
    @Published var modelSelectionID: String?
    @Published var detailSelection: TouchBarDetailSelection?
    @Published private(set) var quotaWarning = UserDefaults.standard.object(forKey: "quotaWarning") as? Int ?? 10
    @Published private(set) var loginStatus = SMAppService.mainApp.status
    @Published private(set) var codexMascotChoice = GPTPetSprite.effectiveChoice
    @Published private(set) var availableCodexMascots: Set<CodexMascotChoice> = []
    private var cachedLedger = SessionLedger()
    private var lastRevision: SessionStore.Revision?
    private var loadedLedger = false
    var onChange: (() -> Void)?
    var onMascotChange: (() -> Void)?
    var onShowTouchBar: (() -> Bool)?
    var onTestTouchBar: (() -> Bool)?
    private let store = SessionStore()
    private var demoScenario = DemoScenario.sonnet
    private var demoUpdated = Date()

    init(demo: Bool) {
        self.demo = demo
        pin = demo ? demoScenario.pinnedSession : Self.livePin()
        verified = Set(Harness.allCases.filter { UserDefaults.standard.bool(forKey: "verified-\($0.rawValue)") })
    }

    private static func initialTouchBarRoute() -> TouchBarRoute {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: "touchBarRoute")
        // Upgrade once to the requested full-width design. A user who
        // chooses another route afterward retains that choice on relaunch.
        if !defaults.bool(forKey: "touchBarV7PresentationMigrated") {
            if let saved { defaults.set(saved, forKey: "touchBarPreviousRoute") }
            defaults.set(true, forKey: "touchBarV7PresentationMigrated")
            defaults.set(TouchBarRoute.fullWidth.rawValue, forKey: "touchBarRoute")
            return .fullWidth
        }
        return TouchBarRoute(rawValue: saved ?? "") ?? .fullWidth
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
        let revision = store.revision()
        if !loadedLedger || revision != lastRevision {
            cachedLedger = store.load()
            lastRevision = revision
            loadedLedger = true
        }
        let ledger = cachedLedger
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
        let next = demo ? demoScenario.sessions(at: demoUpdated) : ledger.visible().filter {
            connections[$0.harness]?.state != .disconnected
        }
        let quotaMap: [String: ProviderQuota]
        if demo {
            let now = Date()
            quotaMap = [
                "codex": ProviderQuota(limits: [
                    UsageLimit(windowMinutes: 300, usedPercent: 24, resetsAt: now.addingTimeInterval(7200)),
                    UsageLimit(windowMinutes: 10080, usedPercent: 39, resetsAt: now.addingTimeInterval(259200))
                ], observedAt: now, source: .codexRollout),
                "claude": ProviderQuota(limits: [
                    UsageLimit(windowMinutes: 300, usedPercent: 53, resetsAt: now.addingTimeInterval(4800)),
                    UsageLimit(windowMinutes: 10080, usedPercent: 28, resetsAt: now.addingTimeInterval(172800))
                ], observedAt: now, source: .statusLine)
            ]
        } else {
            quotaMap = ledger.quotas.filter { key, _ in
                Harness(rawValue: key).map { connections[$0]?.state != .disconnected } ?? false
            }
        }
        // Demo values are held steady until switching into demo, not regenerated on every poll.
        let updateQuota = demo ? quotas.isEmpty || sessions != next : quotas != quotaMap
        guard sessions != next || updateQuota else { return }
        if sessions != next { sessions = next }
        if updateQuota { quotas = quotaMap }
        onChange?()
    }

    func setQuotaWarning(_ value: Int) {
        guard [5, 10, 20, 30].contains(value) else { return }
        quotaWarning = value
        UserDefaults.standard.set(value, forKey: "quotaWarning")
        onChange?()
    }

    func refreshLoginStatus() { loginStatus = SMAppService.mainApp.status }

    func refreshCodexMascots() {
        GPTPetSprite.retryMissingPacks()
        let available = Set(CodexMascotChoice.allCases.filter { GPTPetSprite.isAvailable($0) })
        if availableCodexMascots != available { availableCodexMascots = available }
        let effective = GPTPetSprite.effectiveChoice
        if codexMascotChoice != effective {
            codexMascotChoice = effective
            onMascotChange?()
        }
    }

    func selectCodexMascot(_ choice: CodexMascotChoice) {
        guard GPTPetSprite.isAvailable(choice) else { return }
        GPTPetSprite.selected = choice
        codexMascotChoice = choice
        onMascotChange?()
    }

    func toggleLogin() {
        do {
            if loginStatus == .enabled || loginStatus == .requiresApproval {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            refreshLoginStatus()
            if loginStatus == .requiresApproval {
                message = "Allow Interactive AI Touchbar in System Settings → General → Login Items."
            }
        } catch {
            refreshLoginStatus()
            message = "Launch at login: " + error.localizedDescription
        }
    }

    func refreshQuotas(manual: Bool = true) {
        guard !demo, !refreshingQuotas else { return }
        guard connections[.codex]?.state != .disconnected else {
            if manual { quotaMessage = "Connect Codex to scan local usage. Claude updates through its status line." }
            return
        }
        refreshingQuotas = true
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        let store = self.store
        DispatchQueue.global(qos: .utility).async {
            let result = Result { () -> ProviderQuota? in
                guard let quota = Hooks.recentCodexQuota(home: home) else { return nil }
                try store.observeQuota(quota, for: .codex)
                return quota
            }
            DispatchQueue.main.async {
                self.refreshingQuotas = false
                if manual && !self.demo {
                    switch result {
                    case .success(let quota):
                        self.quotaMessage = (quota == nil ? "No recent Codex quota record found." : "Checked local Codex usage.")
                            + " Claude updates through its status line."
                    case .failure(let error):
                        self.quotaMessage = "Could not refresh Codex usage: " + error.localizedDescription
                    }
                }
                self.refresh()
            }
        }
    }

    func acknowledge(_ session: Session) {
        guard !demo, session.phase == .done else { return }
        do {
            _ = try store.acknowledge(session)
            refresh()
        } catch { message = "Couldn’t acknowledge the session: " + error.localizedDescription }
    }

    func togglePin(_ session: Session) {
        pin = pin == session.id ? nil : session.id
        if !demo { UserDefaults.standard.set(pin, forKey: "pin") }
        onChange?()
    }

    func toggleDemo() {
        demo.toggle()
        quotas = [:]
        quotaMessage = nil
        demoScenario = .sonnet
        demoUpdated = Date()
        pin = demo ? demoScenario.pinnedSession : Self.livePin()
        message = nil
        refresh()
        if demo {
            if showTouchBar { requestTouchBar() }
        } else { checkConnections() }
    }

    func advanceDemo() {
        demoScenario = demoScenario.next
        demoUpdated = Date()
        pin = demoScenario.pinnedSession
        refresh()
    }

    func toggleTouchBar() {
        touchBarMessage = nil
        showTouchBar.toggle()
        UserDefaults.standard.set(showTouchBar, forKey: "showTouchBar")
        onChange?()
    }

    func setTouchBarRoute(_ route: TouchBarRoute) {
        guard touchBarRoute != route else { return }
        touchBarRoute = route
        UserDefaults.standard.set(route.rawValue, forKey: "touchBarRoute")
        touchBarMessage = nil
        onChange?()
    }

    private func enableTouchBarForRequest() {
        if !showTouchBar {
            showTouchBar = true
            UserDefaults.standard.set(true, forKey: "showTouchBar")
            onChange?()
        }
    }

    func requestTouchBar() {
        enableTouchBarForRequest()
        guard showTouchBar, onShowTouchBar?() == true else {
            touchBarMessage = "This presentation method is unavailable. Try another method in the gear menu."
            return
        }
        touchBarMessage = "AI bar requested via \(touchBarRoute.title). If it stays unchanged, use Test."
    }

    func testTouchBar() {
        enableTouchBarForRequest()
        guard showTouchBar, onTestTouchBar?() == true else {
            touchBarMessage = "This test method is unavailable. Choose another method in the gear menu."
            return
        }
        touchBarMessage = "Look for the physical AI Touch Bar test button. Tap it to confirm, or try another presentation method."
    }

    func confirmTouchBarTest(_ route: TouchBarRoute) {
        touchBarMessage = "Physical test confirmed via \(route.title). Tap Show to switch to the AI display."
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
            acknowledge(session)
            return true
        case .application(let bundleID):
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
               running.activate() {
                // Focusing a host is only best-effort, not proof of an exact tab.
                // Explicit checkmark button acknowledges if the user wants to.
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
    @State private var copiedModelCommand: String?

    var body: some View {
        GeometryReader { geometry in
            Group {
                if let id = state.modelSelectionID {
                    modelSelection(id)
                } else if let detail = state.detailSelection {
                    detailPanel(detail)
                } else {
                    dashboard(width: geometry.size.width)
                }
            }
            .padding(14)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .controlSize(.small)
        }
    }

    private func dashboard(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            ScrollView(.vertical) {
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
                    quotaPanel
                    if let message = state.message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(width: max(1, width - 36), alignment: .leading)
                .padding(.trailing, 8)
            }
            .frame(maxHeight: .infinity)
            .clipped()
            Divider()
            mascotPicker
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
                    Menu("Touch Bar presentation") {
                        ForEach(TouchBarRoute.allCases, id: \.self) { route in
                            Button((state.touchBarRoute == route ? "✓ " : "") + route.title) {
                                state.setTouchBarRoute(route)
                                state.requestTouchBar()
                            }
                        }
                    }
                    Toggle("Show during new activity",
                           isOn: Binding(get: { state.expandTouchBar }, set: { _ in state.toggleTouchBarExpansion() }))
                        .disabled(!state.showTouchBar)
                    Menu("Low quota warning") {
                        ForEach([5, 10, 20, 30], id: \.self) { amount in
                            Button("\(state.quotaWarning == amount ? "✓ " : "")\(amount)% left") { state.setQuotaWarning(amount) }
                        }
                    }
                    Toggle("Launch at login", isOn: Binding(
                        get: { state.loginStatus == .enabled || state.loginStatus == .requiresApproval },
                        set: { _ in state.toggleLogin() }))
                    if state.loginStatus == .requiresApproval {
                        Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
                    }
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
                Button("Test", action: state.testTouchBar)
                    .help("Show a native test button on the physical Touch Bar")
                Button("Show", action: state.requestTouchBar)
                    .help("Show AI sessions on the Touch Bar")
            }
            .controlSize(.regular)
            if let message = state.touchBarMessage {
                Text(message).font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var mascotPicker: some View {
        HStack {
            Text("GPT mascot").font(.callout)
            Spacer(minLength: 8)
            Menu {
                ForEach(CodexMascotChoice.allCases, id: \.self) { choice in
                    let available = state.availableCodexMascots.contains(choice)
                    Button((state.codexMascotChoice == choice ? "✓ " : "") + choice.title + (available ? "" : " (not installed)")) {
                        state.selectCodexMascot(choice)
                    }
                    .disabled(!available)
                }
                if state.availableCodexMascots.count < CodexMascotChoice.allCases.count {
                    Divider()
                    Button("Install missing mascots…") {
                        if let url = URL(string: "https://github.com/XiaokLin/InteractiveAITouchabar#codex-mascots") {
                            _ = NSWorkspace.shared.open(url)
                        }
                    }
                }
            } label: {
                Text(state.codexMascotChoice.title).lineLimit(1)
            }
            .fixedSize()
            .accessibilityLabel("Choose GPT mascot: " + state.codexMascotChoice.title)
        }
    }

    private func detailPanel(_ selection: TouchBarDetailSelection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("‹ Back") { state.detailSelection = nil }
                Spacer()
                Text(selection.kind.rawValue).font(.headline)
            }
            if let session = state.sessions.first(where: { $0.id == selection.sessionID }) {
                Text(session.title).font(.headline)
                Text(session.modelName).foregroundStyle(.secondary)
                ScrollView {
                    TimelineView(.periodic(from: .now, by: 2)) { timeline in
                        VStack(alignment: .leading, spacing: 12) {
                            switch selection.kind {
                            case .context:
                                let context = session.usage?.context
                                metric("Context window", value: context?.display ?? "Unavailable", detail: context?.remainingLabel)
                                if let remaining = context?.remaining, let capacity = context?.capacity, capacity > 0 {
                                    ProgressView(value: min(1, max(0, Double(remaining) / Double(capacity))))
                                        .tint(.cyan)
                                }
                                if let tokens = session.usage?.sessionTokens {
                                    metric("Reported session tokens", value: compactTokens(tokens))
                                }
                            case .limits:
                                quotaCard(session.harness, now: timeline.date)
                                Button("Refresh", action: { state.refreshQuotas() })
                                    .disabled(state.demo || state.refreshingQuotas)
                            case .time:
                                metric("Session time", value: compactDuration(session.elapsed(at: timeline.date)), detail: session.phaseLabel)
                                if let started = session.startedAt {
                                    metric("Started", value: started.formatted(date: .abbreviated, time: .shortened))
                                }
                                metric("Last report", value: session.updated.formatted(date: .abbreviated, time: .shortened))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                Text("The selected session is no longer available.").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private func modelSelection(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("‹ Back") { state.modelSelectionID = nil; copiedModelCommand = nil }
                Spacer()
                Text("Change model").font(.headline)
            }
            if let session = state.sessions.first(where: { $0.id == id }) {
                Text(session.title).font(.headline)
                Text("Current: " + session.modelName).foregroundStyle(.secondary)
                if state.demo {
                    Text("Demo only — real models are changed from connected sessions.").foregroundStyle(.secondary)
                } else {
                    Text("The agent's own picker shows the models available to your account. Changes appear here after the next reported model event.")
                        .fixedSize(horizontal: false, vertical: true)
                    if case .codexThread? = session.destination {
                        Text("Open the Codex thread, then choose a model in its composer.")
                            .fixedSize(horizontal: false, vertical: true)
                    } else if session.destination == .application("com.anthropic.claudefordesktop") {
                        Text("Open Claude Code and choose a model using its native picker.")
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("When the agent is ready, paste /model into the correct terminal session and press Return. Opening a terminal cannot identify an exact tab.")
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Copy /model command") { copyModelCommand("/model") }
                        if session.harness == .claude {
                            Text("Claude shortcuts (availability varies; may also change the default for future sessions).")
                                .font(.caption).foregroundStyle(.secondary)
                            HStack {
                                ForEach(["opus", "sonnet", "haiku"], id: \.self) { alias in
                                    Button("Copy " + alias.capitalized) {
                                        copyModelCommand("/model " + alias)
                                    }
                                }
                            }
                        } else {
                            Text("Codex shortcuts (available models depend on your account).").font(.caption).foregroundStyle(.secondary)
                            ForEach(["gpt-6.3-astra", "gpt-6.2-sol"], id: \.self) { model in
                                Button("Copy /model " + model) { copyModelCommand("/model " + model) }
                            }
                        }
                        if let command = copiedModelCommand {
                            Text("Copied: " + command).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button(session.destination?.label ?? "Host unavailable") { _ = state.open(session) }
                        .disabled(session.destination == nil)
                    if let message = state.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                }
            } else {
                Text("The selected session is no longer available.").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private func copyModelCommand(_ command: String) {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(command, forType: .string) { copiedModelCommand = command }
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
                Button {
                    state.detailSelection = nil
                    state.modelSelectionID = session.id
                } label: {
                    Text(session.modelName + " · " + session.harness.name + " ›")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Change model, " + session.modelName)
                Label(session.acknowledgedAt != nil ? "Seen · Done" : session.phaseLabel, systemImage: icon(for: session.phase))
                    .font(.caption2).foregroundStyle(session.acknowledgedAt != nil ? Color.secondary : session.phase.tint)
            }
            Spacer(minLength: 0)
            if let destination = session.destination {
                Button { state.open(session) } label: { Image(systemName: "arrow.up.right") }
                    .help(destination.label)
                    .accessibilityLabel(destination.label)
            }
            if session.phase == .done && session.acknowledgedAt == nil && !state.demo {
                Button { state.acknowledge(session) } label: { Image(systemName: "checkmark") }
                    .help("Mark completed session as seen")
                    .accessibilityLabel("Mark as seen")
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
            Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    VStack(alignment: .leading, spacing: 5) {
                        metric("Context window", value: context?.display ?? "Unavailable",
                               detail: context?.remainingLabel.map { $0.replacingOccurrences(of: " left", with: " tokens left") })
                        if let used = context?.used, let capacity = context?.capacity, capacity > 0 {
                            ProgressView(value: min(1, Double(used) / Double(capacity)))
                                .tint(.cyan)
                        }
                    }
                    metric("Session time", value: compactDuration(session.elapsed(at: timeline.date)),
                           detail: session.phaseLabel)
                }
            }
        }
    }

    private var quotaPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Provider limits").font(.headline)
                Spacer()
                if state.refreshingQuotas { ProgressView().controlSize(.small) }
                Button("Refresh", action: { state.refreshQuotas() }).disabled(state.demo || state.refreshingQuotas)
            }
            TimelineView(.periodic(from: .now, by: 5)) { timeline in
                VStack(alignment: .leading, spacing: 8) {
                    if let harness = state.focus?.harness {
                        quotaCard(harness, now: timeline.date)
                    } else {
                        Text("No active agent").foregroundStyle(.secondary)
                    }
                }
            }
            if let message = state.quotaMessage {
                Text(message).font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func quotaCard(_ harness: Harness, now: Date) -> some View {
        let quota = state.quotas[harness.rawValue]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(harness.name).font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if let quota {
                    Text(quota.freshness(at: now)).font(.caption2)
                        .foregroundStyle(quota.stale(at: now) ? Color.orange : Color.secondary)
                }
            }
            if let quota {
                let limits = quota.sortedLimits()
                ForEach(limits.indices, id: \.self) { index in
                    let limit = limits[index]
                    let expired = limit.resetsAt.map { $0 <= now } ?? false
                    let low = !expired && !quota.stale(at: now) && limit.remainingPercent <= state.quotaWarning
                    HStack(spacing: 6) {
                        Text(limit.label).font(.caption)
                        Spacer(minLength: 0)
                        Text(expired ? "Awaiting report" : limit.remaining)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(low ? Color.orange : Color.primary)
                        if low { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                    }
                    ProgressView(value: expired ? 0 : min(1, max(0, limit.usedPercent / 100)))
                        .tint(expired || quota.stale(at: now) ? Color.gray : low ? Color.orange : Color.cyan)
                        .accessibilityLabel(expired ? "Awaiting report" : limit.remaining)
                    Text(expired ? "Reset passed · waiting for a new report" : limit.resetDescription(at: now) ?? "Reset unavailable")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text(harness == .claude ? "Awaiting Claude status-line usage" : "No local quota report yet")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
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

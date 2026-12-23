import AppKit
import ObjectiveC.runtime
import QuartzCore
import IOKit

enum ModelLogo {
    private static let images: [String: NSImage] = {
        var logos: [String: NSImage] = [:]
        for name in ["openai", "claude"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Logos"),
                  let image = NSImage(contentsOf: url) else { continue }
            logos[name] = image
        }
        return logos
    }()

    static func image(for mark: ModelMark) -> NSImage? {
        mark.logo.flatMap { images[$0] }
    }

    static func menuImage(for mark: ModelMark) -> NSImage? {
        guard let copy = image(for: mark)?.copy() as? NSImage else { return nil }
        copy.size = NSSize(width: 15, height: 15)
        copy.isTemplate = true
        return copy
    }
}

// The global Touch Bar requires private AppKit/DFR APIs. The original bridge
// adapts touchbar-claude (see NOTICE). macOS may expose multiple selectors
// even when one route silently fails. Keep the routes independently testable.
private enum TouchBarBridge {
    private static let framework = dlopen(
        "/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

    private static let presence: (@convention(c) (CFString, Bool) -> Void)? = {
        guard let framework, let symbol = dlsym(framework, "DFRElementSetControlStripPresenceForIdentifier")
        else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (CFString, Bool) -> Void).self)
    }()

    private static let placementSelectors = [
        "presentSystemModalTouchBar:placement:systemTrayItemIdentifier:",
        "presentSystemModalFunctionBar:placement:systemTrayItemIdentifier:"
    ]
    private static let legacySelectors = [
        "presentSystemModalTouchBar:systemTrayItemIdentifier:",
        "presentSystemModalFunctionBar:systemTrayItemIdentifier:"
    ]

    static var hardwareDetected: Bool {
        // The HID product is also used on Apple silicon; older Intel Macs may
        // expose AppleEmbeddedDFR. An absent match is diagnostic, not a veto.
        if let matching = IOServiceMatching("IOHIDDevice") {
            let key = "Product" as CFString
            let value = "TouchBarUserDevice" as CFString
            CFDictionarySetValue(matching, Unmanaged.passUnretained(key).toOpaque(),
                                 Unmanaged.passUnretained(value).toOpaque())
            var iterator: io_iterator_t = 0
            if IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS {
                defer { IOObjectRelease(iterator) }
                let service = IOIteratorNext(iterator)
                if service != IO_OBJECT_NULL {
                    IOObjectRelease(service)
                    return true
                }
            }
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleEmbeddedDFR"))
        guard service != IO_OBJECT_NULL else { return false }
        IOObjectRelease(service)
        return true
    }

    static var traySupported: Bool {
        presence != nil && class_getClassMethod(NSTouchBarItem.self, NSSelectorFromString("addSystemTrayItem:")) != nil
    }

    static var supported: Bool {
        (placementSelectors + legacySelectors).contains {
            class_getClassMethod(NSTouchBar.self, NSSelectorFromString($0)) != nil
        }
    }

    static func diagnostics() -> String {
        let available = (placementSelectors + legacySelectors).filter {
            class_getClassMethod(NSTouchBar.self, NSSelectorFromString($0)) != nil
        }
        let osVersion: String = ProcessInfo.processInfo.operatingSystemVersionString
        let hardware: String = hardwareDetected ? "yes" : "not detected"
        let dfrStatus: String = presence != nil ? "available" : "unavailable"
        let traySelector = NSSelectorFromString("addSystemTrayItem:")
        let hasTrayMethod = class_getClassMethod(NSTouchBarItem.self, traySelector) != nil
        let trayStatus: String = hasTrayMethod ? "available" : "unavailable"
        let modalStatus: String = available.isEmpty ? "none" : available.joined(separator: ", ")
        var lines: [String] = []
        lines.append("macOS: \(osVersion)")
        lines.append("Touch Bar hardware match: \(hardware)")
        lines.append("DFR presence symbol: \(dfrStatus)")
        lines.append("Tray registration: \(trayStatus)")
        lines.append("Modal selectors: \(modalStatus)")
        lines.append("Note: API availability cannot confirm what is physically shown.")
        return lines.joined(separator: "\n")
    }

    static func register(_ item: NSTouchBarItem) -> Bool {
        let selector = NSSelectorFromString("addSystemTrayItem:")
        guard let method = class_getClassMethod(NSTouchBarItem.self, selector) else { return false }
        typealias Call = @convention(c) (AnyClass, Selector, NSTouchBarItem) -> Void
        unsafeBitCast(method_getImplementation(method), to: Call.self)(NSTouchBarItem.self, selector, item)
        return true
    }

    @discardableResult
    static func unregister(_ item: NSTouchBarItem) -> Bool {
        let selector = NSSelectorFromString("removeSystemTrayItem:")
        guard let method = class_getClassMethod(NSTouchBarItem.self, selector) else { return false }
        typealias Call = @convention(c) (AnyClass, Selector, NSTouchBarItem) -> Void
        unsafeBitCast(method_getImplementation(method), to: Call.self)(NSTouchBarItem.self, selector, item)
        return true
    }

    static func setPresence(_ identifier: NSTouchBarItem.Identifier, _ enabled: Bool) {
        presence?(identifier.rawValue as CFString, enabled)
    }

    // Direct requests deliberately pass a nil tray identifier and do not
    // depend on DFR tray registration. Legacy and placement tray requests
    // remain separately available for troubleshooting.
    @discardableResult
    static func present(_ bar: NSTouchBar, route: TouchBarRoute,
                        anchor: NSTouchBarItem.Identifier?) -> Bool {
        if route != .direct && anchor == nil { return false }
        let identifier: NSString? = route == .direct ? nil : anchor.map { $0.rawValue as NSString }
        if route == .direct || route == .legacyTray {
            for name in legacySelectors {
                let selector = NSSelectorFromString(name)
                guard let method = class_getClassMethod(NSTouchBar.self, selector) else { continue }
                typealias Call = @convention(c) (AnyClass, Selector, NSTouchBar, NSString?) -> Void
                unsafeBitCast(method_getImplementation(method), to: Call.self)(
                    NSTouchBar.self, selector, bar, identifier)
                return true
            }
        }
        if route != .legacyTray {
            for name in placementSelectors {
                let selector = NSSelectorFromString(name)
                guard let method = class_getClassMethod(NSTouchBar.self, selector) else { continue }
                typealias Call = @convention(c) (AnyClass, Selector, NSTouchBar, Int64, NSString?) -> Void
                // Placement 0 preserves system controls; 1 is an explicit
                // full-width option when the app-controls region is unavailable.
                let placement: Int64 = route == .fullWidth ? 1 : 0
                unsafeBitCast(method_getImplementation(method), to: Call.self)(
                    NSTouchBar.self, selector, bar, placement, identifier)
                return true
            }
        }
        return false
    }

    static func close(_ bar: NSTouchBar, dismiss: Bool) {
        for verb in (dismiss ? ["dismiss", "minimize"] : ["minimize"]) {
            for suffix in ["SystemModalTouchBar:", "SystemModalFunctionBar:"] {
                let selector = NSSelectorFromString(verb + suffix)
                guard let method = class_getClassMethod(NSTouchBar.self, selector) else { continue }
                typealias Call = @convention(c) (AnyClass, Selector, NSTouchBar) -> Void
                unsafeBitCast(method_getImplementation(method), to: Call.self)(NSTouchBar.self, selector, bar)
                return
            }
        }
    }
}

final class TouchBar: NSObject {
    var onOpen: ((Session?) -> Void)?
    var onModeChange: ((TouchBarMode) -> Void)?
    var onDashboard: (() -> Void)?
    var onModel: ((Session) -> Void)?
    var onTestConfirmed: ((TouchBarRoute) -> Void)?
    var route: TouchBarRoute = .placementTray
    private var testRoute: TouchBarRoute?
    private var requestedBar: NSTouchBar?
    private var requestedRoute: TouchBarRoute?
    private var pendingPresentation: DispatchWorkItem?
    static var hardwareDetected: Bool { TouchBarBridge.hardwareDetected }
    static func diagnostics() -> String { TouchBarBridge.diagnostics() }

    private let identifier = NSTouchBarItem.Identifier("com.interactiveaitouchabar.control-strip")
    private let detailsID = NSTouchBarItem.Identifier("com.interactiveaitouchabar.details")
    private let openID = NSTouchBarItem.Identifier("com.interactiveaitouchabar.open")
    private let modeID = NSTouchBarItem.Identifier("com.interactiveaitouchabar.mode")
    private lazy var modeButton = NSButton(title: "Mode", target: self, action: #selector(cycleMode))
    private var sleepObserver: NSObjectProtocol?
    private var screenSleeping = false
    private let mascot = TouchBarMascot()
    private var currentSession: Session?
    private lazy var trayButton: NSButton = {
        let button = NSButton(title: "AI", target: self, action: #selector(openFromTray))
        // A standard AppKit button with a concrete frame eliminates the
        // custom view and gesture recognizer from Control Strip registration.
        button.translatesAutoresizingMaskIntoConstraints = true
        button.frame = NSRect(x: 0, y: 0, width: 70, height: 30)
        button.imagePosition = .imageLeft
        return button
    }()
    private lazy var details = TouchBarDetails(mascot: mascot)
    private var item: NSCustomTouchBarItem?
    private var visible = false
    private var presentation = TouchBarPresentationPolicy()
    private var animationTimer: Timer?
    private var presenceTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private lazy var testBar: NSTouchBar = {
        let bar = NSTouchBar()
        let testID = NSTouchBarItem.Identifier("com.interactiveaitouchabar.physical-test")
        let item = NSCustomTouchBarItem(identifier: testID)
        // No custom drawing, session data, model logo or layout engine.
        let button = NSButton(title: "AI Touch Bar test — tap me", target: self, action: #selector(confirmTest))
        button.widthAnchor.constraint(equalToConstant: 240).isActive = true
        item.view = button
        bar.templateItems = [item]
        bar.defaultItemIdentifiers = [testID]
        return bar
    }()
    private lazy var expanded: NSTouchBar = {
        let bar = NSTouchBar()
        let detailsItem = NSCustomTouchBarItem(identifier: detailsID)
        detailsItem.view = details
        let openItem = NSCustomTouchBarItem(identifier: openID)
        openItem.view = NSButton(title: "Open", target: self, action: #selector(openSession))
        let modeItem = NSCustomTouchBarItem(identifier: modeID)
        modeItem.view = modeButton
        details.onOpen = { [weak self] session in self?.onOpen?(session) }
        details.onInspectionChanged = { [weak self] in self?.updateModeButton() }
        details.onDashboard = { [weak self] in self?.onDashboard?() }
        details.onModel = { [weak self] session in self?.onModel?(session) }
        bar.templateItems = [detailsItem, modeItem, openItem]
        bar.defaultItemIdentifiers = [detailsID, modeID, openID]
        bar.principalItemIdentifier = detailsID
        return bar
    }()

    func setVisible(_ enabled: Bool) -> Bool {
        guard enabled != visible else { return true }
        if enabled {
            guard TouchBarBridge.supported else { return false }
            if item == nil, TouchBarBridge.traySupported {
                let newItem = NSCustomTouchBarItem(identifier: identifier)
                newItem.view = trayButton
                if TouchBarBridge.register(newItem) { item = newItem }
            }
            visible = true
            presentation.enabled()
            refreshPresence()
            let timer = Timer(timeInterval: 1.0 / 24, repeats: true) { [weak self] _ in
                guard let self, !screenSleeping, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
                if details.showsMascot { details.needsDisplay = true }
            }
            RunLoop.main.add(timer, forMode: .common)
            animationTimer = timer
            let heartbeat = Timer(timeInterval: 45, repeats: true) { [weak self] _ in
                self?.refreshPresence()
            }
            RunLoop.main.add(heartbeat, forMode: .common)
            presenceTimer = heartbeat
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.screenSleeping = false
                self?.refreshPresence()
                self?.tick()
            }
            sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.screenSleeping = true }
        } else {
            visible = false
            presentation.disabled()
            cancelPendingPresentation()
            closeRequestedBar()
            testRoute = nil
            if item != nil { TouchBarBridge.setPresence(identifier, false) }
            if let item, TouchBarBridge.unregister(item) { self.item = nil }
            animationTimer?.invalidate()
            animationTimer = nil
            presenceTimer?.invalidate()
            presenceTimer = nil
            if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
            wakeObserver = nil
            if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
            sleepObserver = nil
            screenSleeping = false
        }
        return true
    }

    private func refreshPresence() {
        guard visible, item != nil else { return }
        TouchBarBridge.setPresence(identifier, true)
    }

    private func cancelPendingPresentation() {
        pendingPresentation?.cancel()
        pendingPresentation = nil
    }

    private func closeRequestedBar(dismiss: Bool = true) {
        if let requestedBar {
            TouchBarBridge.close(requestedBar, dismiss: dismiss)
            self.requestedBar = nil
            requestedRoute = nil
        }
    }

    private func request(_ bar: NSTouchBar) -> Bool {
        guard visible else { return false }
        cancelPendingPresentation()
        refreshPresence()
        presentation.didRequest()
        // Re-presenting the same bar is safe and allows recovery after the
        // system removes it without notification. Dismiss is for teardown;
        // minimizing preserves the registered tray anchor during normal use.
        if let requestedBar, requestedBar !== bar || requestedRoute != route {
            closeRequestedBar(dismiss: false)
        }
        let anchor = item == nil ? nil : identifier
        guard TouchBarBridge.present(bar, route: route, anchor: anchor) else { return false }
        requestedBar = bar
        requestedRoute = route
        refreshPresence()
        return true
    }

    // Explicit recovery never opens an unrelated on-screen panel, and does
    // not depend on an event from either agent.
    @discardableResult
    func showDetails() -> Bool {
        testRoute = nil
        return request(expanded)
    }

    @discardableResult
    func showTest() -> Bool {
        testRoute = nil
        guard request(testBar) else { return false }
        testRoute = route
        return true
    }

    @objc private func confirmTest() {
        guard let confirmedRoute = testRoute else { return }
        closeRequestedBar(dismiss: false)
        refreshPresence()
        testRoute = nil
        onTestConfirmed?(confirmedRoute)
    }

    func update(session: Session?, sessions: [Session], quotas: [String: ProviderQuota],
                mode: TouchBarMode, quotaWarning: Int, attention: Int, demo: Bool, expandOnActivity: Bool) {
        let activityChanged = mascot.update(session: session)
        currentSession = session
        let mark = session.map { ModelMark(session: $0) } ?? ModelMark(nil)
        let logo = ModelLogo.menuImage(for: mark)
        trayButton.image = logo
        var status = session?.phase.indicator ?? "·"
        if demo { status = "Demo" }
        else if session?.needsAttention == true && attention > 1 {
            status = "!" + String(min(attention, 9))
        }
        trayButton.title = logo == nil ? "AI " + status : status
        let label = session.map { "\($0.modelName), \($0.phaseLabel)" } ?? "No active AI sessions"
        let accessibilityLabel = demo ? "Demo, " + label : label
        trayButton.setAccessibilityLabel(accessibilityLabel)
        details.update(focus: session, sessions: sessions, quotas: quotas, mode: mode, quotaWarning: quotaWarning, demo: demo)
        updateModeButton()
        details.needsDisplay = true
        let phase = session.map { SessionMascot.motion(for: $0, at: Date()) }
        if testRoute == nil, pendingPresentation == nil,
           presentation.shouldPresent(activityChanged: activityChanged,
                                      active: phase == .working || phase == .waiting,
                                      autoExpand: expandOnActivity, demo: demo) {
            // The first app launch/update occurs before the run loop has
            // processed the tray registration. Give DFR time to attach.
            presentation.didRequest()
            let work = DispatchWorkItem { [weak self] in
                guard let self, visible, testRoute == nil else { return }
                pendingPresentation = nil
                _ = showDetails()
            }
            pendingPresentation = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }
    }

    func tick() {
        if mascot.update(session: currentSession) {
            details.needsDisplay = true
        }
        if visible, !screenSleeping { details.needsDisplay = true }
    }

    private func updateModeButton() {
        modeButton.title = details.inspectedID == nil ? (details.mode == .minimal ? "Full" : "Minimal") : "Back"
    }

    @objc private func cycleMode() {
        if details.inspectedID != nil {
            details.clearInspection()
        } else {
            onModeChange?(details.mode.next)
        }
    }

    @objc private func openFromTray() { _ = showDetails() }

    @objc private func openSession() {
        onOpen?(details.inspectedSession ?? currentSession)
    }
}

private final class TouchBarMascot {
    private var character: SessionMascot?
    private var sessionID: String?
    private var phase = Phase.ready
    private var phaseSince: Date?
    private var activity: AgentActivity?
    private var animationStart = CACurrentMediaTime()
    private var waveStart: Double?

    func react() { waveStart = CACurrentMediaTime() }

    @discardableResult
    func update(session: Session?) -> Bool {
        let character = session.flatMap(SessionMascot.init(session:))
        let phase = session.map { SessionMascot.motion(for: $0, at: Date()) } ?? .ready
        guard character != self.character || session?.id != sessionID || phase != self.phase
            || session?.phaseSince != phaseSince || session?.activity != activity else { return false }
        self.character = character
        sessionID = session?.id
        self.phase = phase
        phaseSince = session?.phaseSince
        activity = session?.activity
        animationStart = CACurrentMediaTime()
        waveStart = nil
        return true
    }

    func draw(in bounds: NSRect, compact: Bool) -> Bool {
        guard let character, let graphics = NSGraphicsContext.current?.cgContext else { return false }
        let mood: Mood
        switch phase {
        case .working:
            switch activity {
            case .thinking: mood = .thinking
            case .terminal: mood = .terminal
            case .reading: mood = .reading
            case .editing, .tool, nil: mood = .working
            }
        case .failed: mood = .error
        case .waiting: mood = .waiting
        case .done: mood = .done
        default: mood = .idle
        }
        let now = CACurrentMediaTime()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let elapsed = reduceMotion ? 0 : now - animationStart
        let waveElapsed = waveStart.map { now - $0 }
        let waving = (waveElapsed ?? .infinity) < 0.7
        if character == .codex, GPTPetSprite.enabled, let pet = GPTPetSprite.shared,
           pet.draw(mood: mood, elapsed: reduceMotion ? 0 : (waving ? (waveElapsed ?? 0) : elapsed), waving: waving, in: bounds) {
            return true
        }
        let scene = Scene(skin: character == .claude ? .claude : .codex,
                          mood: waving ? .done : mood, t: waving && !reduceMotion ? (waveElapsed ?? 0) : elapsed, title: "", subtitle: "")
        graphics.saveGState()
        graphics.translateBy(x: bounds.minX, y: bounds.maxY)
        graphics.scaleBy(x: 1, y: -1)
        Renderer.draw(graphics, bounds: NSRect(origin: .zero, size: bounds.size), scene: scene, compact: compact)
        graphics.restoreGState()
        return true
    }
}

// Transparent, separately accessible direct-touch regions over the shared drawing.
private final class BarActionRegion: NSView, NSGestureRecognizerDelegate {
    var onTap: (() -> Void)?
    var onHold: (() -> Void)?
    var onDoubleTap: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        let tap = NSClickGestureRecognizer(target: self, action: #selector(tapped))
        tap.allowedTouchTypes = .direct
        tap.delegate = self
        addGestureRecognizer(tap)
        let hold = NSPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.allowedTouchTypes = .direct
        hold.minimumPressDuration = 0.45
        addGestureRecognizer(hold)
    }

    required init?(coder: NSCoder) { nil }

    func enableDoubleTap() {
        let double = NSClickGestureRecognizer(target: self, action: #selector(doubleTapped))
        double.numberOfClicksRequired = 2
        double.allowedTouchTypes = .direct
        addGestureRecognizer(double)
    }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldRequireFailureOf otherGestureRecognizer: NSGestureRecognizer) -> Bool {
        if otherGestureRecognizer is NSPressGestureRecognizer { return true }
        return (otherGestureRecognizer as? NSClickGestureRecognizer)?.numberOfClicksRequired == 2
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onTap else { return false }
        onTap()
        return true
    }

    @objc private func tapped() { onTap?() }
    @objc private func doubleTapped() { onDoubleTap?() }
    @objc private func held(_ gesture: NSPressGestureRecognizer) {
        if gesture.state == .began { onHold?() }
    }
}

private func sessionColor(_ session: Session) -> NSColor {
    if session.acknowledgedAt != nil { return .lightGray }
    switch session.phase {
    case .waiting: return session.needsAttention ? .systemOrange : .lightGray
    case .working: return .systemCyan
    case .done: return .systemGreen
    case .failed: return .systemRed
    case .ready, .interrupted: return .lightGray
    }
}

private final class TouchBarDetails: NSView {
    private(set) var mode = TouchBarMode.activity
    private(set) var inspectedID: String?
    var inspectedSession: Session? { sessions.first { $0.id == inspectedID } }
    var showsMascot: Bool { focus != nil || inspectedSession != nil }
    var onOpen: ((Session) -> Void)?
    var onInspectionChanged: (() -> Void)?
    var onDashboard: (() -> Void)?
    var onModel: ((Session) -> Void)?
    private var focus: Session?
    private var sessions: [Session] = []
    private var quotas: [String: ProviderQuota] = [:]
    private var demo = false
    private var quotaWarning = 10
    private let mascot: TouchBarMascot
    private let inspectionMascot = TouchBarMascot()
    private let logoRegion = BarActionRegion(frame: .zero)
    private let mascotRegion = BarActionRegion(frame: .zero)
    private let modelRegion = BarActionRegion(frame: .zero)
    private let statsRegion = BarActionRegion(frame: .zero)

    init(mascot: TouchBarMascot) {
        self.mascot = mascot
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 30))
        widthAnchor.constraint(equalToConstant: 520).isActive = true
        for region in [logoRegion, mascotRegion, modelRegion, statsRegion] { addSubview(region) }
        logoRegion.onTap = { [weak self] in self?.toggleInspection() }
        logoRegion.onHold = { [weak self] in self?.onDashboard?() }
        mascotRegion.onTap = { [weak self] in
            guard let self, let session = selected else { return }
            activeMascot.react()
            needsDisplay = true
            onOpen?(session)
        }
        mascotRegion.onHold = { [weak self] in self?.toggleInspection() }
        mascotRegion.onDoubleTap = { [weak self] in
            guard let self else { return }
            activeMascot.react()
            needsDisplay = true
        }
        mascotRegion.enableDoubleTap()
        modelRegion.onTap = { [weak self] in
            guard let self, let session = selected else { return }
            onModel?(session)
        }
        modelRegion.onHold = modelRegion.onTap
        statsRegion.onTap = { [weak self] in self?.toggleInspection() }
        statsRegion.onHold = { [weak self] in self?.onDashboard?() }
        layoutRegions()
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: 520, height: 30) }
    private var selected: Session? { inspectedSession ?? focus }
    private var activeMascot: TouchBarMascot { inspectedSession == nil ? mascot : inspectionMascot }
    private var minimal: Bool { mode == .minimal && inspectedID == nil }

    func update(focus: Session?, sessions: [Session], quotas: [String: ProviderQuota], mode: TouchBarMode,
                quotaWarning: Int, demo: Bool) {
        let focusChanged = self.focus?.id != focus?.id
        let modeChanged = self.mode != mode || self.demo != demo
        self.focus = focus
        self.sessions = sessions
        self.quotas = quotas
        self.quotaWarning = quotaWarning
        self.demo = demo
        self.mode = mode
        if modeChanged || focusChanged || (inspectedID != nil && inspectedSession == nil) { inspectedID = nil }
        if let inspectedSession { inspectionMascot.update(session: inspectedSession) }
        layoutRegions()
    }

    func clearInspection() {
        inspectedID = nil
        layoutRegions()
        onInspectionChanged?()
    }

    private func toggleInspection() {
        if inspectedID != nil { clearInspection(); return }
        guard let focus else { return }
        inspectedID = focus.id
        inspectionMascot.update(session: focus)
        layoutRegions()
        onInspectionChanged?()
    }

    private func layoutRegions() {
        logoRegion.frame = NSRect(x: minimal ? 275 : 0, y: 0, width: 36, height: 30)
        mascotRegion.frame = NSRect(x: minimal ? 175 : 36, y: 0, width: minimal ? 100 : 58, height: 30)
        modelRegion.frame = NSRect(x: 96, y: 0, width: 166, height: 30)
        statsRegion.frame = NSRect(x: 265, y: 0, width: 255, height: 30)
        for region in [logoRegion, mascotRegion, modelRegion, statsRegion] { region.isHidden = selected == nil }
        modelRegion.isHidden = selected == nil || minimal
        statsRegion.isHidden = selected == nil || minimal
        logoRegion.setAccessibilityLabel("Agent details, " + (selected?.harness.name ?? "AI"))
        mascotRegion.setAccessibilityLabel("Mascot, open session")
        modelRegion.setAccessibilityLabel("Change model, " + (selected?.modelName ?? "Unknown"))
        statsRegion.setAccessibilityLabel("Context and plan usage")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let session = selected else {
            drawText("Waiting for Codex or Claude Code", at: NSRect(x: 8, y: 7, width: 500, height: 16), size: 12)
            return
        }
        let now = Date()
        if inspectedSession != nil { inspectionMascot.update(session: session) }
        let logoX: CGFloat = minimal ? 284 : 9
        let mark = ModelMark(session: session)
        ModelLogo.image(for: mark)?.draw(in: NSRect(x: logoX, y: 7, width: 17, height: 17))
        if session.needsAttention {
            drawText("!", at: NSRect(x: logoX + 17, y: 7, width: 9, height: 16), size: 10, color: .systemOrange, bold: true)
        }
        _ = activeMascot.draw(in: mascotRegion.frame, compact: true)
        if minimal {
            drawText(session.phaseLabel, at: NSRect(x: 315, y: 7, width: 170, height: 16), size: 11, color: sessionColor(session))
            return
        }
        // The four regions share a single focused session. Keep the model
        // identifier separate from the provider mark and from usage figures.
        column(x: 99, width: 160, title: session.modelName + " ›",
               detail: (demo ? "DEMO · " : "") + session.phaseLabel + " · " + compactDuration(session.elapsed(at: now)),
               detailColor: sessionColor(session))
        let context = session.usage?.context
        let contextValue = inspectedID == nil ? context?.remainingLabel : context?.display
        column(x: 267, width: 85, title: contextValue ?? "Context —", detail: "Context")
        let quota = quotas[session.harness.rawValue]
        let limits = Array((quota?.sortedLimits() ?? []).prefix(2))
        for index in 0..<2 {
            let x: CGFloat = 355 + CGFloat(index) * 81
            guard limits.indices.contains(index) else {
                column(x: x, width: 79, title: "—", detail: index == 0 ? "Plan usage" : "")
                continue
            }
            let limit = limits[index]
            let expired = limit.resetsAt.map { $0 <= now } ?? false
            let stale = quota?.stale(at: now) ?? true
            let color: NSColor = expired || stale ? .lightGray : limit.remainingPercent <= quotaWarning ? .systemRed
                : limit.remainingPercent <= 30 ? .systemOrange : .systemGreen
            let label = limit.label.replacingOccurrences(of: " limit", with: "")
            let amount = expired ? "—" : "\(limit.remainingPercent)%"
            let reset = expired ? "Refresh" : stale ? "Stale" : limit.resetsAt.map { compactDuration($0.timeIntervalSince(now)) } ?? "No reset"
            column(x: x, width: 79, title: label + " " + amount, detail: reset, titleColor: color)
        }
    }

    private func column(x: CGFloat, width: CGFloat, title: String, detail: String,
                        titleColor: NSColor = .white, detailColor: NSColor = .lightGray) {
        drawText(title, at: NSRect(x: x, y: 15, width: width, height: 13), size: 10, color: titleColor, bold: true)
        drawText(detail, at: NSRect(x: x, y: 2, width: width, height: 13), size: 9, color: detailColor)
    }
}

private func drawText(_ value: String, at rect: NSRect, size: CGFloat, color: NSColor = .white, bold: Bool = false) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    let text = NSAttributedString(string: value, attributes: [
        .foregroundColor: color, .font: NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular),
        .paragraphStyle: paragraph
    ])
    text.draw(in: rect)
}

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
        if route != .placementTray {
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
                // Placement 0 is the app-controls area.
                unsafeBitCast(method_getImplementation(method), to: Call.self)(
                    NSTouchBar.self, selector, bar, 0, identifier)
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
    var onTestConfirmed: ((TouchBarRoute) -> Void)?
    var route: TouchBarRoute = .direct
    private var testRoute: TouchBarRoute?
    private var requestedBar: NSTouchBar?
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
    private lazy var chip = TouchBarChip(mascot: mascot)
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
                chip.onTap = { [weak self] in _ = self?.showDetails() }
                chip.onHold = { [weak self] in guard let self else { return }; onOpen?(chip.session) }
                newItem.view = chip
                if TouchBarBridge.register(newItem) { item = newItem }
            }
            visible = true
            presentation.enabled()
            refreshPresence()
            let timer = Timer(timeInterval: 1.0 / 24, repeats: true) { [weak self] _ in
                guard let self, !screenSleeping, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
                // The Touch Bar host can vend views outside an ordinary
                // on-screen window; let AppKit skip invisible drawing itself.
                if mascot.animates, details.window?.isVisible != true { chip.needsDisplay = true }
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

    private func closeRequestedBar() {
        if let requestedBar {
            TouchBarBridge.close(requestedBar, dismiss: true)
            self.requestedBar = nil
        }
    }

    private func request(_ bar: NSTouchBar) -> Bool {
        guard visible else { return false }
        cancelPendingPresentation()
        refreshPresence()
        presentation.didRequest()
        // Dismiss an earlier presentation so a different route starts clean.
        closeRequestedBar()
        let anchor = item == nil ? nil : identifier
        guard TouchBarBridge.present(bar, route: route, anchor: anchor) else { return false }
        requestedBar = bar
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
        closeRequestedBar()
        testRoute = nil
        onTestConfirmed?(confirmedRoute)
    }

    func update(session: Session?, sessions: [Session], quotas: [String: ProviderQuota],
                mode: TouchBarMode, quotaWarning: Int, attention: Int, demo: Bool, expandOnActivity: Bool) {
        let activityChanged = mascot.update(session: session)
        chip.session = session
        chip.attention = attention
        chip.demo = demo
        chip.needsDisplay = true
        let label = session.map { "\($0.modelName), \($0.phaseLabel)" } ?? "No active AI sessions"
        let accessibilityLabel = demo ? "Demo, " + label : label
        chip.setAccessibilityLabel(accessibilityLabel)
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
        if mascot.update(session: chip.session) {
            chip.needsDisplay = true
            details.needsDisplay = true
        }
        if visible, !screenSleeping { details.needsDisplay = true }
    }

    private func updateModeButton() {
        modeButton.title = details.inspectedID == nil ? details.mode.title : "Back"
    }

    @objc private func cycleMode() {
        if details.inspectedID != nil {
            details.clearInspection()
        } else {
            onModeChange?(details.mode.next)
        }
    }

    @objc private func openSession() {
        onOpen?(details.inspectedSession ?? chip.session)
    }
}

private final class TouchBarMascot {
    private var character: SessionMascot?
    private var sessionID: String?
    private var phase = Phase.ready
    private var phaseSince: Date?
    private var activity: AgentActivity?
    private var animationStart = CACurrentMediaTime()

    var animates: Bool { character != nil }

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
        let elapsed = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : CACurrentMediaTime() - animationStart
        let scene = Scene(skin: character == .claude ? .claude : .codex,
                          mood: mood, t: elapsed, title: "", subtitle: "")
        graphics.saveGState()
        graphics.translateBy(x: bounds.minX, y: bounds.maxY)
        graphics.scaleBy(x: 1, y: -1)
        Renderer.draw(graphics, bounds: NSRect(origin: .zero, size: bounds.size), scene: scene, compact: compact)
        graphics.restoreGState()
        return true
    }
}

private final class TouchBarChip: NSView, NSGestureRecognizerDelegate {
    var session: Session?
    var attention = 0
    var demo = false
    var onTap: (() -> Void)?
    var onHold: (() -> Void)?
    private let mascot: TouchBarMascot

    init(mascot: TouchBarMascot) {
        self.mascot = mascot
        super.init(frame: NSRect(x: 0, y: 0, width: 64, height: 30))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        widthAnchor.constraint(equalToConstant: 64).isActive = true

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

    override var intrinsicContentSize: NSSize { NSSize(width: 64, height: 30) }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldRequireFailureOf otherGestureRecognizer: NSGestureRecognizer) -> Bool {
        otherGestureRecognizer is NSPressGestureRecognizer
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.15).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        let mark = session.map { ModelMark(session: $0) } ?? ModelMark(nil)
        let drewMascot = mascot.draw(in: NSRect(x: 2, y: 1, width: 43, height: 28), compact: true)
        if drewMascot {
            if let logo = ModelLogo.image(for: mark) {
                logo.draw(in: NSRect(x: 46, y: 12, width: 13, height: 13))
            }
            let tag = demo ? "Demo" : session?.needsAttention == true ? "!" + (attention > 1 ? String(min(attention, 9)) : "") : ""
            drawText(tag, at: NSRect(x: 44, y: 1, width: 18, height: 10), size: 7,
                     color: session?.needsAttention == true ? .systemOrange : .white, bold: true)
        } else {
            if let logo = ModelLogo.image(for: mark) {
                logo.draw(in: NSRect(x: 10, y: 5, width: 20, height: 20))
            } else {
                drawText(mark.shortName, at: NSRect(x: 5, y: 7, width: 27, height: 16), size: 12, bold: true)
            }
            let status = demo ? "Demo" : session?.phase.indicator ?? "·"
            drawText(status, at: NSRect(x: 34, y: 7, width: 29, height: 16), size: demo ? 9 : 12,
                     color: session?.needsAttention == true ? .systemOrange : .white, bold: true)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onTap?()
        return true
    }

    @objc private func tapped() { onTap?() }

    @objc private func held(_ gesture: NSPressGestureRecognizer) {
        if gesture.state == .began { onHold?() }
    }
}

// Direct-touch session chips have separate tap and hold actions. The same
// session rows are available in the menu for keyboard/accessibility fallback.
private final class BarSessionButton: NSView, NSGestureRecognizerDelegate {
    var session: Session? { didSet {
        setAccessibilityLabel(session.map { $0.title + ", " + $0.harness.name + ", " + $0.phaseLabel } ?? "Session")
        needsDisplay = true
    } }
    var primary = false
    var onOpen: ((Session) -> Void)?
    var onInspect: ((Session) -> Void)?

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

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldRequireFailureOf otherGestureRecognizer: NSGestureRecognizer) -> Bool {
        otherGestureRecognizer is NSPressGestureRecognizer
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let session else { return }
        let tint = sessionColor(session)
        tint.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        let mark = ModelMark(session: session)
        ModelLogo.image(for: mark)?.draw(in: NSRect(x: 5, y: 8, width: 14, height: 14))
        let status = session.acknowledgedAt == nil ? session.phase.indicator : "·"
        let label = primary ? session.phaseLabel : session.harness.name
        drawText(status + " " + label, at: NSRect(x: 23, y: 15, width: bounds.width - 26, height: 13),
                 size: 9, color: tint, bold: true)
        drawText(session.title, at: NSRect(x: 23, y: 3, width: bounds.width - 26, height: 12), size: 9)
    }

    override func accessibilityPerformPress() -> Bool {
        tapped()
        return session != nil
    }

    @objc private func tapped() { if let session { onOpen?(session) } }
    @objc private func held(_ gesture: NSPressGestureRecognizer) {
        if gesture.state == .began, let session { onInspect?(session) }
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
    var showsMascot: Bool { mode != .usage || inspectedID != nil }
    var primary = false
    var onOpen: ((Session) -> Void)?
    var onInspectionChanged: (() -> Void)?
    private var focus: Session?
    private var sessions: [Session] = []
    private var quotas: [String: ProviderQuota] = [:]
    private var demo = false
    private var page = 0
    private var quotaWarning = 10
    private let mascot: TouchBarMascot
    private let inspectionMascot = TouchBarMascot()
    private let buttons = (0..<3).map { _ in BarSessionButton(frame: .zero) }
    private lazy var more = NSButton(title: "›", target: self, action: #selector(nextPage))

    init(mascot: TouchBarMascot) {
        self.mascot = mascot
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 30))
        widthAnchor.constraint(equalToConstant: 520).isActive = true
        buttons[0].primary = true
        for button in buttons {
            button.onOpen = { [weak self] session in self?.onOpen?(session) }
            button.onInspect = { [weak self] session in self?.inspect(session) }
            addSubview(button)
        }
        more.setAccessibilityLabel("More sessions")
        addSubview(more)
        layoutButtons()
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: 520, height: 30) }

    func update(focus: Session?, sessions: [Session], quotas: [String: ProviderQuota], mode: TouchBarMode,
                quotaWarning: Int, demo: Bool) {
        let focusChanged = self.focus?.id != focus?.id
        let modeChanged = self.mode != mode || self.demo != demo
        self.focus = focus
        self.sessions = sessions.sorted(by: SessionLedger.ordered)
        self.quotas = quotas
        self.quotaWarning = quotaWarning
        self.demo = demo
        self.mode = mode
        if modeChanged || (focusChanged && focus?.needsAttention == true) || (inspectedID != nil && inspectedSession == nil) {
            inspectedID = nil
            page = 0
        }
        if focusChanged { page = 0 }
        if let inspectedSession { inspectionMascot.update(session: inspectedSession) }
        layoutButtons()
    }

    func clearInspection() {
        inspectedID = nil
        layoutButtons()
        onInspectionChanged?()
        needsDisplay = true
    }

    private func inspect(_ session: Session) {
        inspectedID = session.id
        inspectionMascot.update(session: session)
        layoutButtons()
        onInspectionChanged?()
        needsDisplay = true
    }

    private var others: [Session] { sessions.filter { $0.id != focus?.id } }
    private var pageCount: Int { max(1, (others.count + 1) / 2) }

    @objc private func nextPage() {
        page = (page + 1) % pageCount
        layoutButtons()
    }

    private func layoutButtons() {
        let activityVisible = mode == .activity && inspectedID == nil
        page = min(page, pageCount - 1)
        let otherPage = Array(others.dropFirst(page * 2).prefix(2))
        let displayed: [Session?] = [focus, otherPage.first, otherPage.dropFirst().first]
        let frames = [NSRect(x: 61, y: 1, width: 159, height: 28),
                      NSRect(x: 224, y: 1, width: 124, height: 28),
                      NSRect(x: 352, y: 1, width: 124, height: 28)]
        for i in buttons.indices {
            buttons[i].frame = frames[i]
            buttons[i].session = displayed[i]
            buttons[i].isHidden = !activityVisible || displayed[i] == nil
        }
        more.frame = NSRect(x: 480, y: 1, width: 40, height: 28)
        more.isHidden = !activityVisible || pageCount <= 1
        more.title = "\(page + 1)/\(pageCount)"
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if let inspectedSession {
            inspectionMascot.update(session: inspectedSession)
            drawInspection(inspectedSession)
            return
        }
        switch mode {
        case .activity:
            if let focus {
                _ = mascot.draw(in: NSRect(x: 0, y: 0, width: 59, height: 30), compact: false)
                if others.count < 2 {
                    let x: CGFloat = others.isEmpty ? 230 : 356
                    column(x: x, width: 519 - x,
                           title: focus.usage?.context?.remainingLabel ?? focus.modelName,
                           detail: focus.modelName + " · " + compactDuration(focus.elapsed(at: Date())))
                }
            } else {
                drawText("Waiting for Codex or Claude Code", at: NSRect(x: 8, y: 7, width: 500, height: 16), size: 12)
            }
        case .minimal:
            if let focus {
                _ = mascot.draw(in: NSRect(x: 170, y: 0, width: 100, height: 30), compact: false)
                ModelLogo.image(for: ModelMark(session: focus))?.draw(in: NSRect(x: 284, y: 7, width: 16, height: 16))
                if focus.needsAttention {
                    drawText("Needs you", at: NSRect(x: 305, y: 7, width: 100, height: 16), size: 11, color: .systemOrange)
                }
            } else {
                drawText("No active session", at: NSRect(x: 175, y: 7, width: 210, height: 16), size: 11)
            }
        case .usage:
            for (index, harness) in Harness.allCases.enumerated() {
                drawQuota(harness, x: CGFloat(index) * 260)
            }
        }
        if demo {
            drawText("DEMO", at: NSRect(x: 3, y: 1, width: 56, height: 10), size: 7, color: .systemYellow, bold: true)
        }
    }

    private func drawQuota(_ harness: Harness, x: CGFloat) {
        let now = Date()
        let quota = quotas[harness.rawValue]
        let mark = ModelMark(harness.rawValue)
        ModelLogo.image(for: mark)?.draw(in: NSRect(x: x + 3, y: 8, width: 14, height: 14))
        let name = harness == .claude ? "Claude" : "Codex"
        let stale = quota?.stale(at: now) == true
        let attention = focus?.harness == harness && focus?.needsAttention == true
        drawText(name + (attention ? " !" : stale ? " · stale" : ""), at: NSRect(x: x + 21, y: 16, width: 97, height: 12),
                 size: 9, color: stale || attention ? .systemOrange : .white, bold: true)
        guard let quota else {
            drawText("Awaiting report", at: NSRect(x: x + 21, y: 3, width: 225, height: 12), size: 10, color: .lightGray)
            return
        }
        let limits = Array(quota.sortedLimits().prefix(2))
        for (i, limit) in limits.enumerated() {
            let expired = limit.resetsAt.map { $0 <= now } ?? false
            let offset = x + 120 + CGFloat(i) * 69
            let title = limit.label.replacingOccurrences(of: " limit", with: "")
            drawText(title + " " + (expired ? "—" : String(limit.remainingPercent) + "%"),
                     at: NSRect(x: offset, y: 16, width: 68, height: 12), size: 9,
                     color: expired || stale ? .lightGray : limit.remainingPercent <= quotaWarning ? .systemOrange : .white, bold: true)
            drawText(expired ? "Refresh" : (limit.resetsAt.map { compactDuration($0.timeIntervalSince(now)) } ?? "No reset"),
                     at: NSRect(x: offset, y: 3, width: 68, height: 12), size: 9, color: .lightGray)
        }
        drawText(quota.freshness(at: now), at: NSRect(x: x + 21, y: 3, width: 97, height: 12), size: 8, color: .lightGray)
    }

    private func drawInspection(_ session: Session) {
        let now = Date()
        _ = inspectionMascot.draw(in: NSRect(x: 1, y: 0, width: 58, height: 30), compact: true)
        let context = session.usage?.context
        let quota = quotas[session.harness.rawValue]?.sortedLimits().first
        column(x: 61, width: 152, title: session.modelName, detail: session.phaseLabel + " · " + session.title)
        column(x: 215, width: 112, title: context?.remainingLabel ?? "Context", detail: context?.display ?? "Unavailable")
        let expired = quota?.resetsAt.map { $0 <= now } ?? false
        let freshness = quotas[session.harness.rawValue]?.stale(at: now) == true
        column(x: 330, width: 100, title: quota.map { $0.label + " " + (expired ? "—" : $0.remaining) } ?? "Plan limits",
               detail: expired ? "Awaiting refresh" : freshness ? "Stale report" : quota?.resetDescription(at: now) ?? "Unavailable")
        column(x: 432, width: 86, title: compactDuration(session.elapsed(at: now)), detail: session.needsAttention ? "Needs you" : "Session time")
    }

    private func column(x: CGFloat, width: CGFloat, title: String, detail: String) {
        drawText(title, at: NSRect(x: x, y: 15, width: width, height: 13), size: 10, bold: true)
        drawText(detail, at: NSRect(x: x, y: 2, width: width, height: 13), size: 9, color: .lightGray)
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

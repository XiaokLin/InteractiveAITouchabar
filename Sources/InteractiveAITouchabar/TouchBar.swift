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

    private static let closeBox: (@convention(c) (Bool) -> Void)? = {
        guard let framework, let symbol = dlsym(framework, "DFRSystemModalShowsCloseBoxWhenFrontMost")
        else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (Bool) -> Void).self)
    }()

    @discardableResult
    static func setCloseBoxVisible(_ show: Bool) -> Bool {
        guard let closeBox else { return false }
        closeBox(show)
        return true
    }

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
        lines.append("System close-box control: " + (closeBox != nil ? "available" : "not available"))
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
    var onDetail: ((Session, TouchBarDetail) -> Void)?
    var onDashboard: (() -> Void)?
    var onTestConfirmed: ((TouchBarRoute) -> Void)?
    var route: TouchBarRoute = .fullWidth
    private var testRoute: TouchBarRoute?
    private var closeBoxSuppressed = false
    private var requestedBar: NSTouchBar?
    private var requestedRoute: TouchBarRoute?
    private var pendingPresentation: DispatchWorkItem?
    static var hardwareDetected: Bool { TouchBarBridge.hardwareDetected }
    static func diagnostics() -> String { TouchBarBridge.diagnostics() }

    private let identifier = NSTouchBarItem.Identifier("com.interactiveaitouchabar.control-strip")
    private var sleepObserver: NSObjectProtocol?
    private var screenSleeping = false
    private let mascot = TouchBarMascot()
    private var currentSession: Session?
    private var pickerSessionID: String?
    private var pickerActions: [ObjectIdentifier: () -> Void] = [:]
    private var demoMode = false
    private lazy var trayButton: NSButton = {
        let button = NSButton(title: "AI", target: self, action: #selector(openFromTray))
        // A standard AppKit button with a concrete frame eliminates the
        // custom view and gesture recognizer from Control Strip registration.
        button.translatesAutoresizingMaskIntoConstraints = true
        button.frame = NSRect(x: 0, y: 0, width: 70, height: 30)
        button.imagePosition = .imageLeft
        return button
    }()
    private lazy var controls: TouchBarControls = {
        let controls = TouchBarControls(mascot: mascot)
        controls.onAction = { [weak self] tile in self?.handle(tile) }
        return controls
    }()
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
    private var expanded: NSTouchBar { controls.bar }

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
                guard requestedBar === expanded, testRoute == nil else { return }
                controls.redrawMascot()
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
            clearPicker()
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
        restoreCloseBox()
    }

    private func restoreCloseBox() {
        if closeBoxSuppressed {
            TouchBarBridge.setCloseBoxVisible(true)
            closeBoxSuppressed = false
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
        if bar === expanded || pickerSessionID != nil {
            if bar === expanded { controls.configure(route: route) }
            if !closeBoxSuppressed { closeBoxSuppressed = TouchBarBridge.setCloseBoxVisible(false) }
        } else {
            restoreCloseBox()
        }
        let anchor = item == nil ? nil : identifier
        guard TouchBarBridge.present(bar, route: route, anchor: anchor) else {
            restoreCloseBox()
            return false
        }
        requestedBar = bar
        requestedRoute = route
        refreshPresence()
        return true
    }

    // Explicit recovery never opens an unrelated on-screen panel, and does
    // not depend on an event from either agent.
    @discardableResult
    func showDetails() -> Bool {
        clearPicker()
        testRoute = nil
        return request(expanded)
    }

    @discardableResult
    func showTest() -> Bool {
        clearPicker()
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

    func update(session: Session?, quotas: [String: ProviderQuota],
                quotaWarning: Int, attention: Int, demo: Bool, expandOnActivity: Bool) {
        let activityChanged = mascot.update(session: session)
        currentSession = session
        let modeChanged = demoMode != demo
        demoMode = demo
        if let id = pickerSessionID, id != session?.id || requestedRoute != route || modeChanged {
            _ = showDetails()
        }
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
        controls.configure(route: route)
        controls.update(session: session, quotas: quotas, quotaWarning: quotaWarning, demo: demo)
        let phase = session.map { SessionMascot.motion(for: $0, at: Date()) }
        if testRoute == nil, pendingPresentation == nil, pickerSessionID == nil,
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
        let changed = mascot.update(session: currentSession)
        guard visible, !screenSleeping, requestedBar === expanded, testRoute == nil else { return }
        controls.refreshStats()
        if changed || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { controls.redrawMascot() }
    }

    func refreshMascot() {
        controls.redrawMascot()
    }

    @objc private func openFromTray() { _ = showDetails() }

    private func handle(_ tile: TouchBarTile) {
        // Target/action confirmation, deliberately contains no session content.
        NSLog("InteractiveAITouchabar: native Touch Bar press %@", tile.title)
        guard tile != .logo else { onDashboard?(); return }
        guard let session = currentSession else { onDashboard?(); return }
        switch tile {
        case .logo: onDashboard?()
        case .mascot:
            mascot.react()
            controls.redrawMascot()
            onOpen?(session)
        case .model: showModels(session)
        case .effort: showEfforts(session, model: ModelCatalog.current(for: session), effortOnly: true)
        case .context: onDetail?(session, .context)
        case .shortLimit, .longLimit: onDetail?(session, .limits)
        case .time: onDetail?(session, .time)
        }
    }

    // Separate native modal bars replace the main view while picking, so
    // model and effort buttons need no desktop panel or synthetic key events.
    private struct PickerButton {
        let title: String
        let width: CGFloat
        let action: (() -> Void)?
    }

    private func clearPicker() {
        pickerSessionID = nil
        pickerActions.removeAll()
    }

    @objc private func pickerPressed(_ sender: NSButton) {
        guard let id = pickerSessionID, id == currentSession?.id else {
            _ = showDetails()
            return
        }
        pickerActions[ObjectIdentifier(sender)]?()
    }

    private func pickerPage(_ session: Session, buttons: [PickerButton]) {
        guard session.id == currentSession?.id else { _ = showDetails(); return }
        pickerSessionID = session.id
        pickerActions.removeAll()
        let page = NSTouchBar()
        var items: [NSTouchBarItem] = []
        let back = PickerButton(title: "‹ Back", width: 62, action: { [weak self] in _ = self?.showDetails() })
        for (index, entry) in ([back] + buttons).enumerated() {
            let id = NSTouchBarItem.Identifier("com.interactiveaitouchabar.picker.\(index)")
            let item = NSCustomTouchBarItem(identifier: id)
            let button = NSButton(title: entry.title, target: self, action: #selector(pickerPressed(_:)))
            button.bezelStyle = .rounded
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.setAccessibilityLabel(entry.title)
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let constraint = button.widthAnchor.constraint(equalToConstant: entry.width)
            constraint.priority = .defaultHigh
            constraint.isActive = true
            if let action = entry.action { pickerActions[ObjectIdentifier(button)] = action }
            else { button.isEnabled = false }
            item.view = button
            items.append(item)
        }
        page.templateItems = Set(items)
        page.defaultItemIdentifiers = items.map(\.identifier)
        if !request(page) { clearPicker(); _ = showDetails() }
    }

    private func showModels(_ session: Session, page: Int = 0, options existing: [PickerModel]? = nil) {
        let options = existing ?? ModelCatalog.models(for: session)
        let perPage = route == .fullWidth ? 5 : 3
        let last = max(0, (options.count - 1) / perPage)
        let index = min(last, max(0, page))
        var buttons: [PickerButton] = options.dropFirst(index * perPage).prefix(perPage).map { model in
            let selected = ModelCatalog.sameModel(model.id, session.model) ? "✓ " : ""
            return PickerButton(title: selected + model.title, width: route == .fullWidth ? 132 : 105,
                                action: { [weak self] in self?.showEfforts(session, model: model, effortOnly: false) })
        }
        if index > 0 {
            buttons.insert(PickerButton(title: "‹ Models", width: 70, action: { [weak self] in
                self?.showModels(session, page: index - 1, options: options)
            }), at: 0)
        }
        if index < last {
            buttons.append(PickerButton(title: "More ›", width: 66, action: { [weak self] in
                self?.showModels(session, page: index + 1, options: options)
            }))
        } else {
            buttons.append(PickerButton(title: "Native picker", width: 100, action: { [weak self] in
                self?.copyNativePicker(session)
            }))
        }
        pickerPage(session, buttons: buttons)
    }

    private func showEfforts(_ session: Session, model: PickerModel, effortOnly: Bool, page: Int = 0) {
        let perPage = route == .fullWidth ? 6 : 4
        let efforts = model.efforts
        let last = max(0, (efforts.count - 1) / perPage)
        let index = min(last, max(0, page))
        let modelLabel = model.verifiedCatalog ? model.title : model.title + " · guide"
        var buttons = [PickerButton(title: modelLabel, width: route == .fullWidth ? 134 : 108, action: nil)]
        buttons += efforts.dropFirst(index * perPage).prefix(perPage).map { effort in
            let current = ModelCatalog.sameModel(model.id, session.model) && effort == session.effort
            return PickerButton(title: (current ? "✓ " : "") + effort.capitalized, width: 72, action: { [weak self] in
                self?.selectEffort(session, model: model, effort: effort, effortOnly: effortOnly)
            })
        }
        if index > 0 {
            buttons.append(PickerButton(title: "‹", width: 34, action: { [weak self] in
                self?.showEfforts(session, model: model, effortOnly: effortOnly, page: index - 1)
            }))
        }
        if index < last {
            buttons.append(PickerButton(title: "More ›", width: 64, action: { [weak self] in
                self?.showEfforts(session, model: model, effortOnly: effortOnly, page: index + 1)
            }))
        } else {
            buttons.append(PickerButton(title: "Native picker", width: 100, action: { [weak self] in
                self?.copyNativePicker(session, effortOnly: effortOnly)
            }))
        }
        if !effortOnly {
            if efforts.isEmpty && session.harness == .claude {
                buttons.append(PickerButton(title: "Copy model", width: 104, action: { [weak self] in
                    guard let self else { return }
                    let command = "/model " + model.id
                    let copied = copyCommand(command)
                    let message = demoMode ? "Demo: " + command : copied ? "Copied " + command + " — paste in agent" : "Clipboard unavailable"
                    pickerPage(session, buttons: [PickerButton(title: message, width: 300, action: nil)])
                }))
            }
            buttons.append(PickerButton(title: "Models", width: 68, action: { [weak self] in self?.showModels(session) }))
        }
        pickerPage(session, buttons: buttons)
    }

    private func copyCommand(_ command: String) -> Bool {
        if demoMode { return true }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(command, forType: .string)
    }

    private func copyNativePicker(_ session: Session, effortOnly: Bool = false) {
        let command = session.harness == .claude && effortOnly ? "/effort" : "/model"
        let copied = copyCommand(command)
        let message = demoMode ? "Demo: " + command : copied ? "Copied " + command + " — paste in agent" : "Clipboard unavailable"
        pickerPage(session, buttons: [PickerButton(title: message, width: 300, action: nil)])
    }

    private func selectEffort(_ session: Session, model: PickerModel, effort: String, effortOnly: Bool) {
        if session.harness == .codex {
            // Codex's native /model picker controls both fields; don't invent
            // an inline /effort command or inject a command into a live thread.
            let copied = copyCommand("/model")
            let message = demoMode ? "Demo: /model" : copied ? "Copied /model — select in agent" : "Clipboard unavailable"
            let summary = model.title + " · " + effort.capitalized
            pickerPage(session, buttons: [
                PickerButton(title: message, width: 252, action: nil),
                PickerButton(title: summary, width: 235, action: nil)
            ])
        } else if effortOnly {
            let command = "/effort " + effort
            let copied = copyCommand(command)
            let message = demoMode ? "Demo: " + command : copied ? "Copied " + command + " — paste in agent" : "Clipboard unavailable"
            pickerPage(session, buttons: [PickerButton(title: message, width: 300, action: nil)])
        } else {
            // Claude slash commands may update future defaults; copy them
            // separately so a multiline paste cannot submit both at once.
            let modelCommand = "/model " + model.id
            let effortCommand = "/effort " + effort
            let copied = copyCommand(modelCommand)
            let message = demoMode ? "Demo: " + modelCommand : copied ? "Copied " + modelCommand + " — paste first" : "Clipboard unavailable"
            pickerPage(session, buttons: [
                PickerButton(title: message, width: 276, action: nil),
                PickerButton(title: "Copy " + effortCommand, width: 190, action: { [weak self] in
                    guard let self else { return }
                    let ok = copyCommand(effortCommand)
                    let result = demoMode ? "Demo: " + effortCommand : ok ? "Copied " + effortCommand + " — paste next" : "Clipboard unavailable"
                    pickerPage(session, buttons: [PickerButton(title: result, width: 300, action: nil)])
                })
            ])
        }
    }

}

private final class TouchBarMascot {
    private var character: SessionMascot?
    private var sessionID: String?
    private var cue: MascotCue = .idle
    private var phaseSince: Date?
    private var animationStart = CACurrentMediaTime()
    private var waveStart: Double?

    func react() { waveStart = CACurrentMediaTime() }

    @discardableResult
    func update(session: Session?) -> Bool {
        let character = session.flatMap(SessionMascot.init(session:))
        let next = session.map { Self.scene(for: $0, at: Date()) } ?? .idle
        guard character != self.character || session?.id != sessionID || next != cue
            || session?.phaseSince != phaseSince else { return false }
        self.character = character
        sessionID = session?.id
        cue = next
        phaseSince = session?.phaseSince
        animationStart = CACurrentMediaTime()
        waveStart = nil
        return true
    }

    private static func scene(for session: Session, at now: Date) -> MascotCue {
        let phase = SessionMascot.motion(for: session, at: now)
        if (phase == .ready || (phase == .working && session.activity == .thinking)),
           let resumed = session.resumedAt, now.timeIntervalSince(resumed) < 5 { return .resume }
        if session.phase == .interrupted && now.timeIntervalSince(session.phaseSince) < 60 { return .paused }
        switch phase {
        case .working:
            switch session.activity {
            case .thinking: return .thinking
            case .terminal: return .terminal
            case .browser: return .browser
            case .reading: return .reading
            case .editing, .tool, nil: return .editing
            }
        case .failed: return .error
        case .waiting: return .waiting
        case .done: return .done
        default: return .idle
        }
    }

    func draw(in bounds: NSRect, compact: Bool) -> Bool {
        guard let character, let graphics = NSGraphicsContext.current?.cgContext else { return false }
        let now = CACurrentMediaTime()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let elapsed = reduceMotion ? 0 : now - animationStart
        let waveElapsed = waveStart.map { now - $0 }
        let waving = (waveElapsed ?? .infinity) < 0.9
        let sceneCue: MascotCue = waving ? .done : cue
        let t = reduceMotion ? 0 : (waving ? waveElapsed ?? 0 : elapsed)
        // In an active scene keep the pet and its prop together and centered.
        // During idle give the two GPT mascots the full lane to wander.
        let showProp = sceneCue.showsProp && bounds.width >= 68
        let groupWidth: CGFloat = character == .claude ? 84 : 56
        let petWidth: CGFloat = character == .claude ? 54 : 26
        let petBounds = showProp
            ? NSRect(x: bounds.midX - groupWidth / 2, y: bounds.minY, width: petWidth, height: bounds.height)
            : bounds
        if character == .codex {
            if let pet = GPTPetSprite.active {
                _ = pet.draw(cue: sceneCue, elapsed: t, waving: waving, in: petBounds, reduceMotion: reduceMotion)
            } else {
                PixelMascotScene.drawPet(in: petBounds, cue: sceneCue, elapsed: t, waving: waving,
                                         reduceMotion: reduceMotion, context: graphics)
            }
        } else {
            let mood: Mood
            switch sceneCue {
            case .idle, .resume, .paused: mood = .idle
            case .thinking: mood = .thinking
            case .browser, .reading: mood = .reading
            case .terminal: mood = .terminal
            case .editing: mood = .working
            case .waiting: mood = .waiting
            case .done: mood = .done
            case .error: mood = .error
            }
            let scene = Scene(skin: .claude, mood: mood, t: t, title: "", subtitle: "")
            let width = min(petBounds.width, 54)
            graphics.saveGState()
            graphics.translateBy(x: petBounds.midX - width / 2, y: petBounds.maxY)
            graphics.scaleBy(x: 1, y: -1)
            Renderer.draw(graphics, bounds: NSRect(x: 0, y: 0, width: width, height: petBounds.height), scene: scene, compact: compact)
            graphics.restoreGState()
        }
        if showProp {
            let prop = NSRect(x: petBounds.maxX + 3, y: bounds.minY, width: 24, height: bounds.height)
            PixelMascotScene.drawProp(sceneCue, in: prop, elapsed: t, context: graphics)
        }
        return true
    }
}

enum TouchBarDetail: String {
    case context = "Context window"
    case limits = "Provider limits"
    case time = "Session time"
}

private enum TouchBarTile: Int, CaseIterable, Hashable {
    case logo, mascot, model, effort, context, shortLimit, longLimit, time

    var title: String {
        switch self {
        case .logo: return "Dashboard"
        case .mascot: return "Return to session"
        case .model: return "Change model"
        case .effort: return "Change effort"
        case .context: return "Context window"
        case .shortLimit: return "Short plan limit"
        case .longLimit: return "Long plan limit"
        case .time: return "Session time"
        }
    }
    var id: NSTouchBarItem.Identifier {
        NSTouchBarItem.Identifier("com.interactiveaitouchabar.tile.\(rawValue)")
    }
    // Keep the overall width budget from v0.7.0, but allocate roughly
    // 38–40% of it to the pet lane (over a third even with item spacing).
    // The widths remain compressible when macOS reserves system space.
    func preferredWidth(fullWidth: Bool) -> CGFloat {
        switch self {
        case .logo: return fullWidth ? 52 : 36
        case .mascot: return fullWidth ? 384 : 224
        case .model: return fullWidth ? 154 : 100
        case .effort: return fullWidth ? 76 : 52
        case .context: return fullWidth ? 84 : 60
        case .shortLimit, .longLimit: return fullWidth ? 72 : 48
        case .time: return fullWidth ? 65 : 41
        }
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

// An ordinary native NSButton is the responder of every distinct bar item.
// Images decorate the buttons; no overlay views or gesture recognizers
// participate in hit testing. Targets remain retained for the bar lifetime.
private final class TouchBarControls: NSObject {
    var onAction: ((TouchBarTile) -> Void)?
    private let mascot: TouchBarMascot
    private var widths: [TouchBarTile: NSLayoutConstraint] = [:]
    private var buttons: [TouchBarTile: NSButton] = [:]
    private var signatures: [TouchBarTile: String] = [:]
    private var session: Session?
    private var quotas: [String: ProviderQuota] = [:]
    private var quotaWarning = 10
    private var demo = false
    private var fullWidth = true

    init(mascot: TouchBarMascot) {
        self.mascot = mascot
        super.init()
        for tile in TouchBarTile.allCases {
            let button = NSButton(title: "", target: self, action: #selector(pressed(_:)))
            button.tag = tile.rawValue
            button.setButtonType(.momentaryPushIn)
            button.bezelStyle = .rounded
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
            button.setAccessibilityLabel(tile.title)
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let width = button.widthAnchor.constraint(equalToConstant: tile.preferredWidth(fullWidth: true))
            width.priority = tile == .mascot ? NSLayoutConstraint.Priority(rawValue: 760) : .defaultHigh
            width.isActive = true
            widths[tile] = width
            buttons[tile] = button
        }
    }

    lazy var bar: NSTouchBar = {
        let bar = NSTouchBar()
        let items: [NSTouchBarItem] = TouchBarTile.allCases.compactMap { tile -> NSTouchBarItem? in
            guard let button = buttons[tile] else { return nil }
            let item = NSCustomTouchBarItem(identifier: tile.id)
            item.view = button
            return item
        }
        bar.templateItems = Set(items)
        bar.defaultItemIdentifiers = TouchBarTile.allCases.map(\.id)
        return bar
    }()

    func configure(route: TouchBarRoute) {
        let next = route == .fullWidth
        guard next != fullWidth else { return }
        fullWidth = next
        for tile in TouchBarTile.allCases {
            widths[tile]?.constant = tile.preferredWidth(fullWidth: next)
        }
        signatures.removeAll()
        refreshStats()
        redrawMascot()
    }

    func update(session: Session?, quotas: [String: ProviderQuota], quotaWarning: Int, demo: Bool) {
        let old = self.session
        self.session = session
        self.quotas = quotas
        self.quotaWarning = quotaWarning
        self.demo = demo
        refreshStats()
        if old?.id != session?.id || old?.phase != session?.phase || buttons[.mascot]?.image == nil {
            redrawMascot()
        }
    }

    // Model/usage data updates are independent of the animation clock.
    func refreshStats() {
        guard let session else {
            setLogo(nil)
            setText(.model, title: "No active agent", detail: "Codex / Claude")
            setText(.effort, title: "—", detail: "Effort")
            setText(.context, title: "—", detail: "Context")
            setText(.shortLimit, title: "—", detail: "Short limit")
            setText(.longLimit, title: "—", detail: "Long limit")
            setText(.time, title: "—", detail: "Session")
            return
        }
        let now = Date()
        setLogo(session)
        let detail = (demo ? "DEMO · " : "") + session.phaseLabel
        setText(.model, title: session.modelName + "  ⌄", detail: detail,
                detailColor: sessionColor(session), accessibility: "Change model, " + session.modelName + ", " + detail)
        setText(.effort, title: session.effort.map { $0.capitalized + " ⌄" } ?? "— ⌄",
                detail: "Effort", accessibility: "Change effort, " + (session.effort ?? "not reported"))
        let context = session.usage?.context
        var fraction: Double?
        if let remaining = context?.remaining, let capacity = context?.capacity, capacity > 0 {
            fraction = Double(remaining) / Double(capacity)
        } else if let remainingPercent = context?.remainingPercent {
            fraction = remainingPercent / 100
        }
        setText(.context, title: context?.remainingLabel ?? "Context —", detail: context?.display ?? "No report",
                color: .systemCyan, progress: fraction)
        let quota = quotas[session.harness.rawValue]
        let limits = quota?.sortedLimits() ?? []
        for (index, tile) in [TouchBarTile.shortLimit, .longLimit].enumerated() {
            guard limits.indices.contains(index) else {
                setText(tile, title: "—", detail: index == 0 ? "Short limit" : "Long limit")
                continue
            }
            let limit = limits[index]
            let expired = limit.resetsAt.map { $0 <= now } ?? false
            let stale = quota?.stale(at: now) ?? true
            let color: NSColor
            if expired || stale { color = .lightGray }
            else if limit.remainingPercent <= quotaWarning { color = .systemRed }
            else if limit.remainingPercent <= 30 { color = .systemOrange }
            else { color = .systemGreen }
            let label = limit.label.replacingOccurrences(of: " limit", with: "")
            let amount = expired ? "—" : "\(limit.remainingPercent)%"
            let reset: String
            if expired { reset = "Refresh" }
            else if stale { reset = "Stale" }
            else { reset = limit.resetsAt.map { "↻ " + compactDuration($0.timeIntervalSince(now)) } ?? "No reset" }
            let progress: Double? = expired || stale ? nil : Double(limit.remainingPercent) / 100
            setText(tile, title: label + " " + amount, detail: reset, color: color, progress: progress)
        }
        setText(.time, title: compactDuration(session.elapsed(at: now)), detail: fullWidth ? "Session time" : "Time")
    }

    func redrawMascot() {
        guard let button = buttons[.mascot] else { return }
        guard session != nil else {
            setText(.mascot, title: "AI", detail: "Idle")
            return
        }
        signatures.removeValue(forKey: .mascot)
        button.setAccessibilityLabel("Return to session, " + (session?.title ?? "AI"))
        let size = imageSize(.mascot)
        // Raster content is generated separately from the native responder.
        // The cached pet frames are reused and only the mascot button changes.
        let image = NSImage(size: size, flipped: false) { [weak self] bounds in
            guard let self else { return false }
            return mascot.draw(in: bounds, compact: true)
        }
        image.isTemplate = false
        button.image = image
    }

    private func imageSize(_ tile: TouchBarTile) -> NSSize {
        NSSize(width: max(20, tile.preferredWidth(fullWidth: fullWidth) - 12), height: 26)
    }

    private func setLogo(_ session: Session?) {
        guard let button = buttons[.logo] else { return }
        let key = (session?.harness.rawValue ?? "none") + (session?.needsAttention == true ? "!" : "")
        guard signatures[.logo] != key else { return }
        signatures[.logo] = key
        let logo = session.flatMap { ModelLogo.image(for: ModelMark(session: $0)) }
        let attention = session?.needsAttention == true
        let image = NSImage(size: imageSize(.logo), flipped: false) { rect in
            if let logo {
                let x = rect.midX - 10
                logo.draw(in: NSRect(x: x, y: 3, width: 20, height: 20))
            } else {
                drawTileText("AI", at: rect.insetBy(dx: 2, dy: 5), size: 12, bold: true)
            }
            if attention {
                NSColor.systemOrange.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.maxX - 6, y: 20, width: 5, height: 5)).fill()
            }
            return true
        }
        image.isTemplate = false
        button.image = image
        button.setAccessibilityLabel("Toggle dashboard, " + (session?.harness.name ?? "AI"))
    }

    private func setText(_ tile: TouchBarTile, title: String, detail: String, color: NSColor = .white,
                         detailColor: NSColor = .lightGray, progress: Double? = nil, accessibility: String? = nil) {
        guard let button = buttons[tile] else { return }
        let signature = [title, detail, color.description, detailColor.description, String(progress ?? -1)].joined(separator: "|")
        guard signatures[tile] != signature else { return }
        signatures[tile] = signature
        let size = imageSize(tile)
        // In a narrower system-reserved layout use slightly smaller usage
        // labels, not a smaller mascot lane.
        let isMetric = tile == .effort || tile == .context || tile == .shortLimit || tile == .longLimit || tile == .time
        let titleSize: CGFloat = !fullWidth && isMetric ? 10 : 12
        let detailSize: CGFloat = !fullWidth && isMetric ? 8 : 9
        let image = NSImage(size: size, flipped: false) { rect in
            let hasProgress = progress != nil
            let x: CGFloat = 3
            let width = rect.width - 2 * x
            drawTileText(title, at: NSRect(x: x, y: 12, width: width, height: 14),
                         size: titleSize, color: color, bold: true)
            drawTileText(detail, at: NSRect(x: x, y: hasProgress ? 3 : 0, width: width, height: 11),
                         size: detailSize, color: detailColor)
            if let progress {
                let track = NSRect(x: x, y: 0, width: width, height: 2)
                NSColor.white.withAlphaComponent(0.2).setFill()
                NSBezierPath(roundedRect: track, xRadius: 1, yRadius: 1).fill()
                let value = max(0, min(1, progress))
                if value > 0 {
                    color.setFill()
                    let fill = NSRect(x: x, y: 0, width: width * CGFloat(value), height: 2)
                    NSBezierPath(roundedRect: fill, xRadius: 1, yRadius: 1).fill()
                }
            }
            return true
        }
        image.isTemplate = false
        button.image = image
        button.setAccessibilityLabel(accessibility ?? tile.title + ", " + title + ", " + detail)
    }

    @objc private func pressed(_ sender: NSButton) {
        guard let tile = TouchBarTile(rawValue: sender.tag) else { return }
        onAction?(tile)
    }
}

private func drawTileText(_ value: String, at rect: NSRect, size: CGFloat, color: NSColor = .white, bold: Bool = false) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    paragraph.alignment = .center
    let text = NSAttributedString(string: value, attributes: [
        .foregroundColor: color, .font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular),
        .paragraphStyle: paragraph
    ])
    text.draw(in: rect)
}

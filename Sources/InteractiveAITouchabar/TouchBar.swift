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
// adapts touchbar-claude (see NOTICE). Prefer the placement-aware modal API,
// and fall back to the older selector where necessary.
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

    static var supported: Bool {
        presence != nil && class_getClassMethod(NSTouchBarItem.self, NSSelectorFromString("addSystemTrayItem:")) != nil
            && (placementSelectors + legacySelectors).contains {
                class_getClassMethod(NSTouchBar.self, NSSelectorFromString($0)) != nil
            }
    }

    static func diagnostics() -> String {
        let available = (placementSelectors + legacySelectors).filter {
            class_getClassMethod(NSTouchBar.self, NSSelectorFromString($0)) != nil
        }
        return [
            "macOS: " + ProcessInfo.processInfo.operatingSystemVersionString,
            "Touch Bar hardware match: " + (hardwareDetected ? "yes" : "not detected"),
            "DFR presence symbol: " + (presence != nil ? "available" : "unavailable"),
            "Tray registration: " + (class_getClassMethod(NSTouchBarItem.self, NSSelectorFromString("addSystemTrayItem:")) != nil ? "available" : "unavailable"),
            "Modal selectors: " + (available.isEmpty ? "none" : available.joined(separator: ", ")),
            "Note: API availability cannot confirm what is physically shown."
        ].joined(separator: "\n")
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

    @discardableResult
    static func present(_ bar: NSTouchBar, anchor: NSTouchBarItem.Identifier) -> Bool {
        for name in placementSelectors {
            let selector = NSSelectorFromString(name)
            guard let method = class_getClassMethod(NSTouchBar.self, selector) else { continue }
            typealias Call = @convention(c) (AnyClass, Selector, NSTouchBar, Int64, NSString) -> Void
            // Placement 0 occupies the app area, retaining system controls.
            unsafeBitCast(method_getImplementation(method), to: Call.self)(
                NSTouchBar.self, selector, bar, 0, anchor.rawValue as NSString)
            return true
        }
        for name in legacySelectors {
            let selector = NSSelectorFromString(name)
            guard let method = class_getClassMethod(NSTouchBar.self, selector) else { continue }
            typealias Call = @convention(c) (AnyClass, Selector, NSTouchBar, NSString) -> Void
            unsafeBitCast(method_getImplementation(method), to: Call.self)(
                NSTouchBar.self, selector, bar, anchor.rawValue as NSString)
            return true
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
    var onOpen: (() -> Void)?
    var onFallback: (() -> Void)?
    static var hardwareDetected: Bool { TouchBarBridge.hardwareDetected }
    static func diagnostics() -> String { TouchBarBridge.diagnostics() }

    private let identifier = NSTouchBarItem.Identifier("com.interactiveaitouchabar.control-strip")
    private let detailsID = NSTouchBarItem.Identifier("com.interactiveaitouchabar.details")
    private let openID = NSTouchBarItem.Identifier("com.interactiveaitouchabar.open")
    private let mascot = TouchBarMascot()
    private lazy var chip = TouchBarChip(mascot: mascot)
    private lazy var details = TouchBarDetails(mascot: mascot)
    private var item: NSCustomTouchBarItem?
    private var visible = false
    private var presentation = TouchBarPresentationPolicy()
    private var animationTimer: Timer?
    private var presenceTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private lazy var expanded: NSTouchBar = {
        let bar = NSTouchBar()
        let detailsItem = NSCustomTouchBarItem(identifier: detailsID)
        detailsItem.view = details
        let openItem = NSCustomTouchBarItem(identifier: openID)
        openItem.view = NSButton(title: "Open", target: self, action: #selector(openSession))
        bar.templateItems = [detailsItem, openItem]
        bar.defaultItemIdentifiers = [detailsID, openID]
        bar.principalItemIdentifier = detailsID
        return bar
    }()

    func setVisible(_ enabled: Bool) -> Bool {
        guard enabled != visible else { return true }
        if enabled {
            guard TouchBarBridge.supported else { return false }
            if item == nil {
                let newItem = NSCustomTouchBarItem(identifier: identifier)
                chip.onTap = { [weak self] in _ = self?.showDetails() }
                chip.onHold = { [weak self] in self?.openSession() }
                newItem.view = chip
                guard TouchBarBridge.register(newItem) else { return false }
                item = newItem
            }
            visible = true
            presentation.enabled()
            TouchBarBridge.setPresence(identifier, true)
            let timer = Timer(timeInterval: 1.0 / 24, repeats: true) { [weak self] _ in
                guard let self, mascot.animates, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
                chip.needsDisplay = true
                details.needsDisplay = true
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
            ) { [weak self] _ in self?.refreshPresence() }
        } else {
            visible = false
            presentation.disabled()
            TouchBarBridge.close(expanded, dismiss: true)
            TouchBarBridge.setPresence(identifier, false)
            if let item, TouchBarBridge.unregister(item) { self.item = nil }
            animationTimer?.invalidate()
            animationTimer = nil
            presenceTimer?.invalidate()
            presenceTimer = nil
            if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
            wakeObserver = nil
        }
        return true
    }

    private func refreshPresence() {
        guard visible else { return }
        TouchBarBridge.setPresence(identifier, true)
    }

    // Explicit recovery from the menu does not depend on a hidden tray button,
    // a hook event, or a change of mood.
    @discardableResult
    func showDetails(showFallback: Bool = true) -> Bool {
        guard visible else { return false }
        refreshPresence()
        presentation.didRequest()
        let requested = TouchBarBridge.present(expanded, anchor: identifier)
        if !requested && showFallback { onFallback?() }
        return requested
    }

    func update(session: Session?, attention: Int, demo: Bool, expandOnActivity: Bool) {
        let activityChanged = mascot.update(session: session)
        chip.session = session
        chip.attention = attention
        chip.demo = demo
        chip.needsDisplay = true
        let label = session.map { "\($0.modelName), \($0.phaseLabel)" } ?? "No active AI sessions"
        let accessibilityLabel = demo ? "Demo, " + label : label
        chip.setAccessibilityLabel(accessibilityLabel)
        details.session = session
        details.demo = demo
        details.setAccessibilityLabel(accessibilityLabel)
        details.needsDisplay = true
        let phase = session.map { SessionMascot.motion(for: $0, at: Date()) }
        if presentation.shouldPresent(activityChanged: activityChanged,
                                      active: phase == .working || phase == .waiting,
                                      autoExpand: expandOnActivity, demo: demo) {
            _ = showDetails(showFallback: false)
        }
    }

    func tick() {
        if mascot.update(session: chip.session) {
            chip.needsDisplay = true
            details.needsDisplay = true
        }
        if details.window != nil { details.needsDisplay = true }
    }

    @objc private func openSession() {
        // Keep the coding status visible while returning to its host app.
        onOpen?()
    }
}

private final class TouchBarMascot {
    private var character: SessionMascot?
    private var sessionID: String?
    private var phase = Phase.ready
    private var phaseSince: Date?
    private var animationStart = CACurrentMediaTime()

    var animates: Bool { character != nil }

    @discardableResult
    func update(session: Session?) -> Bool {
        let character = session.flatMap(SessionMascot.init(session:))
        let phase = session.map { SessionMascot.motion(for: $0, at: Date()) } ?? .ready
        guard character != self.character || session?.id != sessionID || phase != self.phase
            || session?.phaseSince != phaseSince else { return false }
        self.character = character
        sessionID = session?.id
        self.phase = phase
        phaseSince = session?.phaseSince
        animationStart = CACurrentMediaTime()
        return true
    }

    func draw(in bounds: NSRect, compact: Bool) -> Bool {
        guard let character, let graphics = NSGraphicsContext.current?.cgContext else { return false }
        let mood: Mood
        switch phase {
        case .working: mood = .working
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

private final class TouchBarDetails: NSView {
    var session: Session?
    var demo = false
    private let mascot: TouchBarMascot

    init(mascot: TouchBarMascot) {
        self.mascot = mascot
        super.init(frame: NSRect(x: 0, y: 0, width: 590, height: 30))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        widthAnchor.constraint(equalToConstant: 590).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 590, height: 30) }

    override func draw(_ dirtyRect: NSRect) {
        guard let session else {
            drawText("AI Touch Bar  ·  Waiting for Codex or Claude Code", at: NSRect(x: 8, y: 7, width: 570, height: 16), size: 12)
            return
        }
        let mark = ModelMark(session: session)
        let drewMascot = mascot.draw(in: NSRect(x: 1, y: 0, width: 58, height: 30), compact: true)
        if let logo = ModelLogo.image(for: mark) {
            logo.draw(in: drewMascot ? NSRect(x: 56, y: 8, width: 15, height: 15)
                       : NSRect(x: 24, y: 5, width: 20, height: 20))
        }
        let now = Date()
        let context = session.usage?.context
        let left = context?.remainingLabel
        let limits = session.usage?.activeLimits(at: now) ?? []
        // A reset belongs to its own window. Never show a combined quota with
        // the earliest reset of an unrelated window.
        let quota = limits.first
        if session.needsAttention {
            column(x: 76, width: 174, title: "Approval required", detail: session.harness.name)
            column(x: 252, width: 168, title: session.title, detail: session.modelName)
            column(x: 423, width: 162, title: session.destination?.label ?? "Open agent manually",
                   detail: "No action is approved here")
            return
        }
        column(x: 76, width: 121, title: session.modelName,
               detail: demo ? "Demo · " + session.phaseLabel : session.phaseLabel + " · " + session.title)
        column(x: 201, width: 137, title: left ?? "Context",
               detail: left == nil ? context?.display ?? "Unavailable" : (context?.display ?? "") + " context")
        column(x: 341, width: 131, title: quota.map { $0.label + " " + $0.remaining } ?? "Plan limits",
               detail: quota?.resetDescription(at: now) ?? (quota == nil ? "Unavailable" : "Reset unavailable"))
        let total = session.usage?.sessionTokens.map { compactTokens($0) + " cumulative" }
            ?? session.usage?.requestTokens.map { compactTokens($0) + " last request" }
        column(x: 478, width: 107, title: compactDuration(session.elapsed(at: now)) + " elapsed",
               detail: total ?? session.phaseLabel)
    }

    private func column(x: CGFloat, width: CGFloat, title: String, detail: String) {
        drawText(title, at: NSRect(x: x, y: 15, width: width, height: 13), size: 10, bold: true)
        drawText(detail, at: NSRect(x: x, y: 2, width: width, height: 13), size: 9,
                 color: NSColor.white.withAlphaComponent(0.64))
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

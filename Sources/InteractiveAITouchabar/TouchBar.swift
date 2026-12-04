import AppKit
import ObjectiveC.runtime

enum ModelLogo {
    private static let images: [String: NSImage] = {
        var logos: [String: NSImage] = [:]
        for name in ["openai", "claude", "deepseek", "gemini"] {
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

// The persistent Control Strip and expanded bar use the private API bridge
// from touchbar-claude. See NOTICE.
final class TouchBar: NSObject, NSTouchBarDelegate {
    var onOpen: (() -> Void)?
    var onFallback: (() -> Void)?
    private let identifier = NSTouchBarItem.Identifier("com.interactiveaitouchabar.control-strip")
    private let detailsID = NSTouchBarItem.Identifier("com.interactiveaitouchabar.details")
    private let openID = NSTouchBarItem.Identifier("com.interactiveaitouchabar.open")
    private let chip = TouchBarChip()
    private let details = TouchBarDetails()
    private var item: NSCustomTouchBarItem?
    private var visible = false
    private lazy var expanded: NSTouchBar = {
        let bar = NSTouchBar()
        bar.delegate = self
        bar.defaultItemIdentifiers = [detailsID, openID]
        bar.principalItemIdentifier = detailsID
        return bar
    }()

    private static let presence: (@convention(c) (CFString, Bool) -> Void)? = {
        let path = "/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation"
        guard let framework = dlopen(path, RTLD_LAZY),
              let symbol = dlsym(framework, "DFRElementSetControlStripPresenceForIdentifier") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (CFString, Bool) -> Void).self)
    }()

    func setVisible(_ enabled: Bool) -> Bool {
        guard enabled != visible else { return true }
        guard let presence = Self.presence else { return false }
        if enabled, item == nil {
            let selector = NSSelectorFromString("addSystemTrayItem:")
            guard let method = class_getClassMethod(NSTouchBarItem.self, selector) else { return false }
            let add = unsafeBitCast(method_getImplementation(method),
                                    to: (@convention(c) (AnyClass, Selector, NSTouchBarItem) -> Void).self)
            let newItem = NSCustomTouchBarItem(identifier: identifier)
            chip.onTap = { [weak self] in self?.showDetails() }
            chip.onHold = { [weak self] in self?.openSession() }
            newItem.view = chip
            add(NSTouchBarItem.self, selector, newItem)
            item = newItem
        }
        if !enabled { minimizeDetails() }
        presence(identifier.rawValue as CFString, enabled)
        visible = enabled
        return true
    }

    func update(session: Session?, attention: Int, demo: Bool) {
        chip.session = session
        chip.attention = attention
        chip.demo = demo
        chip.needsDisplay = true
        let label = session.map { "\($0.modelName), \($0.phase.label)" } ?? "No active AI sessions"
        let accessibilityLabel = demo ? "Demo, " + label : label
        chip.setAccessibilityLabel(accessibilityLabel)
        details.session = session
        details.demo = demo
        details.setAccessibilityLabel(accessibilityLabel)
        details.needsDisplay = true
    }

    func tick() {
        if details.window != nil { details.needsDisplay = true }
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let item = NSCustomTouchBarItem(identifier: id)
        switch id {
        case detailsID: item.view = details
        case openID: item.view = NSButton(title: "Open", target: self, action: #selector(openSession))
        default: return nil
        }
        return item
    }

    private func showDetails() {
        let selector = NSSelectorFromString("presentSystemModalTouchBar:systemTrayItemIdentifier:")
        guard let method = class_getClassMethod(NSTouchBar.self, selector) else {
            onFallback?()
            return
        }
        let show = unsafeBitCast(method_getImplementation(method),
                                 to: (@convention(c) (AnyClass, Selector, NSTouchBar, NSString) -> Void).self)
        show(NSTouchBar.self, selector, expanded, identifier.rawValue as NSString)
    }

    private func minimizeDetails() {
        let selector = NSSelectorFromString("minimizeSystemModalTouchBar:")
        guard let method = class_getClassMethod(NSTouchBar.self, selector) else { return }
        let minimize = unsafeBitCast(method_getImplementation(method),
                                     to: (@convention(c) (AnyClass, Selector, NSTouchBar) -> Void).self)
        minimize(NSTouchBar.self, selector, expanded)
    }

    @objc private func openSession() {
        minimizeDetails()
        onOpen?()
    }
}

private final class TouchBarChip: NSView, NSGestureRecognizerDelegate {
    var session: Session?
    var attention = 0
    var demo = false
    var onTap: (() -> Void)?
    var onHold: (() -> Void)?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 64, height: 30))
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

    override var intrinsicContentSize: NSSize { NSSize(width: 64, height: 30) }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldRequireFailureOf otherGestureRecognizer: NSGestureRecognizer) -> Bool {
        otherGestureRecognizer is NSPressGestureRecognizer
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.15).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        let mark = ModelMark(session?.model)
        if let logo = ModelLogo.image(for: mark) {
            logo.draw(in: NSRect(x: 10, y: 5, width: 20, height: 20))
        } else {
            drawText(mark.shortName, at: NSRect(x: 5, y: 7, width: 27, height: 16), size: 12, bold: true)
        }
        let phase = session?.phase.indicator ?? "·"
        let status = demo ? "Demo" : phase + (attention > 1 ? String(min(attention, 99)) : "")
        let statusColor = session?.phase == .waiting ? NSColor.systemOrange : .white
        drawText(status, at: NSRect(x: 34, y: 7, width: 29, height: 16), size: demo ? 9 : 12,
                 color: statusColor, bold: true)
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

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 590, height: 30))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 590, height: 30) }

    override func draw(_ dirtyRect: NSRect) {
        guard let session else {
            drawText("No active AI sessions", at: NSRect(x: 8, y: 7, width: 570, height: 16), size: 12)
            return
        }
        let mark = ModelMark(session.model)
        if let logo = ModelLogo.image(for: mark) {
            logo.draw(in: NSRect(x: 7, y: 5, width: 20, height: 20))
        }
        let now = Date()
        let context = session.usage?.context
        let left = context?.remainingLabel
        let limits = session.usage?.activeLimits(at: now) ?? []
        let quota = limits.map {
            $0.label.replacingOccurrences(of: " limit", with: "") + " \($0.remainingPercent)%"
        }
        let reset = limits.compactMap(\.resetsAt).min().map { "Left · resets in " + compactDuration($0.timeIntervalSince(now)) }
        column(x: 33, width: 145, title: session.modelName, detail: demo ? "Demo · " + session.harness.name : session.harness.name)
        column(x: 184, width: 151, title: left ?? "Context",
               detail: left == nil ? context?.display ?? "Unavailable" : (context?.display ?? "") + " context")
        column(x: 341, width: 131, title: quota.isEmpty ? "Plan limits" : quota.joined(separator: " · "),
               detail: reset ?? (quota.isEmpty ? "Unavailable" : "Remaining"))
        let total = session.usage?.sessionTokens.map { compactTokens($0) + " session tokens" }
            ?? session.usage?.requestTokens.map { compactTokens($0) + " last request" }
        column(x: 478, width: 107, title: compactDuration(session.elapsed(at: now)) + " elapsed",
               detail: total ?? session.phase.label)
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

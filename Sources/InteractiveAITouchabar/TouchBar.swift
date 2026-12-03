import AppKit
import ObjectiveC.runtime

// The persistent Control Strip registration follows touchbar-claude's private API bridge.
// See NOTICE for attribution and license.
final class TouchBar {
    var onTap: (() -> Void)?
    var onHold: (() -> Void)?
    private let identifier = NSTouchBarItem.Identifier("com.interactiveaitouchabar.control-strip")
    private let chip = TouchBarChip()
    private var item: NSCustomTouchBarItem?
    private var visible = false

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
            chip.onTap = { [weak self] in self?.onTap?() }
            chip.onHold = { [weak self] in self?.onHold?() }
            newItem.view = chip
            add(NSTouchBarItem.self, selector, newItem)
            item = newItem
        }
        presence(identifier.rawValue as CFString, enabled)
        visible = enabled
        return true
    }

    func update(session: Session?, attention: Int) {
        chip.title = ModelMark(session?.model).shortName + " " + (session?.phase.indicator ?? "·")
        if attention > 1 { chip.title += String(attention) }
        chip.setAccessibilityLabel(session.map { "\($0.modelName), \($0.phase.label)" } ?? "No active AI sessions")
    }
}

private final class TouchBarChip: NSView, NSGestureRecognizerDelegate {
    var title = "AI ·" { didSet { needsDisplay = true } }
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
        let text = NSAttributedString(string: title, attributes: [
            .foregroundColor: NSColor.white, .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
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

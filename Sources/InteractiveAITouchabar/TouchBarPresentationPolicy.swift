import Foundation
import CoreGraphics

// Keep geometry independent of AppKit so screen-edge placement is testable.
enum StatusPanelPlacement {
    static func frame(anchor: CGRect, visibleFrame: CGRect) -> CGRect {
        let margin: CGFloat = 6
        let width = max(1, min(390, visibleFrame.width - 2 * margin))
        let top = min(anchor.minY - 4, visibleFrame.maxY - margin)
        let availableHeight = max(1, top - visibleFrame.minY - margin)
        let height = min(560, availableHeight)
        let x = max(visibleFrame.minX + margin,
                    min(anchor.midX - width / 2, visibleFrame.maxX - margin - width))
        return CGRect(x: x, y: top - height, width: width, height: height)
    }
}

enum TouchBarRoute: String, CaseIterable {
    case direct, legacyTray, placementTray, fullWidth

    var title: String {
        switch self {
        case .direct: "Direct (no tray)"
        case .legacyTray: "Tray (legacy API)"
        case .placementTray: "Tray (placement API)"
        case .fullWidth: "Full width (hides Control Strip)"
        }
    }
}

// Pure presentation policy: registration alone is not presentation.
// The first update after enable must request the modal even when idle.
// Later updates respect the user's opt-in to expansion during activity.
struct TouchBarPresentationPolicy {
    private var isEnabled = false
    private var pendingInitial = false

    mutating func enabled() {
        isEnabled = true
        pendingInitial = true
    }

    mutating func disabled() {
        isEnabled = false
        pendingInitial = false
    }

    mutating func didRequest() {
        pendingInitial = false
    }

    func shouldPresent(activityChanged: Bool, active: Bool, autoExpand: Bool, demo: Bool) -> Bool {
        isEnabled && (pendingInitial || (!demo && activityChanged && active && autoExpand))
    }
}

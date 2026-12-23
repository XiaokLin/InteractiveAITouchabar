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

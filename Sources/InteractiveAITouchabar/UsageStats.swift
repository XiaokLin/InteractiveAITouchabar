import Foundation

struct ContextStats: Codable, Equatable {
    var used: Int?
    var capacity: Int?
    var remainingPercent: Double?
    var estimated: Bool? = nil

    var remainingLabel: String? {
        remaining.map { (estimated == true || used == nil ? "≈" : "") + compactTokens($0) + " left" }
    }

    var remaining: Int? {
        guard let capacity else { return nil }
        if let used { return max(0, capacity - used) }
        return remainingPercent.map { Int((Double(capacity) * $0 / 100).rounded(.down)) }
    }

    var display: String {
        let prefix = estimated == true ? "≈" : ""
        if let used, let capacity { return prefix + "\(compactTokens(used)) / \(compactTokens(capacity))" }
        if let capacity { return compactTokens(capacity) + " max" }
        if let used { return prefix + compactTokens(used) + " used" }
        if let remainingPercent { return "\(Int(remainingPercent.rounded()))% left" }
        return "Unavailable"
    }
}

struct UsageLimit: Codable, Equatable {
    var windowMinutes: Int
    var usedPercent: Double
    var resetsAt: Date?

    var label: String {
        if windowMinutes % 1440 == 0 { return "\(windowMinutes / 1440)d limit" }
        if windowMinutes % 60 == 0 { return "\(windowMinutes / 60)h limit" }
        return "\(windowMinutes)m limit"
    }

    var remainingPercent: Int { Int((100 - usedPercent).rounded()) }

    var remaining: String { "\(remainingPercent)% left" }

    func resetDescription(at now: Date) -> String? {
        guard let resetsAt, resetsAt > now else { return nil }
        return "Resets in " + compactDuration(resetsAt.timeIntervalSince(now))
    }
}

// Provider-wide last observation; never add or blend quotas from sessions.
// A local report is not proof of identity across separate signed-in accounts.
struct ProviderQuota: Codable, Equatable {
    enum Source: String, Codable { case statusLine, codexRollout }
    var limits: [UsageLimit]
    var observedAt: Date
    var source: Source

    func stale(at now: Date) -> Bool {
        now.timeIntervalSince(observedAt) > 15 * 60 || limits.contains { $0.resetsAt.map { $0 <= now } ?? false }
    }

    func sortedLimits() -> [UsageLimit] { limits.sorted { $0.windowMinutes < $1.windowMinutes } }

    func freshness(at now: Date) -> String {
        (stale(at: now) ? "Stale · " : "Updated ") + compactDuration(max(0, now.timeIntervalSince(observedAt))) + " ago"
    }
}

struct UsageStats: Codable, Equatable {
    var context: ContextStats?
    var sessionTokens: Int?
    var requestTokens: Int?
    var limits: [UsageLimit]?

    var isEmpty: Bool { context == nil && sessionTokens == nil && requestTokens == nil && limits == nil }

    func merging(_ update: UsageStats?, modelChanged: Bool) -> UsageStats {
        var context = modelChanged ? nil : self.context
        if let current = update?.context {
            context = ContextStats(
                used: current.used ?? context?.used,
                capacity: current.capacity ?? context?.capacity,
                remainingPercent: current.remainingPercent ?? context?.remainingPercent,
                estimated: current.used == nil ? context?.estimated : current.estimated
            )
        }
        return UsageStats(
            context: context,
            sessionTokens: update?.sessionTokens ?? sessionTokens,
            requestTokens: update?.requestTokens ?? (modelChanged ? nil : requestTokens),
            limits: update?.limits ?? (modelChanged ? nil : limits)
        )
    }

    func activeLimits(at now: Date) -> [UsageLimit] {
        (limits ?? []).filter { $0.resetsAt.map { $0 > now } ?? true }.sorted { $0.windowMinutes < $1.windowMinutes }
    }
}

func compactTokens(_ count: Int) -> String {
    count.formatted(.number.notation(.compactName))
}

func compactDuration(_ seconds: TimeInterval) -> String {
    let minutes = max(0, Int(seconds / 60))
    if minutes >= 1440 { return "\(minutes / 1440)d \(minutes % 1440 / 60)h" }
    if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
    if minutes > 0 { return "\(minutes)m" }
    return "\(max(0, Int(seconds)))s"
}

enum ReportedUsage {
    static func claude(_ fields: [String: Any]) -> UsageStats {
        let window = fields["context_window"] as? [String: Any] ?? [:]
        let usage = window["current_usage"] as? [String: Any] ?? [:]
        // Claude's current_usage contains three distinct input token buckets.
        let input = tokenCount(usage["input_tokens"]).map {
            $0 + (tokenCount(usage["cache_creation_input_tokens"]) ?? 0) +
            (tokenCount(usage["cache_read_input_tokens"]) ?? 0)
        }
        let capacity = tokenCount(window["context_window_size"]).flatMap { $0 > 0 ? $0 : nil }
        let remaining = percent(window["remaining_percentage"])
        let context = capacity != nil || input != nil || remaining != nil
            ? ContextStats(used: input, capacity: capacity, remainingPercent: remaining) : nil
        let lifetimeInput = tokenCount(window["total_input_tokens"])
        let lifetimeOutput = tokenCount(window["total_output_tokens"])
        let lifetime = lifetimeInput == nil && lifetimeOutput == nil ? nil : (lifetimeInput ?? 0) + (lifetimeOutput ?? 0)
        let rates = fields["rate_limits"] as? [String: Any] ?? [:]
        let limits = [usageLimit(rates["five_hour"], fallbackMinutes: 300, percentKey: "used_percentage"),
                      usageLimit(rates["seven_day"], fallbackMinutes: 10080, percentKey: "used_percentage")].compactMap { $0 }
        return UsageStats(context: context, sessionTokens: lifetime, limits: limits)
    }

    static func codex(_ payload: [String: Any]) -> UsageStats {
        let info = payload["info"] as? [String: Any] ?? [:]
        let last = info["last_token_usage"] as? [String: Any] ?? [:]
        let total = info["total_token_usage"] as? [String: Any] ?? [:]
        let used = tokenCount(last["total_tokens"])
        let capacity = tokenCount(info["model_context_window"]).flatMap { $0 > 0 ? $0 : nil }
        let context = used != nil || capacity != nil ? ContextStats(used: used, capacity: capacity) : nil
        let rates = payload["rate_limits"] as? [String: Any]
        let limits = rates.map { source in
            [usageLimit(source["primary"], percentKey: "used_percent"),
             usageLimit(source["secondary"], percentKey: "used_percent")].compactMap { $0 }
        }
        return UsageStats(context: context, sessionTokens: tokenCount(total["total_tokens"]),
                          requestTokens: used, limits: limits)
    }

    private static func usageLimit(_ value: Any?, fallbackMinutes: Int? = nil, percentKey: String) -> UsageLimit? {
        guard let fields = value as? [String: Any],
              let used = percent(fields[percentKey]),
              let minutes = tokenCount(fields["window_minutes"]) ?? fallbackMinutes, minutes > 0 else { return nil }
        let date = (fields["resets_at"] as? Double).flatMap { value in
            value.isFinite && (0...32_503_680_000).contains(value) && value > 0 ? Date(timeIntervalSince1970: value) : nil
        }
        return UsageLimit(windowMinutes: minutes, usedPercent: used, resetsAt: date)
    }

    private static func percent(_ value: Any?) -> Double? {
        guard let number = value as? Double, number.isFinite else { return nil }
        return min(100, max(0, number))
    }

    private static func tokenCount(_ value: Any?) -> Int? {
        guard let number = value as? Int, (0...1_000_000_000_000).contains(number) else { return nil }
        return number
    }
}

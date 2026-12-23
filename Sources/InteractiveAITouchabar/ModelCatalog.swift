import Foundation

struct PickerModel {
    let id: String
    let title: String
    let efforts: [String]
    let verifiedCatalog: Bool
}

// Read-only catalog from the installed Codex client; no auth.json, tokens,
// API calls, config rewrites or subprocesses. Catalog entries aren't entitlements.
enum ModelCatalog {
    static func effortToken(_ raw: Any?) -> String? {
        guard let raw = raw as? String else { return nil }
        let value = raw.lowercased()
        guard !value.isEmpty, value.utf8.count <= 24,
              value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return value
    }

    private static let codexFallback = ["low", "medium", "high", "xhigh"]
    private static let claudeFallback = ["low", "medium", "high", "xhigh", "max"]

    static func sameModel(_ first: String?, _ second: String?) -> Bool {
        guard let first, let second else { return false }
        return first.lowercased().split(separator: "/").last == second.lowercased().split(separator: "/").last
    }

    static func models(for session: Session) -> [PickerModel] {
        var options: [PickerModel]
        if session.harness == .claude {
            // Resolve moving version aliases inside the installed agent itself.
            // Actual availability/effort is determined by its /model picker.
            options = ["fable", "opus", "sonnet", "haiku"].map {
                PickerModel(id: $0, title: $0.capitalized,
                            efforts: claudeFallback, verifiedCatalog: false)
            }
        } else {
            options = codexModels()
            if options.isEmpty {
                // Familiar choices are a fallback, not a claim about account access.
                options = ["gpt-6.3-astra", "gpt-6.2-sol"].map {
                    PickerModel(id: $0, title: $0, efforts: codexFallback, verifiedCatalog: false)
                }
            }
        }
        if let current = session.model, !options.contains(where: { sameModel($0.id, current) }) {
            options.insert(PickerModel(id: current, title: current, efforts: session.harness == .codex ? codexFallback : claudeEfforts(for: current),
                                       verifiedCatalog: false), at: 0)
        }
        return Array(options.prefix(60))
    }

    static func current(for session: Session) -> PickerModel {
        let options = models(for: session)
        if let id = session.model, let match = options.first(where: { sameModel($0.id, id) }) { return match }
        return PickerModel(id: session.model ?? "current", title: session.modelName,
                           efforts: session.harness == .codex ? codexFallback : claudeFallback, verifiedCatalog: false)
    }

    private static func claudeEfforts(for model: String) -> [String] {
        let name = model.lowercased()
        if name.contains("opus-4-6") || name.contains("sonnet-4-6") {
            return ["low", "medium", "high", "max"]
        }
        if name.contains("haiku-4-5") { return [] }
        return claudeFallback
    }

    private static func codexModels() -> [PickerModel] {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        let file = home.appendingPathComponent("models_cache.json")
        guard let attrs = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              attrs.isRegularFile == true, let bytes = attrs.fileSize, bytes <= 4_000_000,
              let data = try? Data(contentsOf: file),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let records = root["models"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        var results: [PickerModel] = []
        for record in records.sorted(by: { ($0["priority"] as? Int ?? Int.max) < ($1["priority"] as? Int ?? Int.max) }) {
            guard let id = record["slug"] as? String, id.hasPrefix("gpt-"),
                  id.utf8.count <= 100, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "_") }),
                  (record["visibility"] as? String ?? "list") == "list",
                  seen.insert(id).inserted else { continue }
            let levels = record["supported_reasoning_levels"] as? [[String: Any]] ?? []
            var efforts = levels.compactMap { effortToken($0["effort"] ?? $0["reasoning_effort"]) }
            if efforts.isEmpty, let raw = record["supported_reasoning_levels"] as? [String] {
                efforts = raw.compactMap { effortToken($0) }
            }
            var unique = Set<String>()
            efforts = efforts.filter { unique.insert($0).inserted }
            let name = (record["display_name"] as? String).map { String($0.filter { !$0.isNewline }.prefix(36)) } ?? id
            results.append(PickerModel(id: id, title: name.isEmpty ? id : name,
                                       efforts: Array(efforts.prefix(24)), verifiedCatalog: true))
        }
        return results
    }
}

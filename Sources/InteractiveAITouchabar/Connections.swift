import Foundation

struct HookConfiguration: Decodable, Equatable {
    enum State: String, Decodable { case configured, disconnected, repair, error }

    let state: State
    var hooks: Int?
    var expected: Int?
    var statusline: String?
    var path: String?
    var error: String?
}

enum HookSetup {
    enum Operation: String { case install, uninstall, status }

    struct Failure: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
    }

    // This is the same installer used by the CLI. Status only reads settings;
    // writes run after the user explicitly confirms Connect/Repair/Disconnect.
    static func run(_ operation: Operation, harness: Harness? = nil,
                    statusLine: Bool = false) throws -> Data {
        guard let script = Bundle.main.url(forResource: "hooks", withExtension: "py") else {
            throw Failure(detail: "Setup helper unavailable. Build and open the app bundle with scripts/build-app.sh.")
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        task.arguments = ["python3", script.path, operation.rawValue, harness?.rawValue ?? "all",
                          "--app", Bundle.main.bundleURL.path] + (statusLine ? ["--claude-statusline"] : [])
        // GUI launches have a minimal PATH. Include common Python install locations.
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = [environment["PATH"] ?? "", "/opt/homebrew/bin", "/usr/local/bin",
                               "/usr/bin", "/bin"].filter { !$0.isEmpty }.joined(separator: ":")
        task.environment = environment
        let output = Pipe()
        task.standardOutput = output
        task.standardError = output
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(detail: message.isEmpty ? "Setup failed. Check Python 3 and the agent configuration." : String(message.prefix(800)))
        }
        return data
    }

    static func inspect() throws -> [Harness: HookConfiguration] {
        let data = try run(.status)
        let results = try JSONDecoder().decode([String: HookConfiguration].self, from: data)
        return Dictionary(uniqueKeysWithValues: results.compactMap { key, config in
            Harness(rawValue: key).map { ($0, config) }
        })
    }
}

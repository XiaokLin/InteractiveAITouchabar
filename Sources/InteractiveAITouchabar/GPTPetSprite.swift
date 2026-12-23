import AppKit
import ImageIO

// GPT娘: local v2 sprite pack from https://github.com/weit0529/gpt-pet.
// Frame order and timing follow that pack's MIT-licensed preview.html.
// Art is installed separately, never fetched by the running app.
final class GPTPetSprite {
    private struct Manifest: Decodable {
        let id: String
        let spriteVersionNumber: Int
        let spritesheetPath: String
    }

    private struct Animation {
        let row: Int
        let milliseconds: [Double]
    }

    private static let idle = Animation(row: 0, milliseconds: [1680, 660, 660, 840, 840, 1920])
    private static let wave = Animation(row: 3, milliseconds: [140, 140, 140, 280])
    private static let failed = Animation(row: 5, milliseconds: [140, 140, 140, 140, 140, 140, 140, 240])
    private static let waiting = Animation(row: 6, milliseconds: [150, 150, 150, 150, 150, 260])
    private static let working = Animation(row: 7, milliseconds: [120, 120, 120, 120, 120, 220])
    private static let done = Animation(row: 8, milliseconds: [150, 150, 150, 150, 150, 280])

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "useGPTPet") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "useGPTPet") }
    }
    static let shared: GPTPetSprite? = {
        let fm = FileManager.default
        let support = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/InteractiveAITouchabar/Pets/gpt-pet", isDirectory: true)
        let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        let codexPet = codexHome.appendingPathComponent("pets/gpt-pet", isDirectory: true)
        for directory in [support, codexPet] {
            if let pet = GPTPetSprite(directory: directory) { return pet }
        }
        return nil
    }()

    private let frames: [Int: [NSImage]]

    private init?(directory: URL) {
        let manifestURL = directory.appendingPathComponent("pet.json")
        let spriteURL = directory.appendingPathComponent("spritesheet.webp")
        guard let manifestSize = try? manifestURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              manifestSize <= 16_384,
              let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.id == "gpt-pet", manifest.spriteVersionNumber == 2,
              manifest.spritesheetPath == "spritesheet.webp",
              let spriteSize = try? spriteURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              spriteSize <= 10_000_000,
              let source = CGImageSourceCreateWithURL(spriteURL as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue == 1536,
              (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue == 2288,
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil),
              sheet.width == 1536, sheet.height == 2288 else { return nil }

        var result: [Int: [NSImage]] = [:]
        for animation in [Self.idle, Self.wave, Self.failed, Self.waiting, Self.working, Self.done] {
            var row: [NSImage] = []
            for column in animation.milliseconds.indices {
                // Same stable framing on every pose: upper body and laptop,
                // rather than shrinking a full-height character to 30 points.
                let rect = CGRect(x: CGFloat(column * 192 + 24), y: CGFloat(animation.row * 208 + 12), width: 144, height: 138)
                guard let frame = sheet.cropping(to: rect) else { return nil }
                row.append(NSImage(cgImage: frame, size: NSSize(width: 144, height: 138)))
            }
            result[animation.row] = row
        }
        frames = result
    }

    func draw(mood: Mood, elapsed: Double, waving: Bool, in bounds: NSRect) -> Bool {
        let animation: Animation
        if waving { animation = Self.wave }
        else {
            switch mood {
            case .idle: animation = Self.idle
            case .thinking, .working, .terminal, .reading: animation = Self.working
            case .waiting: animation = Self.waiting
            case .done: animation = Self.done
            case .error: animation = Self.failed
            }
        }
        guard let row = frames[animation.row], !row.isEmpty else { return false }
        let total = animation.milliseconds.reduce(0, +)
        var time = max(0, elapsed * 1000).truncatingRemainder(dividingBy: total)
        var index = 0
        while index < row.count - 1 && time >= animation.milliseconds[index] {
            time -= animation.milliseconds[index]
            index += 1
        }
        let image = row[index]
        let scale = min(bounds.width / image.size.width, max(1, bounds.height - 1) / image.size.height)
        let width = image.size.width * scale
        let height = image.size.height * scale
        let destination = NSRect(x: bounds.midX - width / 2, y: bounds.minY, width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: destination, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        return true
    }
}

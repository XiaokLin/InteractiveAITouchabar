import AppKit
import ImageIO

enum CodexMascotChoice: String, CaseIterable, Hashable {
    case longniang = "chatgpt-longniang"
    case gptPet = "gpt-pet"
    case original = "original"
    case naiwa = "naiwa"

    var title: String {
        switch self {
        case .longniang: return "ChatGPT Longniang"
        case .gptPet: return "GPT-chan"
        case .original: return "Original Codex mascot"
        case .naiwa: return "Naiwa (奶蛙)"
        }
    }
}

// Local Codex v2 pet packs and bundled MIT-licensed Naiwa. No runtime downloads.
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

    private let choice: CodexMascotChoice
    private let animations: [Int: Animation]
    private let frames: [Int: [NSImage]]

    static var selected: CodexMascotChoice {
        get { CodexMascotChoice(rawValue: UserDefaults.standard.string(forKey: "codexMascot") ?? "") ?? .longniang }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "codexMascot") }
    }
    private static var cached: [CodexMascotChoice: GPTPetSprite] = [:]
    private static var attempted: Set<CodexMascotChoice> = []

    static func pack(_ choice: CodexMascotChoice) -> GPTPetSprite? {
        guard choice != .original else { return nil }
        if attempted.contains(choice) { return cached[choice] }
        attempted.insert(choice)
        if choice == .naiwa {
            if let url = Bundle.main.url(forResource: "naiwa", withExtension: "png", subdirectory: "Pets"),
               let pet = GPTPetSprite(naiwaURL: url) {
                cached[choice] = pet
                return pet
            }
            return nil
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let support = home.appendingPathComponent("Library/Application Support/InteractiveAITouchabar/Pets", isDirectory: true)
        let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".codex", isDirectory: true)
        let codexPets = codexHome.appendingPathComponent("pets", isDirectory: true)
        for root in [support, codexPets] {
            if let pet = GPTPetSprite(directory: root.appendingPathComponent(choice.rawValue, isDirectory: true), choice: choice) {
                cached[choice] = pet
                return pet
            }
        }
        return nil
    }

    // Retry only missing packs when a menu opens, so previously installed
    // assets are reused and newly installed local assets need no restart.
    static func retryMissingPacks() {
        attempted = Set(cached.keys)
    }

    static func isAvailable(_ choice: CodexMascotChoice) -> Bool {
        choice == .original || pack(choice) != nil
    }
    static var effectiveChoice: CodexMascotChoice {
        if isAvailable(selected) { return selected }
        for fallback in [CodexMascotChoice.longniang, .gptPet, .naiwa, .original] {
            if isAvailable(fallback) { return fallback }
        }
        return .original
    }
    static var active: GPTPetSprite? { pack(effectiveChoice) }

    private static func animationTable(for choice: CodexMascotChoice) -> [Animation] {
        let idle: [Double] = choice == .longniang
            ? [1200, 210, 210, 210, 210, 210, 850]
            : [1680, 660, 660, 840, 840, 1920]
        return [
            Animation(row: 0, milliseconds: idle),
            Animation(row: 1, milliseconds: [120, 120, 120, 120, 120, 120, 120, 220]),
            Animation(row: 2, milliseconds: [120, 120, 120, 120, 120, 120, 120, 220]),
            Animation(row: 3, milliseconds: [140, 140, 140, 280]),
            Animation(row: 4, milliseconds: [140, 140, 140, 140, 280]),
            Animation(row: 5, milliseconds: [140, 140, 140, 140, 140, 140, 140, 240]),
            Animation(row: 6, milliseconds: [150, 150, 150, 150, 150, 260]),
            Animation(row: 7, milliseconds: [120, 120, 120, 120, 120, 220]),
            Animation(row: 8, milliseconds: [150, 150, 150, 150, 150, 280])
        ]
    }

    private init?(directory: URL, choice: CodexMascotChoice) {
        let manifestURL = directory.appendingPathComponent("pet.json")
        let spriteURL = directory.appendingPathComponent("spritesheet.webp")
        guard let manifestSize = try? manifestURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              manifestSize <= 16_384,
              let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.id == choice.rawValue, manifest.spriteVersionNumber == 2,
              manifest.spritesheetPath == "spritesheet.webp",
              let spriteSize = try? spriteURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              spriteSize <= 10_000_000,
              let source = CGImageSourceCreateWithURL(spriteURL as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue == 1536,
              (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue == 2288,
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil),
              sheet.width == 1536, sheet.height == 2288 else { return nil }
        let table = Self.animationTable(for: choice)
        var result: [Int: [NSImage]] = [:]
        for animation in table {
            var row: [NSImage] = []
            for column in animation.milliseconds.indices {
                // Full-body walking sprites; a stable closer crop for other
                // poses keeps faces and the working phone legible at 30pt.
                let walk = animation.row == 1 || animation.row == 2 || (choice == .longniang && (animation.row == 0 || animation.row == 4))
                let crop: CGRect
                if walk {
                    crop = CGRect(x: 0, y: 0, width: 192, height: 208)
                } else if choice == .longniang {
                    crop = CGRect(x: 8, y: 0, width: 176, height: 158)
                } else {
                    crop = CGRect(x: 24, y: 12, width: 144, height: 138)
                }
                let rect = crop.offsetBy(dx: CGFloat(column * 192), dy: CGFloat(animation.row * 208))
                guard let frame = sheet.cropping(to: rect) else { return nil }
                row.append(NSImage(cgImage: frame, size: crop.size))
            }
            result[animation.row] = row
        }
        self.choice = choice
        animations = Dictionary(uniqueKeysWithValues: table.map { ($0.row, $0) })
        frames = result
    }

    private static let naiwaTimings: [[Double]] = [
        [700, 160, 160, 160, 160, 160, 600], // idle
        [120, 120, 120, 120, 120, 120, 120, 120], // right
        [120, 120, 120, 120, 120, 120, 120, 120], // left
        [140, 140, 140, 280], // wave
        [140, 140, 140, 140, 280], // laugh
        [140, 140, 140, 140, 160, 160, 200, 220], // failure
        [180, 180, 180, 180, 180, 280], // waiting
        [160, 160, 160, 160, 160, 260], // working
        [180, 180, 180, 180, 180, 280]  // review
    ]

    private init?(naiwaURL: URL) {
        guard let source = CGImageSourceCreateWithURL(naiwaURL as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil),
              sheet.width == 384, sheet.height == 468 else { return nil }
        let table = Self.naiwaTimings.enumerated().map { Animation(row: $0.offset, milliseconds: $0.element) }
        var result: [Int: [NSImage]] = [:]
        for animation in table {
            var images: [NSImage] = []
            for column in animation.milliseconds.indices {
                let rect = CGRect(x: CGFloat(column * 48), y: CGFloat(animation.row * 52), width: 48, height: 52)
                guard let frame = sheet.cropping(to: rect) else { return nil }
                images.append(NSImage(cgImage: frame, size: NSSize(width: 24, height: 26)))
            }
            result[animation.row] = images
        }
        self.choice = .naiwa
        animations = Dictionary(uniqueKeysWithValues: table.map { ($0.row, $0) })
        frames = result
    }

    func draw(cue: MascotCue, elapsed: Double, waving: Bool, in bounds: NSRect, reduceMotion: Bool) -> Bool {
        var rowIndex: Int
        var position: CGFloat = 0.5
        var localElapsed = elapsed
        if waving { rowIndex = choice == .naiwa ? 4 : 3 }
        else {
            switch cue {
            case .thinking, .editing, .terminal, .browser, .reading: rowIndex = 7
            case .waiting: rowIndex = 6
            case .done: rowIndex = choice == .naiwa ? 4 : 8
            case .error, .paused: rowIndex = 5
            case .resume: rowIndex = 3
            case .idle:
                rowIndex = 0
                if choice == .naiwa || choice == .longniang {
                    let walk = MascotWalk.at(elapsed, enabled: !reduceMotion && bounds.width >= 75)
                    position = walk.position
                    rowIndex = walk.direction == 0 ? 0 : (walk.direction > 0 ? 1 : 2)
                    localElapsed = walk.elapsed
                }
            }
        }
        guard let animation = animations[rowIndex], let row = frames[rowIndex], !row.isEmpty else { return false }
        let total = animation.milliseconds.reduce(0, +)
        var time = max(0, localElapsed * 1000).truncatingRemainder(dividingBy: total)
        var index = 0
        while index < row.count - 1 && time >= animation.milliseconds[index] {
            time -= animation.milliseconds[index]
            index += 1
        }
        let image = row[index]
        let scale = min(bounds.width / image.size.width, max(1, bounds.height - 1) / image.size.height)
        let width = image.size.width * scale
        let height = image.size.height * scale
        let x = bounds.minX + (bounds.width - width) * position
        let destination = NSRect(x: x, y: bounds.minY, width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = choice == .naiwa ? .none : .high
        image.draw(in: destination, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        return true
    }
}

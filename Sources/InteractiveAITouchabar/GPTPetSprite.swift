import AppKit
import ImageIO

enum CodexMascotChoice: String, CaseIterable, Hashable {
    case pixel = "pixel-gpt"
    case naiwa = "naiwa"

    var title: String {
        switch self {
        case .pixel: return "Pixel GPT"
        case .naiwa: return "Naiwa (奶蛙)"
        }
    }
}

// Naiwa is bundled as a compact Retina-sized atlas; no runtime downloads.
// Original Pixel GPT is drawn by PixelMascotScene.
final class GPTPetSprite {
    static var selected: CodexMascotChoice {
        get { CodexMascotChoice(rawValue: UserDefaults.standard.string(forKey: "codexMascot") ?? "") ?? .pixel }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "codexMascot") }
    }

    private static let naiwa: GPTPetSprite? = {
        guard let url = Bundle.main.url(forResource: "naiwa", withExtension: "png", subdirectory: "Pets") else { return nil }
        return GPTPetSprite(url: url)
    }()

    static func isAvailable(_ choice: CodexMascotChoice) -> Bool {
        choice == .pixel || naiwa != nil
    }

    static var effectiveChoice: CodexMascotChoice {
        isAvailable(selected) ? selected : .pixel
    }
    static var active: GPTPetSprite? { effectiveChoice == .naiwa ? naiwa : nil }

    private let frames: [[NSImage]]
    private let timings: [[Double]] = [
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

    private init?(url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil),
              sheet.width == 384, sheet.height == 468 else { return nil }
        let counts = [7, 8, 8, 4, 5, 8, 6, 6, 6]
        var result: [[NSImage]] = []
        for (row, count) in counts.enumerated() {
            var images: [NSImage] = []
            for column in 0..<count {
                let rect = CGRect(x: CGFloat(column * 48), y: CGFloat(row * 52), width: 48, height: 52)
                guard let frame = sheet.cropping(to: rect) else { return nil }
                images.append(NSImage(cgImage: frame, size: NSSize(width: 24, height: 26)))
            }
            result.append(images)
        }
        frames = result
    }

    func draw(cue: MascotCue, elapsed: Double, waving: Bool, in bounds: NSRect, reduceMotion: Bool) -> Bool {
        var row = 0
        var position: CGFloat = 0.5
        var local = elapsed
        if waving { row = 4 }
        else {
            switch cue {
            case .idle:
                let walk = MascotWalk.at(elapsed, enabled: !reduceMotion && bounds.width >= 75)
                position = walk.position
                row = walk.direction == 0 ? 0 : (walk.direction > 0 ? 1 : 2)
                local = walk.elapsed
            case .resume: row = 3
            case .done: row = 4
            case .error, .paused: row = 5
            case .waiting: row = 6
            case .thinking, .editing, .terminal, .browser, .reading: row = 7
            }
        }
        let durations = timings[row]
        let total = durations.reduce(0, +)
        var time = max(0, local * 1000).truncatingRemainder(dividingBy: total)
        var index = 0
        while index < durations.count - 1 && time >= durations[index] {
            time -= durations[index]
            index += 1
        }
        let frame = frames[row][index]
        let scale = min(bounds.width / 24, bounds.height / 26)
        let width = 24 * scale
        let height = 26 * scale
        let rect = NSRect(x: (bounds.minX + (bounds.width - width) * position).rounded(),
                          y: bounds.minY, width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .none
        frame.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        return true
    }
}

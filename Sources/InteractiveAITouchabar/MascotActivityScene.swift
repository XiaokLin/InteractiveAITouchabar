import AppKit

// Original activity vignettes, inspired by the idea of MyClawd's task-specific
// scenes. No MyClawd artwork or source is imported.
enum MascotCue: Equatable {
    case idle, thinking, editing, terminal, browser, reading, waiting, done, error, resume, paused

    var showsProp: Bool { self != .idle }
}

struct MascotWalk {
    var position: CGFloat
    var direction: Int
    var elapsed: Double

    static func at(_ time: Double, enabled: Bool) -> MascotWalk {
        guard enabled else { return MascotWalk(position: 0.5, direction: 0, elapsed: 0) }
        let t = max(0, time).truncatingRemainder(dividingBy: 18)
        if t < 4 { return MascotWalk(position: 0.14, direction: 0, elapsed: t) }
        if t < 9 { return MascotWalk(position: 0.14 + 0.72 * CGFloat((t - 4) / 5), direction: 1, elapsed: t - 4) }
        if t < 13 { return MascotWalk(position: 0.86, direction: 0, elapsed: t - 9) }
        return MascotWalk(position: 0.86 - 0.72 * CGFloat((t - 13) / 5), direction: -1, elapsed: t - 13)
    }
}

private struct PixelCanvas {
    let context: CGContext
    let bounds: CGRect
    let scale: CGFloat

    init(_ context: CGContext, _ bounds: CGRect) {
        self.context = context
        self.bounds = bounds
        self.scale = min(bounds.width / 24, bounds.height / 24)
    }

    func block(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ rgb: UInt32) {
        let ox = (bounds.midX - 12 * scale).rounded(.down)
        let oy = (bounds.midY - 12 * scale).rounded(.down)
        let color = CGColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                            green: CGFloat((rgb >> 8) & 255) / 255,
                            blue: CGFloat(rgb & 255) / 255, alpha: 1)
        context.setFillColor(color)
        context.fill(CGRect(x: ox + CGFloat(x) * scale, y: oy + CGFloat(24 - y - h) * scale,
                            width: CGFloat(w) * scale, height: CGFloat(h) * scale))
    }
}

enum MascotActivityScene {
    // Small adjacent animated prop at native Touch Bar scale. The glyphs are
    // generic, never render tool arguments, URLs, commands, or prompt text.
    static func drawProp(_ cue: MascotCue, in bounds: CGRect, elapsed: Double, context: CGContext) {
        let p = PixelCanvas(context, bounds)
        let tick = Int(max(0, elapsed) * 5)
        let silver: UInt32 = 0xA4A9BE
        let ink: UInt32 = 0x262D3C
        let mint: UInt32 = 0x83E3AD
        let purple: UInt32 = 0xBCABFF
        let red: UInt32 = 0xFF8987
        context.saveGState()
        context.setShouldAntialias(false)
        switch cue {
        case .browser, .terminal:
            p.block(1, 3, 22, 17, silver)
            p.block(2, 4, 20, 15, ink)
            p.block(9, 20, 6, 2, silver)
            p.block(6, 22, 12, 1, silver)
            if cue == .browser {
                p.block(2, 4, 20, 4, 0x849BCB)
                p.block(4, 5, 2, 2, 0xFFB2B2)
                p.block(8, 5, 12, 2, 0xDDE9FF)
                p.block(4, 10, 6, 6, 0x9EB9FF)
                p.block(12, 10, 8, 1, silver)
                p.block(12, 13, 6, 1, silver)
                p.block(12, 16, 8, 1, silver)
                let x = 5 + (tick % 5) * 3
                p.block(x, 14, 1, 4, 0xFFFFFF)
                p.block(x + 1, 15, 2, 1, 0xFFFFFF)
            } else {
                p.block(4, 7, 1, 1, mint)
                p.block(5, 8, 1, 1, mint)
                p.block(4, 9, 1, 1, mint)
                for i in 0..<3 {
                    p.block(8, 7 + i * 4, 6 + (tick + i * 2) % 7, 1, mint)
                }
                if tick % 2 == 0 { p.block(8 + tick % 8, 16, 2, 1, 0xFFFFFF) }
            }
        case .reading, .editing:
            p.block(5, 2, 14, 20, silver)
            p.block(6, 3, 12, 18, 0xE9EEFF)
            for i in 0..<4 { p.block(8, 7 + i * 3, i == tick % 4 ? 8 : 6, 1, 0x737C9E) }
            if cue == .editing {
                let y = 10 + tick % 4 * 2
                p.block(15, y, 5, 2, 0xF8C978)
                p.block(20, y, 2, 2, purple)
            } else {
                p.block(15, 14, 6, 5, ink)
                p.block(16, 15, 4, 3, 0x9EDCE6)
                p.block(20, 19, 2, 3, silver)
            }
        case .resume:
            p.block(3, 3, 18, 18, ink)
            p.block(4, 4, 16, 16, 0x435C68)
            for i in 0..<7 {
                p.block(8 + i, 5 + i, 1, 14 - i * 2, mint)
            }
            p.block(4 + tick % 4, 22, 12, 1, mint)
        case .error:
            p.block(2, 3, 20, 17, 0x70434E)
            p.block(3, 4, 18, 15, ink)
            for i in 0..<7 {
                p.block(8 + i, 8 + i, 2, 2, red)
                p.block(14 - i, 8 + i, 2, 2, red)
            }
            p.block(7, 21, 10, 1, red)
        case .paused:
            p.block(4, 3, 16, 18, ink)
            p.block(7, 7, 3, 10, silver)
            p.block(14, 7, 3, 10, silver)
        case .waiting:
            p.block(3, 3, 18, 14, 0xF2C878)
            p.block(4, 4, 16, 12, ink)
            p.block(10, 17, 4, 3, 0xF2C878)
            p.block(11, 6, 2, 5, 0xF2C878)
            p.block(11, 13, 2, 2, 0xF2C878)
        case .thinking:
            for i in 0..<3 {
                p.block(3 + i * 7, 10 - (tick % 3 == i ? 2 : 0), 4, 4, purple)
            }
        case .done:
            for i in 0..<4 { p.block(5 + i, 12 + i, 2, 2, mint) }
            for i in 0..<9 { p.block(9 + i, 16 - i, 2, 2, mint) }
        case .idle: break
        }
        context.restoreGState()
    }
}

// The menu bar icon: the app icon's two bubbles in one color. The voice's bars move while a call is recorded,
// and the notes write themselves while it's written up.

import AppKit

enum MenuIcon {
    static let idle = image(bars: [84, 140, 84])
    static let paused = image(bars: [84, 140, 84], slashed: true)
    /// One round of each animation, drawn once.
    static let recording: [NSImage] = (0..<frames).map { frame in
        image(bars: (0..<3).map { bar in
            96 + 46 * sin(2 * .pi * (Double(frame) / Double(frames) - Double(bar) * 0.3))
        })
    }
    static let writing: [NSImage] = (0..<26).map { frame in
        // The first line, then the second, then both stay a moment.
        func part(_ from: Int, _ to: Int) -> Double {
            let t = min(1, max(0, Double(frame - from) / Double(to - from)))
            return t * t * (3 - 2 * t)
        }
        return image(bars: [84, 140, 84], lines: [part(0, 9), part(9, 16)])
    }
    /// Holds the icon's place while an animation plays over it.
    static let blank: NSImage = {
        let image = NSImage(size: idle.size)
        image.accessibilityDescription = "TeamsWatcher"
        return image
    }()
    private static let frames = 12

    /// In the units of tools/make_icon.py: 600 across, y down, 0 in the middle.
    private static func image(bars: [Double], lines: [Double] = [1, 1], slashed: Bool = false) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: size.width / 2, y: size.height / 2 - 0.2)
            context.scaleBy(x: 17.0 / 600, y: 17.0 / 600)
            context.setFillColor(.black)
            context.setStrokeColor(.black)
            context.setLineJoin(.round)
            context.setLineCap(.round)
            let voice = bubble()
            var mirror = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 0, ty: 232)
            let notes = voice.copy(using: &mirror) ?? voice
            func cut(_ draw: () -> Void) {
                context.setBlendMode(.clear)
                draw()
                context.setBlendMode(.normal)
            }
            func pill(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
                let r = min(w, h) / 2
                context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil))
                context.fillPath()
            }
            context.addPath(voice)
            context.fillPath()
            cut {
                context.setLineWidth(96)
                context.addPath(notes)
                context.drawPath(using: .fillStroke)
            }
            context.addPath(notes)
            context.fillPath()
            cut {
                for (i, height) in bars.enumerated() { pill(-216 + Double(i) * 96, -188 - height / 2, 50, height) }
                for (i, full) in [262.0, 170.0].enumerated() where lines[i] > 0 {
                    pill(-36, 14 + Double(i) * 86, max(50, full * lines[i]), 50)
                }
            }
            if slashed {
                let line = [CGPoint(x: -270, y: 270), CGPoint(x: 270, y: -270)]
                cut {
                    context.setLineWidth(176)
                    context.addLines(between: line)
                    context.strokePath()
                }
                context.setLineWidth(56)
                context.addLines(between: line)
                context.strokePath()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "TeamsWatcher"
        return image
    }

    private static func bubble() -> CGPath {
        let path = CGMutablePath(), r = 106.0
        path.move(to: CGPoint(x: -194, y: -292))
        path.addArc(tangent1End: CGPoint(x: 110, y: -292), tangent2End: CGPoint(x: 110, y: -16), radius: r)
        path.addArc(tangent1End: CGPoint(x: 110, y: -16), tangent2End: CGPoint(x: -300, y: -16), radius: r)
        path.addLine(to: CGPoint(x: -104, y: -16))
        path.addLine(to: CGPoint(x: -208, y: 58))
        path.addQuadCurve(to: CGPoint(x: -230, y: 46), control: CGPoint(x: -230, y: 74))
        path.addLine(to: CGPoint(x: -230, y: -22))
        path.addQuadCurve(to: CGPoint(x: -300, y: -122), control: CGPoint(x: -300, y: -48))
        path.addArc(tangent1End: CGPoint(x: -300, y: -292), tangent2End: CGPoint(x: -194, y: -292), radius: r)
        path.closeSubpath()
        return path
    }
}

/// Plays an animation where the menu bar button's image is. macOS runs it: setting the button's image ten
/// times a second instead took over a tenth of a processor core for as long as the call lasted.
final class MenuIconPlayer {
    private let button: NSStatusBarButton
    private let layer = CALayer()
    private var frames: [NSImage] = []
    private var tint: NSColor?
    private var appearance: NSKeyValueObservation?

    init(_ button: NSStatusBarButton) {
        self.button = button
        layer.isHidden = true
        button.wantsLayer = true
        button.layer?.addSublayer(layer)
        // The menu bar turns light or dark with the wallpaper behind it.
        appearance = button.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.start() }
        }
    }

    /// Plays *frames* round and round, in *tint* or the menu bar's own color; nil stops.
    func play(_ frames: [NSImage]?, tint: NSColor?) {
        let frames = frames ?? []
        guard frames.first !== self.frames.first || tint != self.tint else { return place() }
        self.frames = frames
        self.tint = tint
        start()
    }

    /// Keeps the animation over the image when the timer beside it changes width.
    func place() {
        guard !layer.isHidden, let cell = button.cell as? NSButtonCell else { return }
        let rect = cell.imageRect(forBounds: button.bounds)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = NSRect(x: rect.midX - MenuIcon.blank.size.width / 2, y: rect.midY - MenuIcon.blank.size.height / 2,
                             width: MenuIcon.blank.size.width, height: MenuIcon.blank.size.height)
        CATransaction.commit()
    }

    private func start() {
        layer.removeAllAnimations()
        layer.isHidden = frames.isEmpty
        guard !frames.isEmpty else { return }
        let dark = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let images = frames.compactMap { Self.painted($0, tint ?? (dark ? .white : .black)) }
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = images
        animation.calculationMode = .discrete
        animation.duration = Double(images.count) * 0.1
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        layer.contents = images.first
        layer.contentsScale = 2
        layer.add(animation, forKey: "play")
        place()
    }

    private static func painted(_ image: NSImage, _ color: NSColor) -> CGImage? {
        let size = image.size
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let all = NSRect(origin: .zero, size: size)
        image.draw(in: all)
        color.set()
        all.fill(using: .sourceAtop)
        return bitmap.cgImage
    }
}

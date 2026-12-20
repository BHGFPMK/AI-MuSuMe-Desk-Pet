import AppKit
import QuartzCore

/// Small overlays next to a pet's head showing that her provider's usage is running out:
/// a sweat drop (low), a blinking red battery (almost out), floating "Zzz" with the time to the reset (out).
/// While she is idle the drawn usage artwork shows this instead, and only the reset countdown is added;
/// these vector overlays cover the other poses (working, done) and agents without artwork.
enum QuotaBadge {
    /// - Parameters:
    ///   - slotWidth, height: size of the pet's body layer (origin bottom-left); the overlay is placed in it.
    ///   - contentsScale: backing scale for the text layers.
    static func layer(
        for indicator: QuotaIndicator,
        drawnLook: Bool,
        slotWidth: CGFloat,
        height: CGFloat,
        contentsScale: CGFloat
    ) -> CALayer? {
        // Drawn for the large size (144pt) and scaled with the pet
        let u = height / 144
        if drawnLook {
            guard indicator.level == .exhausted, let text = indicator.resetText else { return nil }
            let pill = pill(text: "↻ " + text, u: u, contentsScale: contentsScale)
            pill.position = CGPoint(x: slotWidth * 0.5, y: height + 6 * u)
            return pill
        }
        switch indicator.level {
        case .normal:
            return nil
        case .low:
            let drop = sweatDrop(u: u)
            drop.position = CGPoint(x: slotWidth * 0.82, y: height * 0.80)
            return drop
        case .critical:
            let battery = battery(u: u)
            battery.position = CGPoint(x: slotWidth * 0.80, y: height * 0.94)
            return battery
        case .exhausted:
            let container = CALayer()
            container.frame = CGRect(x: 0, y: 0, width: slotWidth, height: height)
            let zzz = zzz(u: u, contentsScale: contentsScale)
            zzz.position = CGPoint(x: slotWidth * 0.80, y: height * 0.95)
            container.addSublayer(zzz)
            if let text = indicator.resetText {
                let pill = pill(text: "↻ " + text, u: u, contentsScale: contentsScale)
                pill.position = CGPoint(x: slotWidth * 0.5, y: height + 6 * u)
                container.addSublayer(pill)
            }
            return container
        }
    }

    // MARK: - Sweat drop

    private static func sweatDrop(u: CGFloat) -> CALayer {
        let width = 10 * u, height = 14 * u, r = width / 2
        let path = CGMutablePath()
        path.move(to: CGPoint(x: r, y: height))
        path.addCurve(
            to: CGPoint(x: 0, y: r),
            control1: CGPoint(x: r * 0.7, y: height * 0.72),
            control2: CGPoint(x: 0, y: r * 1.6)
        )
        path.addArc(center: CGPoint(x: r, y: r), radius: r, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
        path.addCurve(
            to: CGPoint(x: r, y: height),
            control1: CGPoint(x: width, y: r * 1.6),
            control2: CGPoint(x: r * 1.3, y: height * 0.72)
        )
        path.closeSubpath()

        let drop = CAShapeLayer()
        drop.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        drop.path = path
        drop.fillColor = NSColor(calibratedRed: 0.62, green: 0.86, blue: 1.0, alpha: 0.95).cgColor
        drop.strokeColor = NSColor(calibratedRed: 0.18, green: 0.45, blue: 0.78, alpha: 0.95).cgColor
        drop.lineWidth = 0.9 * u

        let shine = CAShapeLayer()
        shine.path = CGPath(ellipseIn: CGRect(x: r * 0.45, y: r * 0.55, width: r * 0.55, height: r * 0.85), transform: nil)
        shine.fillColor = NSColor.white.withAlphaComponent(0.85).cgColor
        drop.addSublayer(shine)

        // Slides down a little and fades, then a pause
        let times: [NSNumber] = [0, 0.12, 0.55, 0.8, 1]
        let slide = CAKeyframeAnimation(keyPath: "transform.translation.y")
        slide.values = [0, 0, -3 * u, -6 * u, -6 * u]
        slide.keyTimes = times
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0, 0]
        fade.keyTimes = times
        drop.add(looping([slide, fade], duration: 2.6), forKey: "sweat")
        return drop
    }

    // MARK: - Battery

    private static func battery(u: CGFloat) -> CALayer {
        let container = CALayer()
        container.bounds = CGRect(x: 0, y: 0, width: 21 * u, height: 12 * u)
        container.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor
        container.cornerRadius = 3.5 * u

        let body = CAShapeLayer()
        body.path = CGPath(
            roundedRect: CGRect(x: 2.5 * u, y: 2.5 * u, width: 13.5 * u, height: 7 * u),
            cornerWidth: 1.6 * u,
            cornerHeight: 1.6 * u,
            transform: nil
        )
        body.fillColor = nil
        body.strokeColor = NSColor.white.cgColor
        body.lineWidth = 1.1 * u
        container.addSublayer(body)

        let nub = CAShapeLayer()
        nub.path = CGPath(
            roundedRect: CGRect(x: 16.6 * u, y: 4.6 * u, width: 1.8 * u, height: 2.8 * u),
            cornerWidth: 0.6 * u,
            cornerHeight: 0.6 * u,
            transform: nil
        )
        nub.fillColor = NSColor.white.cgColor
        container.addSublayer(nub)

        let charge = CAShapeLayer()
        charge.path = CGPath(rect: CGRect(x: 3.9 * u, y: 3.9 * u, width: 2.6 * u, height: 4.2 * u), transform: nil)
        charge.fillColor = NSColor.systemRed.cgColor
        container.addSublayer(charge)

        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [1, 1, 0.3, 1]
        blink.keyTimes = [0, 0.5, 0.75, 1]
        container.add(looping([blink], duration: 1.4), forKey: "blink")
        return container
    }

    // MARK: - Zzz

    private static func zzz(u: CGFloat, contentsScale: CGFloat) -> CALayer {
        let container = CALayer()
        container.bounds = CGRect(x: 0, y: 0, width: 34 * u, height: 32 * u)
        let letters: [(String, CGFloat, CGPoint)] = [
            ("z", 11, CGPoint(x: 2, y: 0)),
            ("z", 13.5, CGPoint(x: 10, y: 8)),
            ("Z", 17, CGPoint(x: 19, y: 16))
        ]
        for (index, (text, size, origin)) in letters.enumerated() {
            let font = roundedFont(size: size * u, weight: .heavy)
            let textSize = (text as NSString).size(withAttributes: [.font: font])
            let letter = CATextLayer()
            letter.string = text
            letter.font = font
            letter.fontSize = font.pointSize
            letter.foregroundColor = NSColor.white.cgColor
            letter.contentsScale = contentsScale
            letter.frame = CGRect(x: origin.x * u, y: origin.y * u, width: ceil(textSize.width) + 2, height: ceil(textSize.height))
            letter.shadowColor = NSColor(calibratedRed: 0.1, green: 0.1, blue: 0.25, alpha: 1).cgColor
            letter.shadowOpacity = 0.85
            letter.shadowRadius = 1.2
            letter.shadowOffset = .zero

            let times: [NSNumber] = [0, 0.2, 0.7, 1]
            let rise = CAKeyframeAnimation(keyPath: "transform.translation.y")
            rise.values = [0, 2 * u, 6 * u, 9 * u]
            rise.keyTimes = times
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]
            fade.keyTimes = times
            let animation = looping([rise, fade], duration: 2.4)
            // One letter after the other
            animation.timeOffset = 2.4 - Double(index) * 0.45
            letter.add(animation, forKey: "zzz")
            container.addSublayer(letter)
        }
        return container
    }

    // MARK: - Reset countdown

    private static func pill(text: String, u: CGFloat, contentsScale: CGFloat) -> CALayer {
        let font = NSFont.monospacedDigitSystemFont(ofSize: max(8, 9.5 * u), weight: .semibold)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let pill = CALayer()
        pill.bounds = CGRect(x: 0, y: 0, width: ceil(textSize.width) + 10 * u, height: ceil(textSize.height) + 3 * u)
        pill.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.72).cgColor
        pill.cornerRadius = pill.bounds.height / 2

        let label = CATextLayer()
        label.string = text
        label.font = font
        label.fontSize = font.pointSize
        label.foregroundColor = NSColor.white.cgColor
        label.alignmentMode = .center
        label.contentsScale = contentsScale
        label.frame = CGRect(
            x: 0,
            y: (pill.bounds.height - ceil(textSize.height)) / 2,
            width: pill.bounds.width,
            height: ceil(textSize.height)
        )
        pill.addSublayer(label)
        return pill
    }

    // MARK: - Helpers

    private static func looping(_ animations: [CAAnimation], duration: CFTimeInterval) -> CAAnimationGroup {
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        group.repeatCount = .infinity
        group.isRemovedOnCompletion = false
        group.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)
        for animation in animations {
            animation.duration = duration
        }
        return group
    }

    private static func roundedFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = base.fontDescriptor.withDesign(.rounded) {
            return NSFont(descriptor: descriptor, size: size) ?? base
        }
        return base
    }

    /// Sets the backing scale on every text layer below `layer`.
    static func setContentsScale(_ scale: CGFloat, in layer: CALayer) {
        if layer is CATextLayer {
            layer.contentsScale = scale
        }
        for sublayer in layer.sublayers ?? [] {
            setContentsScale(scale, in: sublayer)
        }
    }
}

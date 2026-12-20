import AppKit
import Foundation
import QuartzCore

/// Draws one pet, or a row of them. Everything is Core Animation: the idle breathing, typing bounce and done hop
/// are looping layer animations played by the render server at display refresh rate, so they stay smooth even
/// while the main thread is busy (window switches, minimise/restore) and cost no CPU per frame.
final class PetSpriteView: NSView {
    let appKind: TargetAppKind
    /// The pets in this row, left to right (the window kind's pets minus any switched off).
    let agents: [AgentKind]

    private(set) var petHeight: CGFloat
    private var states: [AgentKind: PetState] = [:]
    private var indicators: [AgentKind: QuotaIndicator] = [:]
    private var dragMode: Bool = false

    /// Extra vertical headroom so jumping / breathing animations, the "Zzz" and the reset countdown never clip.
    static let topHeadroom: CGFloat = 30
    static let sidePadding: CGFloat = 8
    static let trioSpacing: CGFloat = 6

    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?

    private var dragStartScreenPoint: NSPoint?

    private let hostLayer = CALayer()
    private let guideLayer = CAShapeLayer()
    private let pillLayer = CALayer()
    private let pillTextLayer = CATextLayer()
    /// Per agent: `bodies` carry the vertical bob/hop, `sprites` carry the image and the typing tilt.
    private var bodies: [AgentKind: CALayer] = [:]
    private var sprites: [AgentKind: CALayer] = [:]
    /// Usage overlays, children of the body so they bob along with her.
    private var badges: [AgentKind: CALayer] = [:]
    /// The motion currently playing per pet, so it is only rebuilt when it actually changes.
    private var appliedMotion: [AgentKind: MotionKey] = [:]
    /// Where each sprite is drawn, in view coordinates (ignoring the small bob), for hit testing.
    private var spriteFrames: [AgentKind: CGRect] = [:]

    private struct MotionKey: Equatable {
        let state: PetState
        let level: QuotaLevel
    }

    init(appKind: TargetAppKind, agents: [AgentKind], petHeight: CGFloat) {
        self.appKind = appKind
        self.agents = agents
        self.petHeight = petHeight
        super.init(frame: NSRect(origin: .zero, size: Self.requiredSize(for: agents, petHeight: petHeight)))

        // Layer-hosting view: we own the layer tree, AppKit never redraws it.
        layer = hostLayer
        wantsLayer = true
        hostLayer.backgroundColor = NSColor.clear.cgColor

        setUpGuide()
        hostLayer.addSublayer(guideLayer)
        for agent in agents {
            let body = CALayer()
            body.anchorPoint = .zero
            let sprite = CALayer()
            sprite.anchorPoint = CGPoint(x: 0.5, y: 0.25) // tilt pivot near the feet, like before
            sprite.contentsGravity = .resize
            sprite.minificationFilter = .trilinear
            sprite.magnificationFilter = .linear
            body.addSublayer(sprite)
            hostLayer.addSublayer(body)
            bodies[agent] = body
            sprites[agent] = sprite
        }
        hostLayer.addSublayer(pillLayer)

        for agent in agents {
            states[agent] = .idle
            applyState(.idle, for: agent)
        }
        relayout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(
        petHeight: CGFloat,
        states newStates: [AgentKind: PetState],
        indicators newIndicators: [AgentKind: QuotaIndicator],
        dragMode: Bool
    ) {
        if petHeight != self.petHeight {
            self.petHeight = petHeight
            relayout()
        }
        for agent in agents {
            let state = newStates[agent] ?? states[agent] ?? .idle
            let indicator = newIndicators[agent] ?? .none
            let stateChanged = states[agent] != state
            let indicatorChanged = indicators[agent] != indicator
            states[agent] = state
            indicators[agent] = indicator
            if stateChanged || appliedMotion[agent] != MotionKey(state: state, level: indicator.level) {
                applyState(state, for: agent)
            }
            if stateChanged || indicatorChanged {
                layoutBadge(for: agent)
            }
        }
        setDragMode(dragMode)
    }

    /// The pet drawn under `point` (view coordinates). Only her body above the seat line counts: her legs hang
    /// over the input box, and clicks there belong to the box.
    func agent(at point: NSPoint) -> AgentKind? {
        guard point.y >= Self.seatHeight(for: agents, petHeight: petHeight) else { return nil }
        for agent in agents {
            guard let frame = spriteFrames[agent], frame.contains(point) else { continue }
            let fx = (point.x - frame.minX) / frame.width
            let fy = (point.y - frame.minY) / frame.height
            if SpriteLibrary.shared.isOpaque(agent: agent, pose: pose(for: agent), fx: fx, fyFromBottom: fy) {
                return agent
            }
        }
        return nil
    }

    func setDragMode(_ enabled: Bool) {
        guard enabled != dragMode else { return }
        dragMode = enabled
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        guideLayer.isHidden = !enabled
        pillLayer.isHidden = !enabled
        CATransaction.commit()
    }

    static func requiredSize(for agents: [AgentKind], petHeight: CGFloat) -> NSSize {
        var totalWidth: CGFloat = sidePadding * 2
        for (idx, agent) in agents.enumerated() {
            // Use the widest state ratio so the layout stays rock-steady during state transitions
            totalWidth += slotWidth(for: agent, petHeight: petHeight)
            if idx < agents.count - 1 {
                totalWidth += trioSpacing
            }
        }
        // Pets are lined up on their seats: room below the seat line for the longest legs,
        // above it for the tallest upper body.
        let aboveSeat = agents.map { height(of: $0, petHeight: petHeight) * (1 - $0.seatRatio) }.max() ?? petHeight
        let totalHeight = seatHeight(for: agents, petHeight: petHeight) + aboveSeat
        return NSSize(width: totalWidth, height: ceil(totalHeight) + topHeadroom)
    }

    /// Height of the shared seat line above the panel's bottom edge.
    static func seatHeight(for agents: [AgentKind], petHeight: CGFloat) -> CGFloat {
        round(agents.map { height(of: $0, petHeight: petHeight) * $0.seatRatio }.max() ?? 0)
    }

    /// Drawn height of one pet: the chosen pet height times her own scale.
    static func height(of agent: AgentKind, petHeight: CGFloat) -> CGFloat {
        petHeight * agent.displayScale
    }

    static func slotWidth(for agent: AgentKind, petHeight: CGFloat) -> CGFloat {
        ceil(height(of: agent, petHeight: petHeight) * SpriteLibrary.shared.slotAspectRatio(for: agent))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        relayout()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hostLayer.contentsScale = scale
        guideLayer.contentsScale = scale
        pillLayer.contentsScale = scale
        pillTextLayer.contentsScale = scale
        for sprite in sprites.values {
            sprite.contentsScale = scale
        }
        for badge in badges.values {
            QuotaBadge.setContentsScale(scale, in: badge)
        }
        CATransaction.commit()
    }

    // MARK: - Layout

    private func relayout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        guideLayer.frame = bounds
        guideLayer.path = CGPath(
            roundedRect: bounds.insetBy(dx: 2, dy: 2),
            cornerWidth: 10,
            cornerHeight: 10,
            transform: nil
        )

        let seatLine = Self.seatHeight(for: agents, petHeight: petHeight)
        var cursorX = Self.sidePadding
        for agent in agents {
            guard let body = bodies[agent] else { continue }
            let slotWidth = Self.slotWidth(for: agent, petHeight: petHeight)
            let bodyHeight = Self.height(of: agent, petHeight: petHeight)
            body.bounds = CGRect(x: 0, y: 0, width: slotWidth, height: bodyHeight)
            body.position = CGPoint(x: cursorX, y: round(seatLine - bodyHeight * agent.seatRatio))
            layoutSprite(for: agent)
            layoutBadge(for: agent)
            cursorX += slotWidth + Self.trioSpacing
        }

        layoutPill()
        CATransaction.commit()
    }

    private func layoutSprite(for agent: AgentKind) {
        guard let body = bodies[agent], let sprite = sprites[agent] else { return }
        let spriteHeight = Self.height(of: agent, petHeight: petHeight)
        let drawWidth = spriteHeight * SpriteLibrary.shared.aspectRatio(for: agent, pose: pose(for: agent))
        sprite.bounds = CGRect(x: 0, y: 0, width: drawWidth, height: spriteHeight)
        sprite.position = CGPoint(x: body.bounds.width * 0.5, y: spriteHeight * 0.25)
        spriteFrames[agent] = CGRect(
            x: body.position.x + (body.bounds.width - drawWidth) / 2,
            y: body.position.y,
            width: drawWidth,
            height: spriteHeight
        )
    }

    /// While idle she shows how much usage is left, if there is artwork for it; otherwise what she is doing.
    private func pose(for agent: AgentKind) -> SpritePose {
        let state = states[agent] ?? .idle
        let level = indicators[agent]?.level ?? .normal
        if state == .idle, level != .normal, SpriteLibrary.shared.hasImage(for: agent, pose: .usage(level)) {
            return .usage(level)
        }
        return .activity(state)
    }

    private func layoutBadge(for agent: AgentKind) {
        guard let body = bodies[agent] else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        badges[agent]?.removeFromSuperlayer()
        badges[agent] = nil
        let drawnLook: Bool
        if case .usage = pose(for: agent) {
            drawnLook = true
        } else {
            drawnLook = false
        }
        if let badge = QuotaBadge.layer(
            for: indicators[agent] ?? .none,
            drawnLook: drawnLook,
            slotWidth: body.bounds.width,
            height: body.bounds.height,
            contentsScale: window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        ) {
            body.addSublayer(badge)
            badges[agent] = badge
        }
        CATransaction.commit()
    }

    private func setUpGuide() {
        guideLayer.fillColor = NSColor(calibratedWhite: 0.12, alpha: 0.38).cgColor
        guideLayer.strokeColor = NSColor(calibratedWhite: 0.95, alpha: 0.78).cgColor
        guideLayer.lineWidth = 1.5
        guideLayer.lineDashPattern = [5, 4]
        guideLayer.isHidden = true

        pillLayer.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.85).cgColor
        pillLayer.cornerRadius = 6
        pillLayer.isHidden = true

        pillTextLayer.string = pillText
        pillTextLayer.font = pillFont
        pillTextLayer.fontSize = pillFont.pointSize
        pillTextLayer.foregroundColor = NSColor.white.cgColor
        pillTextLayer.alignmentMode = .center
        pillLayer.addSublayer(pillTextLayer)
    }

    private var pillText: String { "Drag to position (\(appKind.displayName))" }
    private var pillFont: NSFont { NSFont.systemFont(ofSize: 10.5, weight: .semibold) }

    private func layoutPill() {
        let textSize = (pillText as NSString).size(withAttributes: [.font: pillFont])
        let pillRect = CGRect(
            x: (bounds.width - textSize.width - 12) * 0.5,
            y: bounds.height - textSize.height - 6,
            width: textSize.width + 12,
            height: textSize.height + 4
        )
        pillLayer.frame = pillRect
        pillTextLayer.frame = CGRect(x: 6, y: 2, width: ceil(textSize.width), height: ceil(textSize.height))
    }

    // MARK: - Motion

    private func applyState(_ state: PetState, for agent: AgentKind) {
        guard let body = bodies[agent], let sprite = sprites[agent] else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sprite.contents = SpriteLibrary.shared.cgImage(for: agent, pose: pose(for: agent))
        layoutSprite(for: agent)
        body.removeAllAnimations()
        sprite.removeAllAnimations()
        let level = indicators[agent]?.level ?? .normal
        appliedMotion[agent] = MotionKey(state: state, level: level)
        let motion = Self.motion(for: state, level: level, phaseOffset: agent.phaseOffset)
        body.add(motion.bob, forKey: "bob")
        if let tilt = motion.tilt {
            sprite.add(tilt, forKey: "tilt")
        }
        CATransaction.commit()
    }

    /// Same curves as the original per-frame code, baked into looping keyframe animations.
    private static func motion(
        for state: PetState,
        level: QuotaLevel,
        phaseOffset: Double
    ) -> (bob: CAAnimation, tilt: CAAnimation?) {
        // Phase follows the global clock so every pet stays in step with the others, offset per agent.
        let clock = CACurrentMediaTime() + phaseOffset
        switch state {
        case .idle where level == .critical:
            // Tired: slower, shallower breathing
            let bob = loop("transform.translation.y", period: 1.8 * .pi, samples: 64, clock: clock) { t in
                1 + sin(t / 0.9) * 1
            }
            return (bob, nil)
        case .idle where level == .exhausted:
            // Dozing: very slow breathing, head nodding a little to one side
            let period = 2.6 * Double.pi
            let bob = loop("transform.translation.y", period: period, samples: 64, clock: clock) { t in
                0.7 + sin(t / 1.3) * 0.7
            }
            let tilt = loop("transform.rotation.z", period: period, samples: 64, clock: clock) { t in
                (-2.2 + sin(t / 1.3) * 0.7) * .pi / 180
            }
            return (bob, tilt)
        case .idle:
            // Very gentle breathing motion (~3.1s period, 0…3pt)
            let bob = loop("transform.translation.y", period: .pi, samples: 48, clock: clock) { t in
                1.5 + sin(t * 2.0) * 1.5
            }
            return (bob, nil)
        case .working:
            // Crisp typing bounce (~0.36s period) + tiny tilt wiggle
            let period = 2 * Double.pi / 8.6
            let bob = loop("transform.translation.y", period: period, samples: 64, clock: clock) { t in
                abs(sin(t * 8.6)) * 2.6
            }
            let tilt = loop("transform.rotation.z", period: period, samples: 64, clock: clock) { t in
                sin(t * 8.6) * 1.4 * .pi / 180
            }
            return (bob, tilt)
        case .done:
            // Cheerful periodic little hop
            let bob = loop("transform.translation.y", period: 0.9, samples: 60, clock: clock) { t in
                t < 0.36 ? sin(t / 0.36 * .pi) * 9.5 : 0
            }
            return (bob, nil)
        }
    }

    private static func loop(
        _ keyPath: String,
        period: Double,
        samples: Int,
        clock: Double,
        _ curve: (Double) -> Double
    ) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = (0...samples).map { NSNumber(value: curve(period * Double($0) / Double(samples))) }
        animation.keyTimes = (0...samples).map { NSNumber(value: Double($0) / Double(samples)) }
        animation.calculationMode = .linear
        animation.duration = period
        animation.repeatCount = .infinity
        animation.timeOffset = clock.truncatingRemainder(dividingBy: period)
        animation.isRemovedOnCompletion = false
        // A few points of breathing need no 60/120 fps: capping it spares the window server
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)
        return animation
    }

    // MARK: - Option-Drag Seat Calibration

    override func mouseDown(with event: NSEvent) {
        guard dragMode else { return }
        dragStartScreenPoint = NSEvent.mouseLocation
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragMode, let last = dragStartScreenPoint else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - last.x
        let dy = current.y - last.y
        dragStartScreenPoint = current
        onDragDelta?(dx, dy)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragMode else { return }
        dragStartScreenPoint = nil
        onDragEnded?()
    }
}

/// A transparent floating panel holding the pets of one target window.
///
/// The panel owns its presentation state: it fades in and out instead of popping, and eases towards a new seat
/// (e.g. when the input box grows by a line) while staying glued to a window that is being dragged.
final class PetPanel: NSPanel {
    let targetWindowNumber: Int
    let appKind: TargetAppKind
    let spriteView: PetSpriteView
    var agents: [AgentKind] { spriteView.agents }

    /// Whether the pets should be on screen right now (decided by the app delegate every tick).
    var wantsVisible = false
    /// Earliest time the panel may appear, used to hold back pets until a restored window has landed.
    var revealAt: TimeInterval = 0
    /// Set while the target window is missing from screen (minimised, hidden, other Space).
    var missingSince: TimeInterval?
    var hoverTarget: CGFloat = 1
    var anchoredToInput = false
    /// VS Code extension whose input box the pets sit on, so Option-drag saves that extension's seat.
    var inputHost: String?
    var lastWindowFrame: NSRect?

    private var fade: CGFloat = 0
    private var hover: CGFloat = 1
    private var currentFrame: NSRect?
    private var targetFrame: NSRect?
    private var appliedAlpha: CGFloat = -1

    private static let fadeInDuration: TimeInterval = 0.22
    private static let fadeOutDuration: TimeInterval = 0.14
    private static let easeTimeConstant: TimeInterval = 0.07

    init(windowNumber: Int, appKind: TargetAppKind, petHeight: CGFloat) {
        self.targetWindowNumber = windowNumber
        self.appKind = appKind
        self.spriteView = PetSpriteView(appKind: appKind, agents: appKind.shownAgents, petHeight: petHeight)

        let size = PetSpriteView.requiredSize(for: spriteView.agents, petHeight: petHeight)
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        alphaValue = 0
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = spriteView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func setDragMode(_ enabled: Bool) {
        ignoresMouseEvents = !enabled
        spriteView.setDragMode(enabled)
    }

    /// - Parameters:
    ///   - glue: how far the target window's anchor corner moved since last time. Applied immediately so the
    ///     pets never lag behind a dragged window; only the remaining difference is eased.
    ///   - snap: jump straight to the target (used while calibrating with Option-drag).
    func setTargetFrame(_ frame: NSRect, glue: CGVector, snap: Bool) {
        guard !snap, isVisible, var current = currentFrame, current.size == frame.size else {
            currentFrame = frame
            targetFrame = frame
            applyFrame()
            return
        }
        current.origin.x += glue.dx
        current.origin.y += glue.dy
        currentFrame = current
        targetFrame = frame
        applyFrame()
    }

    /// Advances fade, hover and position easing. Returns true while anything is still in motion.
    func step(dt: TimeInterval) -> Bool {
        var animating = false

        if var current = currentFrame, let target = targetFrame, current.origin != target.origin {
            let dx = target.minX - current.minX
            let dy = target.minY - current.minY
            if abs(dx) < 0.5 && abs(dy) < 0.5 {
                current.origin = target.origin
            } else {
                let k = CGFloat(1 - exp(-dt / Self.easeTimeConstant))
                current.origin.x += dx * k
                current.origin.y += dy * k
                animating = true
            }
            currentFrame = current
            applyFrame()
        }

        let goal: CGFloat = wantsVisible ? 1 : 0
        if fade != goal {
            let duration = wantsVisible ? Self.fadeInDuration : Self.fadeOutDuration
            let delta = CGFloat(dt / duration)
            fade = wantsVisible ? min(1, fade + delta) : max(0, fade - delta)
            animating = animating || fade != goal
        }

        if abs(hover - hoverTarget) > 0.005 {
            hover += (hoverTarget - hover) * CGFloat(1 - exp(-dt / 0.05))
            animating = true
        } else {
            hover = hoverTarget
        }

        if wantsVisible && !isVisible {
            applyFrame()
            alphaValue = 0
            appliedAlpha = 0
            orderFrontRegardless()
        }

        // Smoothstep so fades start and end softly
        let eased = fade * fade * (3 - 2 * fade)
        let alpha = eased * hover
        if abs(alpha - appliedAlpha) > 0.001 {
            alphaValue = alpha
            appliedAlpha = alpha
        }

        if !wantsVisible && fade == 0 && isVisible {
            orderOut(nil)
        }
        return animating
    }

    private func applyFrame() {
        guard let current = currentFrame else { return }
        let rounded = NSRect(
            x: round(current.minX),
            y: round(current.minY),
            width: current.width,
            height: current.height
        )
        if frame != rounded {
            setFrame(rounded, display: false)
        }
    }
}

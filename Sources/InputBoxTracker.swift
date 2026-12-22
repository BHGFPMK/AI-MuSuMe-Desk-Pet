import AppKit
import ApplicationServices
import Foundation
import QuartzCore

/// Where a chat input box sits, relative to its window's bottom-right corner. Expressing it relative to the window
/// lets the main thread glue the pets to the live (60 Hz) window frame while the box itself is sampled less often.
/// The rect is the visual box (its border), not just the text line inside it.
struct InputBoxGeometry: Equatable {
    /// window.maxX - box.maxX
    var insetRight: CGFloat
    /// box.minY - window.minY (AppKit orientation, y up)
    var insetBottom: CGFloat
    var width: CGFloat
    var height: CGFloat
    /// VS Code only: the extension the box belongs to ("Claude Code", "Codex", "Antigravity"…), so each
    /// can keep its own seat.
    var host: String? = nil

    func rect(in windowFrame: NSRect) -> NSRect {
        NSRect(
            x: windowFrame.maxX - insetRight - width,
            y: windowFrame.minY + insetBottom,
            width: width,
            height: height
        )
    }
}

struct InputTarget {
    let windowNumber: Int
    let pid: pid_t
    let appKind: TargetAppKind
    /// Quartz / Accessibility coordinates (top-left origin).
    let cgFrame: CGRect
    let usesChromium: Bool
}

/// Finds the chat input box of every tracked window through the Accessibility API and keeps following it
/// (its width changes with side panels, its height with the number of typed lines).
///
/// All Accessibility IPC happens on a private queue so a slow or hung app can never stall the pets' animation.
final class InputBoxTracker {
    /// Called on the main thread whenever a published geometry changes.
    var onGeometryChanged: (() -> Void)?

    private let queue = DispatchQueue(label: "com.bhgfpmk.ai-desk-pet.input-box", qos: .utility)

    // Shared with the main thread, guarded by `lock`
    private let lock = NSLock()
    private var sharedTargets: [InputTarget] = []
    private var sharedFrontPID: pid_t = -1
    private var sharedEnabled = false
    private var sharedVoiceOver = false
    private var sharedGeometry: [Int: InputBoxGeometry] = [:]

    // Worker-queue state
    private struct Slot {
        /// The editable text element itself.
        var element: AXUIElement?
        /// The bordered box around it (text + toolbar), when the app exposes one.
        var box: AXUIElement?
        /// A few ancestors of `element`, used to recognise hit-test results that land on the same widget.
        var nearAncestors: [AXUIElement] = []
        var window: AXUIElement?
        /// VS Code only: the web areas (webview documents) the element sits in, to notice when its tab is hidden.
        var webAreas: [AXUIElement] = []
        /// VS Code only: title of the extension webview the element is in.
        var host: String?
        var geometry: InputBoxGeometry?
        /// When the element stopped being usable. The last geometry is held meanwhile, so the pets wait in place
        /// instead of detouring to the window corner while the new box (e.g. another VS Code tab) is looked up.
        var lostAt: TimeInterval?
        var nextDiscovery: TimeInterval = 0
        var failures = 0
        /// Text and window frames last confirmed not to be in a hidden VS Code tab. Hiding a tab moves its webview,
        /// so while both frames stay put the check needn't be repeated.
        var confirmedShown: (text: CGRect, window: CGRect)?
        /// When the window left the screen (another Space, minimised, behind a full-screen app).
        var missingSince: TimeInterval?
        /// Right after the window comes back, the old box gets a moment to answer before the tree is walked again.
        var returnGraceUntil: TimeInterval = 0
    }

    private struct ElectronState {
        var touched = false
        /// We set AXManualAccessibility ourselves and must turn it back off later.
        var flippedOn = false
        var readyAt: TimeInterval = 0
        var discoveriesWithoutWebContent = 0
    }

    private struct Candidate {
        let element: AXUIElement
        let rect: CGRect
    }

    private var slots: [Int: Slot] = [:]
    private var appElements: [pid_t: AXUIElement] = [:]
    private var electron: [pid_t: ElectronState] = [:]
    private var lastFocus: [pid_t: AXUIElement] = [:]
    private var trusted = false
    private var lastTrustCheck: TimeInterval = -.infinity
    private var tickCount = 0
    private var started = false
    /// Fast measuring lasts until then (worker queue).
    private var fastUntil: TimeInterval = 0
    private var timer: DispatchSourceTimer?
    private var nextTickAt: TimeInterval = 0
    /// Set by `nudge()` from the main thread, guarded by `lock`.
    private var sharedNudgedAt: TimeInterval = 0
    private var sharedSteady = false

    /// While something changes (the box, a click, an app switch, a window drag) the box is measured 20 times a
    /// second; once things have been still for `fastHold`, 5 times. Every measurement is a few accessibility
    /// round trips the tracked app has to answer, so the steady rate is what keeps its CPU use down.
    private static let activeInterval: TimeInterval = 0.05
    private static let steadyInterval: TimeInterval = 0.2
    private static let fastHold: TimeInterval = 1.5
    private static let idleInterval: TimeInterval = 0.5
    private static let holdDuration: TimeInterval = 2.5
    /// How long the box of a window that left the screen is remembered.
    private static let offscreenMemory: TimeInterval = 600
    private static let returnGrace: TimeInterval = 0.6
    /// Why the last measurement failed, for the log.
    private var lastMeasureNote = ""
    private static let holdRetryInterval: TimeInterval = 0.25
    private static let discoveryNodeBudget = 8000
    private static let discoveryTimeBudget: TimeInterval = 1.5
    /// Gap between the top of the text line and the box border, when the box itself isn't exposed.
    private static let estimatedTopPadding: CGFloat = 10

    /// Class of the bordered input box in Codex; the rest of the name is a build hash.
    private static let borderedBoxClassPrefix = "ComposerLayoutBody"
    private static let textRoles: Set<String> = [kAXTextAreaRole, kAXTextFieldRole]
    private static let rejectedSubroles: Set<String> = [kAXSearchFieldSubrole, kAXSecureTextFieldSubrole]
    /// Monaco's hidden textarea and xterm's helper textarea are editor/terminal plumbing, never chat boxes.
    private static let rejectedClasses: Set<String> = ["inputarea", "xterm-helper-textarea"]
    /// Roles whose subtrees cannot contain a chat input box; skipping them keeps discovery cheap.
    private static let opaqueRoles: Set<String> = [
        "AXStaticText", "AXImage", "AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
        "AXLink", "AXMenuBar", "AXMenuBarItem", "AXMenu", "AXMenuItem", "AXScrollBar", "AXValueIndicator",
        "AXSlider", "AXIncrementor", "AXProgressIndicator", "AXBusyIndicator", "AXDisclosureTriangle",
        "AXOutline", "AXTable", "AXList", "AXRow", "AXCell", "AXHeading"
    ]
    private static let discoveryAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute
    ]
    private static let frameAttributes = [kAXPositionAttribute, kAXSizeAttribute]

    // MARK: - Main-thread API

    func start() {
        queue.async { [weak self] in
            guard let self = self, !self.started else { return }
            self.started = true
            // Never let an unresponsive app block us for the default 6 seconds
            AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.setEventHandler { [weak self] in
                self?.tick()
            }
            self.timer = timer
            timer.resume()
            self.tick()
        }
    }

    /// Something on screen may be about to change (a click, an app switch, a window moving): measure at the fast
    /// rate for a while. Cheap enough to call on every mouse event.
    func nudge() {
        let now = CACurrentMediaTime()
        lock.lock()
        sharedNudgedAt = now
        let wake = sharedSteady
        sharedSteady = false
        lock.unlock()
        guard wake else { return }
        queue.async { [weak self] in
            guard let self, self.started else { return }
            self.fastUntil = max(self.fastUntil, now + Self.fastHold)
            // Bring a far-off steady tick forward
            if self.nextTickAt - CACurrentMediaTime() > Self.activeInterval {
                self.schedule(after: 0)
            }
        }
    }

    func configure(targets: [InputTarget], frontmostPID: pid_t, enabled: Bool, voiceOverRunning: Bool) {
        lock.lock()
        sharedTargets = targets
        sharedFrontPID = frontmostPID
        sharedEnabled = enabled
        sharedVoiceOver = voiceOverRunning
        lock.unlock()
    }

    func currentGeometry() -> [Int: InputBoxGeometry] {
        lock.lock()
        defer { lock.unlock() }
        return sharedGeometry
    }

    func forget(pid: pid_t) {
        queue.async { [weak self] in
            self?.appElements.removeValue(forKey: pid)
            self?.electron.removeValue(forKey: pid)
            self?.lastFocus.removeValue(forKey: pid)
        }
    }

    /// Hands Electron apps their original accessibility state back. Blocks briefly; call on quit.
    func shutdown(voiceOverRunning: Bool) {
        queue.sync {
            restoreElectronApps(voiceOverRunning: voiceOverRunning)
        }
    }

    /// Writes a detailed report of what the tracker sees in every tracked window. Runs on the worker queue.
    func writeDiagnostics(header: String, to url: URL, completion: @escaping (Bool) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let report = header + self.diagnosticsReport()
            // The report walks the whole tree; leave its own round trips out of the next rate
            self.axCallsMark = (AXQuery.calls, CACurrentMediaTime())
            let ok = (try? report.data(using: .utf8)?.write(to: url, options: .atomic)) != nil
            completion(ok)
        }
    }

    // MARK: - Worker loop

    private func schedule(after delay: TimeInterval) {
        nextTickAt = CACurrentMediaTime() + delay
        // Slow ticks may be shifted a little so the system can batch wakeups
        timer?.schedule(deadline: .now() + delay, leeway: .milliseconds(delay > Self.activeInterval ? 20 : 2))
    }

    private func tick() {
        let now = CACurrentMediaTime()
        lock.lock()
        let targets = sharedTargets
        let frontPID = sharedFrontPID
        let enabled = sharedEnabled
        let voiceOver = sharedVoiceOver
        let nudgedAt = sharedNudgedAt
        lock.unlock()
        fastUntil = max(fastUntil, nudgedAt + Self.fastHold)

        if now - lastTrustCheck > 2 {
            let wasTrusted = trusted
            trusted = AXIsProcessTrusted()
            lastTrustCheck = now
            if trusted != wasTrusted {
                DebugLog.log("Accessibility trusted: \(trusted)")
            }
        }

        guard enabled, trusted else {
            if !enabled {
                restoreElectronApps(voiceOverRunning: voiceOver)
            }
            slots.removeAll()
            lastFocus.removeAll()
            publish([:])
            schedule(after: Self.idleInterval)
            return
        }

        // Windows that left the screen keep their box for a while: when they come back the old box is checked
        // first instead of walking the whole tree again, and the pets return straight to it instead of waiting
        // in the window corner until the box is found.
        let live = Set(targets.map { $0.windowNumber })
        for (number, var slot) in slots where !live.contains(number) {
            if let since = slot.missingSince {
                if now - since > Self.offscreenMemory {
                    slots.removeValue(forKey: number)
                }
            } else {
                slot.missingSince = now
                slots[number] = slot
            }
        }
        guard !targets.isEmpty else {
            publish([:])
            schedule(after: Self.idleInterval)
            return
        }

        tickCount += 1
        for target in targets where target.usesChromium {
            prepareElectronApp(target.pid, now: now)
        }
        // Whatever box the user is typing in is the best possible answer; check a few times per second.
        if tickCount % (now < fastUntil ? 4 : 2) == 0 {
            adoptFocusedInput(targets: targets, frontPID: frontPID, now: now)
        }

        var discoveredThisTick = false
        var unsettled = false
        var geometry: [Int: InputBoxGeometry] = [:]

        for target in targets {
            var slot = slots[target.windowNumber] ?? Slot()
            if slot.missingSince != nil {
                slot.missingSince = nil
                slot.returnGraceUntil = now + Self.returnGrace
            }

            if slot.element != nil {
                switch measure(&slot, target, now: now) {
                case .ok(let measured):
                    logMove(target, slot, from: slot.geometry, to: measured)
                    slot.geometry = measured
                    slot.lostAt = nil
                case .gone:
                    if slot.lostAt == nil {
                        DebugLog.log("Lost box in \(target.appKind.rawValue) window \(target.windowNumber): element gone")
                    }
                    slot.element = nil
                    slot.box = nil
                    markLost(&slot, now: now)
                case .hidden:
                    if slot.lostAt == nil {
                        DebugLog.log("Lost box in \(target.appKind.rawValue) window \(target.windowNumber): \(lastMeasureNote)")
                    }
                    markLost(&slot, now: now)
                }
            }

            let holding = slot.lostAt.map { now - $0 < Self.holdDuration } ?? false
            let needsDiscovery = slot.element == nil || slot.lostAt != nil
            let electronReady = !target.usesChromium || now >= (electron[target.pid]?.readyAt ?? 0)
            // At most one (potentially slow) tree walk per tick so other windows keep updating.
            let inGrace = slot.element != nil && now < slot.returnGraceUntil
            if needsDiscovery, electronReady, !inGrace, now >= slot.nextDiscovery, !discoveredThisTick {
                discoveredThisTick = true
                if let found = discover(target, &slot) {
                    adopt(found, into: &slot, target: target, now: now)
                    if case .ok(let measured) = measure(&slot, target, now: now) {
                        logMove(target, slot, from: slot.geometry, to: measured)
                        slot.geometry = measured
                        slot.lostAt = nil
                    }
                } else {
                    slot.failures += 1
                    slot.nextDiscovery = now + (holding
                        ? Self.holdRetryInterval
                        : min(15, 0.5 * pow(2, Double(slot.failures))))
                }
            }

            if let lost = slot.lostAt, now - lost > Self.holdDuration, slot.geometry != nil {
                DebugLog.log("Gave up on box in \(target.appKind.rawValue) window \(target.windowNumber): back to the window corner")
                slot.geometry = nil
            }
            if let current = slot.geometry {
                geometry[target.windowNumber] = current
            }
            // Looking for a box, or holding a lost one: keep the fast rate
            if slot.element == nil || slot.lostAt != nil {
                unsettled = true
            }
            slots[target.windowNumber] = slot
        }

        if unsettled || geometry != currentPublished() {
            fastUntil = max(fastUntil, now + Self.fastHold)
        }
        publish(geometry)

        let fast = now < fastUntil
        lock.lock()
        sharedSteady = !fast
        lock.unlock()
        schedule(after: fast ? Self.activeInterval : Self.steadyInterval)
    }

    private func currentPublished() -> [Int: InputBoxGeometry] {
        lock.lock()
        defer { lock.unlock() }
        return sharedGeometry
    }

    /// Logs jumps of the box (not the small changes of typing), with the element it was read from.
    private func logMove(_ target: InputTarget, _ slot: Slot, from old: InputBoxGeometry?, to new: InputBoxGeometry) {
        if let old,
           abs(old.insetRight - new.insetRight) < 24,
           abs(old.insetBottom - new.insetBottom) < 24,
           abs(old.width - new.width) < 24 {
            return
        }
        let element = slot.element.map { describe($0) } ?? "-"
        let container = slot.box.map { describe($0) } ?? "estimated"
        DebugLog.log("Box in \(target.appKind.rawValue) window \(target.windowNumber) -> \(new) | text: \(element) | box: \(container)")
    }

    private func markLost(_ slot: inout Slot, now: TimeInterval) {
        guard slot.lostAt == nil else { return }
        slot.lostAt = now
        slot.failures = 0
        slot.nextDiscovery = now
    }

    private func publish(_ geometry: [Int: InputBoxGeometry]) {
        lock.lock()
        let changed = geometry != sharedGeometry
        if changed {
            sharedGeometry = geometry
        }
        lock.unlock()
        if changed {
            DispatchQueue.main.async { [weak self] in
                self?.onGeometryChanged?()
            }
        }
    }

    // MARK: - Measuring

    private enum Measurement {
        case ok(InputBoxGeometry)
        case hidden
        case gone
    }

    private func measure(_ slot: inout Slot, _ target: InputTarget, now: TimeInterval) -> Measurement {
        guard let element = slot.element else { return .gone }
        let text: CGRect
        switch AXQuery.attributes(element, Self.frameAttributes) {
        case .invalid:
            return .gone
        case .failed:
            lastMeasureNote = "frame unreadable"
            return .hidden
        case .ok(let attrs):
            guard let rect = AXQuery.rect(attrs) else {
                lastMeasureNote = "no frame"
                return .hidden
            }
            text = rect
        }

        // Read the window through AX as well so both rects come from the same moment in the app's own state.
        var windowFrame = target.cgFrame
        if let window = slot.window {
            switch AXQuery.attributes(window, Self.frameAttributes) {
            case .ok(let attrs):
                if let rect = AXQuery.rect(attrs) {
                    windowFrame = rect
                }
            case .invalid:
                slot.window = nil
            case .failed:
                break
            }
        }

        // `shown` is the part of the text inside the box: a long draft scrolls, and its frame covers all of it.
        var shown = text
        var boxRect = Self.estimatedBox(around: text)
        if let box = slot.box {
            switch AXQuery.attributes(box, Self.frameAttributes) {
            case .ok(let attrs):
                if let rect = AXQuery.rect(attrs) {
                    let clipped = Self.clip(text, to: rect)
                    if Self.isPlausibleBox(rect, around: clipped) {
                        shown = clipped
                        boxRect = rect
                    }
                }
            case .invalid:
                slot.box = nil
            case .failed:
                break
            }
        }

        if let reason = Self.lookRejection(shown, in: windowFrame, maxHeightRatio: 0.75) {
            lastMeasureNote = "\(reason): text \(fmt(shown)) window \(fmt(windowFrame))"
            return .hidden
        }
        if let confirmed = slot.confirmedShown, confirmed.text == text, confirmed.window == windowFrame {
            // Same place as last time: still in a visible tab
        } else if isParked(slot.webAreas, window: windowFrame) {
            slot.confirmedShown = nil
            lastMeasureNote = "its VS Code tab was hidden (webview parked at the window corner)"
            return .hidden
        } else {
            slot.confirmedShown = (text, windowFrame)
        }

        return .ok(InputBoxGeometry(
            insetRight: windowFrame.maxX - boxRect.maxX,
            insetBottom: windowFrame.maxY - boxRect.maxY,
            width: boxRect.width,
            height: boxRect.height,
            host: slot.host
        ))
    }

    private static func looksLikeInputBox(_ box: CGRect, in window: CGRect, maxHeightRatio: CGFloat = 0.6) -> Bool {
        lookRejection(box, in: window, maxHeightRatio: maxHeightRatio) == nil
    }

    private static func lookRejection(_ box: CGRect, in window: CGRect, maxHeightRatio: CGFloat = 0.6) -> String? {
        if box.width < 140 { return "too narrow" }
        if box.height < 10 { return "too short" }
        if box.height > window.height * maxHeightRatio { return "too tall" }
        let overlap = box.intersection(window)
        if overlap.isNull || overlap.width * overlap.height < box.width * box.height * 0.85 {
            return "outside window"
        }
        // Chat boxes sit low in the window (or mid-window on an empty "new chat" page), never at the very top.
        if box.maxY < window.minY + window.height * 0.35 { return "too high in window" }
        return nil
    }

    /// Without an exposed container, assume the border sits a little above the text line.
    private static func estimatedBox(around text: CGRect) -> CGRect {
        CGRect(x: text.minX, y: text.minY - estimatedTopPadding, width: text.width, height: text.height + estimatedTopPadding)
    }

    /// The part of a long draft that shows inside `container`. Codex reports the full height of a scrolled draft,
    /// so its frame can stick out far above or below the visible box.
    private static func clip(_ text: CGRect, to container: CGRect) -> CGRect {
        guard text.height > 100,
              container.minX <= text.minX + 2, container.maxX >= text.maxX - 2 else { return text }
        let top = max(text.minY, container.minY)
        let bottom = min(text.maxY, container.maxY)
        guard bottom - top >= 40 else { return text }
        return CGRect(x: text.minX, y: top, width: text.width, height: bottom - top)
    }

    /// `text` clipped by the containers around it. Costs nothing for short drafts, which can't be scrolled.
    private func shownPart(of element: AXUIElement, text: CGRect) -> CGRect {
        guard text.height > 100 else { return text }
        var shown = text
        for node in ancestors(of: element, levels: 8) {
            guard case .ok(let attrs) = AXQuery.attributes(node, [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute]),
                  (attrs[kAXRoleAttribute] as? String) != "AXWebArea" else { break }
            if let rect = AXQuery.rect(attrs) {
                shown = Self.clip(shown, to: rect)
            }
        }
        return shown
    }

    /// A container hugging the text area closely enough to be the visible input box (text + header/toolbar rows).
    private static func isPlausibleBox(_ rect: CGRect, around text: CGRect) -> Bool {
        rect.minX >= text.minX - 48 && rect.maxX <= text.maxX + 48
            && rect.minY >= text.minY - 72 && rect.maxY <= text.maxY + 96
            && rect.minX <= text.minX + 2 && rect.maxX >= text.maxX - 2
            && rect.minY <= text.minY + 2 && rect.maxY >= text.maxY - 2
    }

    // MARK: - Finding the input box

    private func adopt(_ element: AXUIElement, into slot: inout Slot, target: InputTarget, now: TimeInterval) {
        slot.element = element
        slot.failures = 0
        slot.lostAt = nil
        slot.nearAncestors = ancestors(of: element, levels: 4)
        if target.appKind.inputBoxLivesInWebview {
            let webview = webviewInfo(of: element)
            slot.webAreas = webview.webAreas
            slot.host = webview.title
        } else {
            slot.webAreas = []
            slot.host = nil
        }
        slot.box = nil
        if case .ok(let attrs) = AXQuery.attributes(element, Self.frameAttributes), let text = AXQuery.rect(attrs) {
            slot.box = boxContainer(of: element, text: text)
        }
    }

    private func adoptFocusedInput(targets: [InputTarget], frontPID: pid_t, now: TimeInterval) {
        let candidates = targets.filter { $0.pid == frontPID }
        guard !candidates.isEmpty,
              let focused = AXQuery.element(AXQuery.value(appElement(frontPID), kAXFocusedUIElementAttribute)) else {
            return
        }
        if let last = lastFocus[frontPID], CFEqual(last, focused) {
            return
        }
        lastFocus[frontPID] = focused

        guard case .ok(let attrs) = AXQuery.attributes(
                  focused, [kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute]),
              let role = attrs[kAXRoleAttribute] as? String,
              Self.textRoles.contains(role),
              let rect = AXQuery.rect(attrs) else {
            return
        }
        let shown = shownPart(of: focused, text: rect)
        let center = CGPoint(x: shown.midX, y: shown.midY)
        guard let target = candidates.first(where: { $0.cgFrame.contains(center) }) else { return }

        var slot = slots[target.windowNumber] ?? Slot()
        if let current = slot.element, CFEqual(current, focused), slot.lostAt == nil {
            return
        }
        guard rejection(
            focused,
            role: role,
            subrole: attrs[kAXSubroleAttribute] as? String,
            rect: rect,
            window: target.cgFrame,
            appKind: target.appKind,
            webAreaDepth: nil
        ) == nil else {
            return
        }

        if slot.window == nil {
            slot.window = axWindow(for: target)
        }
        adopt(focused, into: &slot, target: target, now: now)
        slots[target.windowNumber] = slot
        DebugLog.log("Adopted focused input box in \(target.appKind.rawValue) window \(target.windowNumber): \(rect)")
    }

    private struct Visit {
        let element: AXUIElement
        let depth: Int
        /// Number of AXWebArea ancestors (1 = page, 2+ = inside an iframe / webview).
        let webAreaDepth: Int
    }

    /// Depth-first walk of the window's accessibility tree, limited to the lower part of the window. Candidates are
    /// ranked lowest-first and the first one that a hit test doesn't show to be hidden wins.
    private func discover(_ target: InputTarget, _ slot: inout Slot) -> AXUIElement? {
        if slot.window == nil {
            slot.window = axWindow(for: target)
        }
        guard let root = slot.window else {
            DebugLog.log("No AX window matches \(target.appKind.rawValue) window \(target.windowNumber)")
            return nil
        }

        var windowFrame = target.cgFrame
        if case .ok(let attrs) = AXQuery.attributes(root, Self.frameAttributes), let rect = AXQuery.rect(attrs) {
            windowFrame = rect
        }
        let band = Self.searchBand(of: windowFrame)

        let started = CACurrentMediaTime()
        var stack = [Visit(element: root, depth: 0, webAreaDepth: 0)]
        var visited = 0
        var sawWebArea = false
        var exhausted = false
        var candidates: [Candidate] = []

        while let visit = stack.popLast() {
            visited += 1
            if visited > Self.discoveryNodeBudget || CACurrentMediaTime() - started > Self.discoveryTimeBudget {
                exhausted = true
                break
            }
            guard case .ok(let attrs) = AXQuery.attributes(visit.element, Self.discoveryAttributes) else {
                continue
            }
            let role = attrs[kAXRoleAttribute] as? String ?? ""
            let rect = AXQuery.rect(attrs)

            if Self.textRoles.contains(role) {
                if let rect,
                   rejection(
                       visit.element,
                       role: role,
                       subrole: attrs[kAXSubroleAttribute] as? String,
                       rect: rect,
                       window: windowFrame,
                       appKind: target.appKind,
                       webAreaDepth: visit.webAreaDepth
                   ) == nil {
                    candidates.append(Candidate(element: visit.element, rect: rect))
                }
                continue
            }
            if role == "AXWebArea" {
                sawWebArea = true
            }
            if Self.opaqueRoles.contains(role) || visit.depth >= 80 {
                continue
            }
            if let rect, rect.width >= 1, rect.height >= 1, !rect.intersects(band) {
                continue
            }
            let children = AXQuery.elements(attrs[kAXChildrenAttribute])
            let childWebDepth = visit.webAreaDepth + (role == "AXWebArea" ? 1 : 0)
            for child in children.reversed() {
                stack.append(Visit(element: child, depth: visit.depth + 1, webAreaDepth: childWebDepth))
            }
        }

        candidates.sort { Self.isBetter($0.rect, than: $1.rect) }
        let chosen = candidates.first
        // Logged only: Chromium answers hit tests from approximate bounds, too unreliable to reject a box on.
        if let chosen, DebugLog.isEnabled {
            let verdict = visibility(
                of: chosen.element,
                text: chosen.rect,
                pid: target.pid,
                ancestors: ancestors(of: chosen.element, levels: 4)
            )
            DebugLog.log("Hit test of chosen box: \(verdict.rawValue)")
        }

        let elapsed = Int((CACurrentMediaTime() - started) * 1000)
        DebugLog.log("Discovery in \(target.appKind.rawValue) window \(target.windowNumber): \(visited) nodes, \(elapsed) ms\(exhausted ? " (budget hit)" : ""), webArea=\(sawWebArea), candidates=\(candidates.count), chose=\(chosen.map { "\($0.rect)" } ?? "nothing")")

        if target.usesChromium, chosen == nil {
            noteMissingWebContent(pid: target.pid, sawWebArea: sawWebArea)
        }
        return chosen?.element
    }

    private static func searchBand(of window: CGRect) -> CGRect {
        CGRect(
            x: window.minX,
            y: window.minY + window.height * 0.35,
            width: window.width,
            height: window.height * 0.65
        )
    }

    /// Prefer the lowest box (chat inputs are docked at the bottom), then the widest.
    private static func isBetter(_ box: CGRect, than other: CGRect) -> Bool {
        if abs(box.maxY - other.maxY) > 4 {
            return box.maxY > other.maxY
        }
        return box.width > other.width
    }

    /// nil when the element qualifies as a chat input box, otherwise the reason it doesn't.
    private func rejection(
        _ element: AXUIElement,
        role: String,
        subrole: String?,
        rect: CGRect,
        window: CGRect,
        appKind: TargetAppKind,
        webAreaDepth: Int?
    ) -> String? {
        guard Self.textRoles.contains(role) else { return "role \(role)" }
        if let subrole, Self.rejectedSubroles.contains(subrole) {
            return "subrole \(subrole)"
        }
        if let reason = Self.lookRejection(shownPart(of: element, text: rect), in: window) {
            return reason
        }
        if let classes = AXQuery.value(element, "AXDOMClassList") as? [String],
           let hit = classes.first(where: { Self.rejectedClasses.contains($0) }) {
            return "class \(hit)"
        }
        if appKind.inputBoxLivesInWebview {
            let depth = webAreaDepth ?? countWebAreaAncestors(of: element)
            if depth < 2 {
                return "not inside a webview (web area depth \(depth))"
            }
            if isParked(webviewInfo(of: element).webAreas, window: window) {
                return "in a hidden VS Code tab"
            }
        }
        return nil
    }

    /// Walks up from `element` through VS Code's webview frames.
    /// - webAreas: the web areas above it except the outermost one (VS Code's own workbench page), i.e. the
    ///   webview documents of the extension the box belongs to.
    /// - title: the extension's name, which VS Code puts on the webview's frame ("Claude Code", "Antigravity"…).
    private func webviewInfo(of element: AXUIElement) -> (webAreas: [AXUIElement], title: String?) {
        var webAreas: [AXUIElement] = []
        var title: String?
        var current = AXQuery.element(AXQuery.value(element, kAXParentAttribute))
        var hops = 0
        while let node = current, hops < 48 {
            hops += 1
            guard case .ok(let attrs) = AXQuery.attributes(
                node, [kAXRoleAttribute, kAXParentAttribute, kAXDescriptionAttribute, "AXDOMIdentifier"]) else { break }
            let role = attrs[kAXRoleAttribute] as? String ?? ""
            if role == kAXWindowRole || role == kAXApplicationRole { break }
            if role == "AXWebArea" {
                webAreas.append(node)
            }
            if title == nil, (attrs["AXDOMIdentifier"] as? String) == "active-frame",
               let description = attrs[kAXDescriptionAttribute] as? String, !description.isEmpty {
                title = description
            }
            current = AXQuery.element(attrs[kAXParentAttribute])
        }
        return (Array(webAreas.dropLast()), title)
    }

    /// VS Code keeps the webviews of hidden tabs (Claude Code while Antigravity is shown, …) in the accessibility
    /// tree, with all their content, but parks them at the window's top-left corner. A visible webview can never
    /// start there: the title bar is above it.
    private func isParked(_ webAreas: [AXUIElement], window: CGRect) -> Bool {
        for webArea in webAreas {
            guard case .ok(let attrs) = AXQuery.attributes(webArea, Self.frameAttributes),
                  let rect = AXQuery.rect(attrs) else { continue }
            if abs(rect.minX - window.minX) < 3 && abs(rect.minY - window.minY) < 3 {
                return true
            }
        }
        return false
    }

    private enum Visibility: String {
        case visible
        case covered
        case unknown
    }

    /// Hit-tests a point inside the text area. `covered` only on clear evidence: the app reports a different
    /// widget there (e.g. the visible VS Code tab while this one is hidden). The left part of the box is used
    /// because the pets sit on its right end.
    private func visibility(of element: AXUIElement, text: CGRect, pid: pid_t, ancestors: [AXUIElement]) -> Visibility {
        let point = CGPoint(x: text.minX + min(24, text.width * 0.25), y: text.midY)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(appElement(pid), Float(point.x), Float(point.y), &hit) == .success,
              var node = hit else {
            return .unknown
        }
        let family = [element] + ancestors
        for step in 0..<24 {
            if family.contains(where: { CFEqual($0, node) }) {
                return .visible
            }
            guard case .ok(let attrs) = AXQuery.attributes(node, [kAXRoleAttribute, kAXParentAttribute]) else {
                return .unknown
            }
            let role = attrs[kAXRoleAttribute] as? String ?? ""
            if role == kAXWindowRole || role == kAXApplicationRole {
                // Landing straight on the window/app says nothing; climbing up to it from another widget does.
                return step == 0 ? .unknown : .covered
            }
            guard let parent = AXQuery.element(attrs[kAXParentAttribute]) else {
                return .unknown
            }
            node = parent
        }
        return .unknown
    }

    private func ancestors(of element: AXUIElement, levels: Int) -> [AXUIElement] {
        var result: [AXUIElement] = []
        var current = AXQuery.element(AXQuery.value(element, kAXParentAttribute))
        while let node = current, result.count < levels {
            if (AXQuery.value(node, kAXRoleAttribute) as? String) == kAXWindowRole {
                break
            }
            result.append(node)
            current = AXQuery.element(AXQuery.value(node, kAXParentAttribute))
        }
        return result
    }

    /// The outermost ancestor that still hugs the text area: the visible bordered box with its header/toolbar.
    /// Codex names its bordered box, and the containers around that one also hold the "Work locally" row above it.
    private func boxContainer(of element: AXUIElement, text: CGRect) -> AXUIElement? {
        var best: AXUIElement?
        var shown = text
        var current = AXQuery.element(AXQuery.value(element, kAXParentAttribute))
        var hops = 0
        while let node = current, hops < 8 {
            hops += 1
            guard case .ok(let attrs) = AXQuery.attributes(
                node,
                [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXParentAttribute, "AXDOMClassList"]
            ) else {
                break
            }
            let role = attrs[kAXRoleAttribute] as? String ?? ""
            if role == "AXWebArea" || role == kAXWindowRole {
                break
            }
            if let rect = AXQuery.rect(attrs) {
                let clipped = Self.clip(shown, to: rect)
                guard Self.isPlausibleBox(rect, around: clipped) else { break }
                shown = clipped
                if let classes = attrs["AXDOMClassList"] as? [String],
                   classes.contains(where: { $0.hasPrefix(Self.borderedBoxClassPrefix) }) {
                    return node
                }
                if rect.minY < shown.minY - 3 || rect.maxY > shown.maxY + 3 || shown != text {
                    best = node
                }
            }
            current = AXQuery.element(attrs[kAXParentAttribute])
        }
        return best
    }

    private func countWebAreaAncestors(of element: AXUIElement) -> Int {
        var count = 0
        var current = AXQuery.element(AXQuery.value(element, kAXParentAttribute))
        var hops = 0
        while let node = current, hops < 100 {
            hops += 1
            guard case .ok(let attrs) = AXQuery.attributes(node, [kAXRoleAttribute, kAXParentAttribute]) else {
                break
            }
            if (attrs[kAXRoleAttribute] as? String) == "AXWebArea" {
                count += 1
            }
            current = AXQuery.element(attrs[kAXParentAttribute])
        }
        return count
    }

    /// Matches a Quartz window to its Accessibility element by frame.
    private func axWindow(for target: InputTarget) -> AXUIElement? {
        let windows = AXQuery.elements(AXQuery.value(appElement(target.pid), kAXWindowsAttribute))
        var best: (element: AXUIElement, score: CGFloat)?
        for window in windows {
            guard case .ok(let attrs) = AXQuery.attributes(window, Self.frameAttributes),
                  let rect = AXQuery.rect(attrs) else {
                continue
            }
            let overlap = rect.intersection(target.cgFrame)
            guard !overlap.isNull else { continue }
            let score = (overlap.width * overlap.height)
                / max(1, max(rect.width * rect.height, target.cgFrame.width * target.cgFrame.height))
            if score > 0.6, score > (best?.score ?? 0) {
                best = (window, score)
            }
        }
        return best?.element
    }

    private func appElement(_ pid: pid_t) -> AXUIElement {
        if let cached = appElements[pid] {
            return cached
        }
        let element = AXUIElementCreateApplication(pid)
        appElements[pid] = element
        return element
    }

    // MARK: - Electron

    /// Chromium-based apps (VS Code, Claude, ChatGPT, …) only build their web accessibility tree once an
    /// assistive client shows up.
    /// Recent Electron versions switch on a light "basic" mode as soon as a client reads the app's role, which
    /// is all we need and has no side effects.
    private func prepareElectronApp(_ pid: pid_t, now: TimeInterval) {
        var state = electron[pid] ?? ElectronState()
        guard !state.touched else { return }
        state.touched = true
        _ = AXQuery.value(appElement(pid), kAXRoleAttribute)
        state.readyAt = now + 0.4
        electron[pid] = state
    }

    /// Older Electron versions need the explicit AXManualAccessibility switch. Only flip it when the tree really
    /// stays empty, because VS Code then thinks a screen reader is running (it asks once; answering "No" keeps
    /// the editor unchanged).
    private func noteMissingWebContent(pid: pid_t, sawWebArea: Bool) {
        var state = electron[pid] ?? ElectronState()
        guard !sawWebArea, !state.flippedOn else {
            if sawWebArea {
                state.discoveriesWithoutWebContent = 0
            }
            electron[pid] = state
            return
        }
        state.discoveriesWithoutWebContent += 1
        if state.discoveriesWithoutWebContent >= 3 {
            let app = appElement(pid)
            let alreadyOn = (AXQuery.value(app, "AXManualAccessibility") as? Bool) ?? false
            if !alreadyOn,
               AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
                state.flippedOn = true
                state.readyAt = CACurrentMediaTime() + 0.8
                DebugLog.log("Enabled AXManualAccessibility for pid \(pid)")
            }
        }
        electron[pid] = state
    }

    private func restoreElectronApps(voiceOverRunning: Bool) {
        guard !electron.isEmpty else { return }
        if !voiceOverRunning {
            for (pid, state) in electron where state.flippedOn {
                AXUIElementSetAttributeValue(appElement(pid), "AXManualAccessibility" as CFString, kCFBooleanFalse)
                DebugLog.log("Restored AXManualAccessibility for pid \(pid)")
            }
        }
        electron.removeAll()
    }

    // MARK: - Diagnostics

    private var axCallsMark: (calls: Int, time: TimeInterval) = (0, CACurrentMediaTime())

    private func diagnosticsReport() -> String {
        lock.lock()
        let targets = sharedTargets
        let frontPID = sharedFrontPID
        let enabled = sharedEnabled
        lock.unlock()

        let now = CACurrentMediaTime()
        let rate = Double(AXQuery.calls - axCallsMark.calls) / max(0.001, now - axCallsMark.time)
        var out = "tracker: enabled=\(enabled) trusted=\(AXIsProcessTrusted()) frontPID=\(frontPID) targets=\(targets.count)"
            + String(format: " mode=%@ axCallsPerSecondSinceLastReport=%.1f\n", now < fastUntil ? "fast" : "steady", rate)
        for (pid, state) in electron {
            out += "electron pid \(pid): flippedOn=\(state.flippedOn) noWebContentCount=\(state.discoveriesWithoutWebContent)\n"
        }

        for target in targets {
            out += "\n==== \(target.appKind.rawValue) window \(target.windowNumber) pid \(target.pid) cg=\(fmt(target.cgFrame)) electron=\(target.usesChromium)\n"
            let slot = slots[target.windowNumber] ?? Slot()
            out += "slot: lostAt=\(slot.lostAt.map { String(format: "%.1f s ago", CACurrentMediaTime() - $0) } ?? "-") failures=\(slot.failures) geometry=\(slot.geometry.map { "\($0)" } ?? "nil")\n"
            if let element = slot.element {
                out += "tracked text element:\n" + describeChain(element, levels: 10, indent: "  ")
            }
            if let box = slot.box {
                out += "tracked box container: " + describe(box) + "\n"
            }

            out += "AX windows of pid:\n"
            for window in AXQuery.elements(AXQuery.value(appElement(target.pid), kAXWindowsAttribute)) {
                out += "  " + describe(window) + "\n"
            }
            if let focused = AXQuery.element(AXQuery.value(appElement(target.pid), kAXFocusedUIElementAttribute)) {
                out += "focused element chain:\n" + describeChain(focused, levels: 12, indent: "  ")
            }

            guard let root = slot.window ?? axWindow(for: target) else {
                out += "!! no AX window matched this Quartz window\n"
                continue
            }
            var windowFrame = target.cgFrame
            if case .ok(let attrs) = AXQuery.attributes(root, Self.frameAttributes), let rect = AXQuery.rect(attrs) {
                windowFrame = rect
            }
            out += "AX window frame: \(fmt(windowFrame))\n"
            out += walkReport(root: root, window: windowFrame, target: target)
        }
        out += "\n==== recent log\n" + DebugLog.recentLines().joined(separator: "\n") + "\n"
        return out
    }

    /// Full walk (generous budget, no band pruning) listing web areas and every text element with its verdict.
    private func walkReport(root: AXUIElement, window: CGRect, target: InputTarget) -> String {
        var out = ""
        let started = CACurrentMediaTime()
        var stack = [Visit(element: root, depth: 0, webAreaDepth: 0)]
        var visited = 0
        var textCount = 0
        while let visit = stack.popLast() {
            visited += 1
            if visited > 30000 || CACurrentMediaTime() - started > 8 {
                out += "!! walk stopped by budget\n"
                break
            }
            guard case .ok(let attrs) = AXQuery.attributes(visit.element, Self.discoveryAttributes) else { continue }
            let role = attrs[kAXRoleAttribute] as? String ?? ""
            let rect = AXQuery.rect(attrs)
            if role == "AXWebArea" {
                out += "web area depth \(visit.webAreaDepth + 1) at tree depth \(visit.depth): \(rect.map(fmt) ?? "?")\n"
            }
            if Self.textRoles.contains(role) {
                textCount += 1
                if textCount <= 60 {
                    let verdict: String
                    if let rect {
                        verdict = rejection(
                            visit.element,
                            role: role,
                            subrole: attrs[kAXSubroleAttribute] as? String,
                            rect: rect,
                            window: window,
                            appKind: target.appKind,
                            webAreaDepth: visit.webAreaDepth
                        ) ?? "CANDIDATE"
                    } else {
                        verdict = "no frame"
                    }
                    out += "TEXT #\(textCount) [\(verdict)] webDepth=\(visit.webAreaDepth) treeDepth=\(visit.depth)\n"
                    out += describeChain(visit.element, levels: 7, indent: "    ")
                    if let rect, verdict == "CANDIDATE" || rect.width >= 60 {
                        let ancestorsList = ancestors(of: visit.element, levels: 4)
                        out += "    hit test: \(visibility(of: visit.element, text: rect, pid: target.pid, ancestors: ancestorsList).rawValue)\n"
                        out += "    box container: \(boxContainer(of: visit.element, text: rect).map(describe) ?? "none")\n"
                    }
                }
                continue
            }
            if visit.depth >= 120 { continue }
            let childWebDepth = visit.webAreaDepth + (role == "AXWebArea" ? 1 : 0)
            for child in AXQuery.elements(attrs[kAXChildrenAttribute]).reversed() {
                stack.append(Visit(element: child, depth: visit.depth + 1, webAreaDepth: childWebDepth))
            }
        }
        out += "walk: \(visited) nodes, \(textCount) text elements, \(Int((CACurrentMediaTime() - started) * 1000)) ms\n"
        return out
    }

    private func describeChain(_ element: AXUIElement, levels: Int, indent: String) -> String {
        var out = ""
        var current: AXUIElement? = element
        var level = 0
        while let node = current, level < levels {
            out += indent + String(repeating: "  ", count: level) + describe(node) + "\n"
            current = AXQuery.element(AXQuery.value(node, kAXParentAttribute))
            level += 1
        }
        return out
    }

    private func describe(_ element: AXUIElement) -> String {
        let names = [
            kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute,
            kAXDescriptionAttribute, kAXTitleAttribute, kAXPlaceholderValueAttribute,
            "AXDOMIdentifier", "AXDOMClassList"
        ]
        guard case .ok(let attrs) = AXQuery.attributes(element, names) else { return "<unreadable>" }
        var parts: [String] = [attrs[kAXRoleAttribute] as? String ?? "?"]
        if let subrole = attrs[kAXSubroleAttribute] as? String { parts.append("(\(subrole))") }
        parts.append(AXQuery.rect(attrs).map(fmt) ?? "no-frame")
        for key in [kAXDescriptionAttribute, kAXTitleAttribute, kAXPlaceholderValueAttribute, "AXDOMIdentifier"] {
            if let value = attrs[key] as? String, !value.isEmpty {
                parts.append("\(key.replacingOccurrences(of: "AX", with: ""))=\"\(value.prefix(60))\"")
            }
        }
        if let classes = attrs["AXDOMClassList"] as? [String], !classes.isEmpty {
            parts.append("class=\(classes.prefix(6).joined(separator: "."))")
        }
        return parts.joined(separator: " ")
    }

    private func fmt(_ rect: CGRect) -> String {
        String(format: "(%.0f,%.0f %.0fx%.0f)", rect.minX, rect.minY, rect.width, rect.height)
    }
}

// MARK: - Accessibility helpers

private enum AXQuery {
    enum Result {
        case ok([String: AnyObject])
        case invalid
        case failed
    }

    /// Fetches several attributes in one IPC round trip. Attributes the element lacks are simply absent.
    /// Round trips made so far (worker queue), for the diagnostics report.
    static var calls = 0

    static func attributes(_ element: AXUIElement, _ names: [String]) -> Result {
        calls += 1
        var raw: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(
            element,
            names as CFArray,
            AXCopyMultipleAttributeOptions(rawValue: 0),
            &raw
        )
        if error == .invalidUIElement {
            return .invalid
        }
        guard error == .success, let values = raw as? [AnyObject], values.count == names.count else {
            return .failed
        }

        var result: [String: AnyObject] = [:]
        var sawInvalid = false
        for (name, value) in zip(names, values) {
            if CFGetTypeID(value) == AXValueGetTypeID() {
                let axValue = value as! AXValue
                if AXValueGetType(axValue) == .axError {
                    var code = AXError.success
                    if AXValueGetValue(axValue, .axError, &code), code == .invalidUIElement {
                        sawInvalid = true
                    }
                    continue
                }
            }
            result[name] = value
        }
        if result.isEmpty && sawInvalid {
            return .invalid
        }
        return .ok(result)
    }

    static func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
        calls += 1
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    static func element(_ object: AnyObject?) -> AXUIElement? {
        guard let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        return (object as! AXUIElement)
    }

    static func elements(_ object: AnyObject?) -> [AXUIElement] {
        guard let array = object as? [AnyObject] else { return [] }
        return array.compactMap { element($0) }
    }

    static func rect(_ attrs: [String: AnyObject]) -> CGRect? {
        guard let positionValue = attrs[kAXPositionAttribute],
              let sizeValue = attrs[kAXSizeAttribute],
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }
}

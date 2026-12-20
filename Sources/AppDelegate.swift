import AppKit
import ApplicationServices
import Foundation
import QuartzCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let tracker = WindowTracker()
    private let inputTracker = InputBoxTracker()
    private let rightClickTap = RightClickTap()

    /// One panel per target window. A panel outlives its window's disappearance for a while so that
    /// minimise/restore, hiding and Space switches reuse it instead of tearing it down and rebuilding.
    private var panels: [Int: PetPanel] = [:]
    /// Latest geometry of every target window currently on screen.
    private var windows: [Int: TrackedWindow] = [:]

    // MARK: Scheduling
    //
    // Idle: one full window scan 10x per second (~2 ms each).
    // Motion (window drag/resize, input box change, fades): 60 Hz using a cheap per-window frame query.
    // Transition (clicks, app / Space switches): full scans every frame for a moment, so occlusion reacts at once.

    private static let idleInterval: TimeInterval = 1.0 / 10.0
    private static let activeInterval: TimeInterval = 1.0 / 60.0
    private static let fullScanInterval: TimeInterval = 1.0 / 10.0
    /// With no pets on screen nothing needs hiding in a hurry: app switches, Space changes and clicks still
    /// trigger an immediate scan, so the regular scan can slow down.
    private static let emptyScanInterval: TimeInterval = 1.0 / 4.0
    private static let motionHold: TimeInterval = 0.4
    private static let panelRetention: TimeInterval = 30
    /// Pets of a window that comes back (un-minimise, Space switch) wait for its animation to finish.
    private static let reappearDelay: TimeInterval = 0.25
    private static let newWindowDelay: TimeInterval = 0.12

    private var timer: Timer?
    private var timerInterval: TimeInterval = 0
    private var lastTick: TimeInterval = CACurrentMediaTime()
    private var nextFullScan: TimeInterval = 0
    private var motionUntil: TimeInterval = 0
    private var transitionUntil: TimeInterval = 0
    private var lastStateRefresh: TimeInterval = 0
    private var lastVoiceOverCheck: TimeInterval = -.infinity
    private var voiceOverRunning = false
    private var hasScanned = false
    private var mouseMonitor: Any?
    private var terminationSignal: DispatchSourceSignal?
    private var diagnosticsSignal: DispatchSourceSignal?

    private var lastTapAttempt: TimeInterval = -.infinity
    private var optionHeldSince: TimeInterval?
    private var isDragModeActive: Bool = false

    // Menu references for live checkmarks
    private var pauseItem: NSMenuItem!
    private var multiModeItem: NSMenuItem!
    private var frontModeItem: NSMenuItem!
    private var hoverFadeItem: NSMenuItem!
    private var showUsageItem: NSMenuItem!
    private var agentItems: [AgentKind: NSMenuItem] = [:]
    private var testItems: [(AgentKind, NSMenuItem)] = []
    private var lastEnabledAgents = Preferences.shared.enabledAgents
    private var followInputItem: NSMenuItem!
    private var grantAccessItem: NSMenuItem!
    private var diagnosticsItem: NSMenuItem!
    private var antigravityItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!
    private var sizeItems: [PetSizePreset: NSMenuItem] = [:]

    private let launchAgentLabel = "com.bhgfpmk.ai-desk-pet"

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupMenuBar()

        Preferences.shared.onChange = { [weak self] in
            self?.applyEnabledAgents()
            self?.refreshMenuCheckmarks()
            self?.refreshSpriteStates()
            self?.beginTransition(0.3)
        }

        HookStateStore.shared.onStateUpdated = { [weak self] in
            self?.refreshSpriteStates()
        }

        inputTracker.onGeometryChanged = { [weak self] in
            self?.markMotion()
        }

        QuotaStore.shared.onChange = { [weak self] in
            self?.refreshSpriteStates()
        }
        QuotaStore.shared.start()

        rightClickTap.hitTest = { [weak self] point in
            self?.pet(at: point) != nil
        }
        rightClickTap.onRightClick = { [weak self] point in
            self?.showPetMenu(at: point)
        }

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let workspaceEvents: [Notification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification
        ]
        for name in workspaceEvents {
            workspaceCenter.addObserver(self, selector: #selector(handleWorkspaceChange), name: name, object: nil)
        }
        workspaceCenter.addObserver(
            self,
            selector: #selector(handleApplicationTerminated(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWorkspaceChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        // Clicks and drags anywhere are the moments windows get raised, minimised, restored or moved:
        // react to them immediately instead of waiting for the next idle scan. (Mouse monitoring needs no permission.)
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged]
        ) { [weak self] event in
            if event.type == .leftMouseDragged {
                self?.markMotion()
            } else {
                self?.beginTransition(0.3)
            }
        }

        // `kill` / logout send SIGTERM: quit through AppKit so Electron apps get their accessibility state back.
        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termination.setEventHandler {
            NSApp.terminate(nil)
        }
        termination.resume()
        terminationSignal = termination

        // `kill -USR1 <pid>` saves a diagnostics report, same as the menu item
        signal(SIGUSR1, SIG_IGN)
        let diagnostics = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        diagnostics.setEventHandler { [weak self] in
            self?.saveDiagnostics()
        }
        diagnostics.resume()
        diagnosticsSignal = diagnostics

        inputTracker.start()
        ensureRightClickTap(now: CACurrentMediaTime())
        beginTransition(0.3)
        tick()
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        rightClickTap.stop()
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
        }
        inputTracker.shutdown(voiceOverRunning: NSWorkspace.shared.isVoiceOverEnabled)
        for panel in panels.values {
            panel.orderOut(nil)
        }
        panels.removeAll()
    }

    @objc private func handleWorkspaceChange() {
        beginTransition(0.35)
        tick()
    }

    @objc private func handleApplicationTerminated(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            tracker.forget(pid: app.processIdentifier)
            inputTracker.forget(pid: app.processIdentifier)
        }
        beginTransition(0.35)
    }

    // MARK: - Scheduling

    private func setTimerInterval(_ interval: TimeInterval) {
        guard timer == nil || abs(interval - timerInterval) > 0.0001 else { return }
        timer?.invalidate()
        timerInterval = interval
        let newTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        newTimer.tolerance = interval * 0.1
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    /// Full z-order scans every frame for a short while.
    private func beginTransition(_ duration: TimeInterval) {
        let now = CACurrentMediaTime()
        transitionUntil = max(transitionUntil, now + duration)
        nextFullScan = 0
        setTimerInterval(Self.activeInterval)
        inputTracker.nudge()
    }

    /// Something is moving: follow it at display rate.
    private func markMotion() {
        motionUntil = max(motionUntil, CACurrentMediaTime() + Self.motionHold)
        setTimerInterval(Self.activeInterval)
        inputTracker.nudge()
    }

    // MARK: - Tick

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(1.0 / 30.0, max(0, now - lastTick))
        lastTick = now

        updateOptionDragMode(now: now)

        let petsShown = panels.values.contains { $0.isVisible || $0.wantsVisible }
        if now >= nextFullScan || now < transitionUntil {
            fullScan(now: now)
            nextFullScan = now + (petsShown ? Self.fullScanInterval : Self.emptyScanInterval)
        } else if now < motionUntil {
            refreshWindowFrames(now: now)
        }

        layoutPanels(now: now)
        updateHoverFade()

        var animating = false
        for panel in panels.values {
            if panel.step(dt: dt) {
                animating = true
            }
            if panel.revealAt > now {
                animating = true
            }
        }
        reapPanels(now: now)

        let active = animating || isDragModeActive || now < motionUntil || now < transitionUntil
        setTimerInterval(active ? Self.activeInterval : (petsShown ? Self.idleInterval : Self.emptyScanInterval))
    }

    private func fullScan(now: TimeInterval) {
        HookStateStore.shared.pollIfNeeded()
        // `done` and `working` expire with time, so re-evaluate a few times per second
        if now - lastStateRefresh > 0.25 {
            lastStateRefresh = now
            refreshSpriteStates()
        }
        if now - lastVoiceOverCheck > 3 {
            lastVoiceOverCheck = now
            voiceOverRunning = NSWorkspace.shared.isVoiceOverEnabled
        }
        ensureRightClickTap(now: now)

        let prefs = Preferences.shared
        if prefs.isPaused {
            windows.removeAll()
            // Pausing only idles the tracker; it is not the same as switching the feature off
            inputTracker.configure(
                targets: [],
                frontmostPID: -1,
                enabled: prefs.followInputBox,
                voiceOverRunning: voiceOverRunning
            )
            return
        }

        let petHeight = prefs.sizePreset.height
        let scanned = tracker.scanWindows(
            displayMode: prefs.displayMode,
            enableAntigravity: prefs.enableAntigravityApp
        ).filter { !$0.appKind.shownAgents.isEmpty }

        var seen = Set<Int>()
        for win in scanned {
            seen.insert(win.windowNumber)
            if let previous = windows[win.windowNumber], previous.frame != win.frame {
                markMotion()
            }
            windows[win.windowNumber] = win

            if let existing = panels[win.windowNumber], existing.appKind == win.appKind,
               existing.agents == win.appKind.shownAgents {
                if let since = existing.missingSince {
                    // The window is back (restored, unhidden, Space switched back): reuse the panel
                    existing.missingSince = nil
                    existing.lastWindowFrame = nil
                    if now - since > 0.15 {
                        existing.revealAt = now + Self.reappearDelay
                    }
                }
            } else {
                panels[win.windowNumber]?.orderOut(nil)
                let panel = makePanel(windowNumber: win.windowNumber, appKind: win.appKind, petHeight: petHeight)
                panel.revealAt = hasScanned ? now + Self.newWindowDelay : now
                panels[win.windowNumber] = panel
            }
        }

        for (number, panel) in panels where !seen.contains(number) {
            windows.removeValue(forKey: number)
            if panel.missingSince == nil {
                panel.missingSince = now
            }
        }
        hasScanned = true

        inputTracker.configure(
            targets: windows.values.map {
                InputTarget(
                    windowNumber: $0.windowNumber,
                    pid: $0.pid,
                    appKind: $0.appKind,
                    cgFrame: $0.cgFrame,
                    usesChromium: $0.usesChromium
                )
            },
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1,
            enabled: prefs.followInputBox,
            voiceOverRunning: voiceOverRunning
        )
    }

    /// Cheap 60 Hz refresh of the windows that currently show pets.
    private func refreshWindowFrames(now: TimeInterval) {
        let numbers = windows.keys.filter { number in
            guard let panel = panels[number] else { return false }
            return panel.isVisible || panel.wantsVisible
        }
        guard !numbers.isEmpty else { return }

        for (number, latest) in tracker.currentFrames(for: Array(numbers)) {
            guard var win = windows[number], win.frame != latest.frame else { continue }
            win.frame = latest.frame
            win.cgFrame = latest.cgFrame
            windows[number] = win
            motionUntil = max(motionUntil, now + Self.motionHold)
        }
    }

    private func layoutPanels(now: TimeInterval, forceSnap: Bool = false) {
        let prefs = Preferences.shared
        let petHeight = prefs.sizePreset.height
        let inputGeometry = (prefs.followInputBox && !prefs.isPaused) ? inputTracker.currentGeometry() : [:]

        for (number, panel) in panels {
            guard !prefs.isPaused, let win = windows[number] else {
                panel.wantsVisible = false
                continue
            }

            let petSize = PetSpriteView.requiredSize(for: panel.agents, petHeight: petHeight)
            let seatHeight = PetSpriteView.seatHeight(for: panel.agents, petHeight: petHeight)
            var target: NSRect
            if let geometry = inputGeometry[number] {
                target = WindowTracker.petFrame(
                    onInputBox: geometry.rect(in: win.frame),
                    petSize: petSize,
                    seatHeight: seatHeight,
                    anchor: prefs.inputAnchor(for: win.appKind, host: geometry.host)
                )
                // A chat docked near the window's left edge (or a narrow sidebar) must not push them out of it
                if !isDragModeActive, target.width <= win.frame.width {
                    target.origin.x = min(max(target.minX, win.frame.minX), win.frame.maxX - target.width)
                }
                panel.anchoredToInput = true
                panel.inputHost = geometry.host
            } else {
                target = WindowTracker.petFrame(
                    for: win.frame,
                    petSize: petSize,
                    seatHeight: seatHeight,
                    anchor: prefs.anchor(for: win.appKind)
                )
                panel.anchoredToInput = false
            }

            // Both seats hang off the window's bottom-right corner, so moving that corner moves the seat 1:1.
            var glue = CGVector.zero
            if let last = panel.lastWindowFrame {
                glue = CGVector(dx: win.frame.maxX - last.maxX, dy: win.frame.minY - last.minY)
            }
            panel.lastWindowFrame = win.frame
            panel.setTargetFrame(target, glue: glue, snap: forceSnap || isDragModeActive)

            let occluded = WindowTracker.isRectOccluded(target, by: win.occluders)
            panel.wantsVisible = !occluded && now >= panel.revealAt
        }
    }

    private func reapPanels(now: TimeInterval) {
        let expired = panels.filter { _, panel in
            guard let since = panel.missingSince else { return false }
            return now - since > Self.panelRetention && !panel.isVisible
        }
        for (number, panel) in expired {
            panel.orderOut(nil)
            panels.removeValue(forKey: number)
        }
    }

    private func updateOptionDragMode(now: TimeInterval) {
        let flags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isPureOption = (flags == .option)

        if isPureOption {
            if optionHeldSince == nil {
                optionHeldSince = now
            }
            // Wait 180ms before showing drag guides so quick Option+Space shortcuts never flash
            if !isDragModeActive, let since = optionHeldSince, (now - since) >= 0.18 {
                isDragModeActive = true
                for panel in panels.values {
                    panel.setDragMode(true)
                }
            }
        } else {
            optionHeldSince = nil
            if isDragModeActive {
                isDragModeActive = false
                for panel in panels.values {
                    panel.setDragMode(false)
                }
            }
        }
    }

    private func updateHoverFade() {
        let fadeEnabled = Preferences.shared.hoverFadeEnabled && !isDragModeActive
        let mouse = NSEvent.mouseLocation

        for panel in panels.values {
            let hovered = fadeEnabled && panel.isVisible && panel.frame.contains(mouse)
            panel.hoverTarget = hovered ? 0.24 : 1.0
        }
    }

    private func makePanel(windowNumber: Int, appKind: TargetAppKind, petHeight: CGFloat) -> PetPanel {
        let panel = PetPanel(windowNumber: windowNumber, appKind: appKind, petHeight: petHeight)
        panel.setDragMode(isDragModeActive)

        panel.spriteView.onDragDelta = { [weak self, weak panel] dx, dy in
            guard let self = self, let panel = panel else { return }
            let prefs = Preferences.shared
            // Moving right decreases offsetFromRight; moving up raises the seat
            if panel.anchoredToInput {
                var anchor = prefs.inputAnchor(for: appKind, host: panel.inputHost)
                anchor.offsetFromRight -= dx
                anchor.offsetFromTop += dy
                prefs.setInputAnchor(anchor, for: appKind, host: panel.inputHost)
            } else {
                var anchor = prefs.anchor(for: appKind)
                anchor.offsetFromRight -= dx
                anchor.offsetFromBottom += dy
                prefs.setAnchor(anchor, for: appKind)
            }
            self.layoutPanels(now: CACurrentMediaTime(), forceSnap: true)
        }

        panel.spriteView.onDragEnded = { [weak self] in
            self?.beginTransition(0.2)
        }

        refreshSpriteStates(for: panel)
        return panel
    }

    private func refreshSpriteStates() {
        for panel in panels.values {
            refreshSpriteStates(for: panel)
        }
    }

    private func refreshSpriteStates(for panel: PetPanel) {
        let date = Date()
        let now = date.timeIntervalSince1970
        let prefs = Preferences.shared
        var states: [AgentKind: PetState] = [:]
        var indicators: [AgentKind: QuotaIndicator] = [:]
        for agent in panel.agents {
            states[agent] = HookStateStore.shared.effectiveState(for: agent, now: now)
            indicators[agent] = prefs.showUsageOnPets ? QuotaStore.shared.indicator(for: agent, now: date) : QuotaIndicator.none
        }
        panel.spriteView.update(
            petHeight: prefs.sizePreset.height,
            states: states,
            indicators: indicators,
            dragMode: isDragModeActive
        )
    }

    // MARK: - Right-click menu on a pet

    /// The right-click tap needs the Accessibility permission, which may be granted while the app runs.
    private func ensureRightClickTap(now: TimeInterval) {
        guard !rightClickTap.isRunning, now - lastTapAttempt > 2 else { return }
        lastTapAttempt = now
        guard AXIsProcessTrusted() else { return }
        rightClickTap.start()
    }

    /// The pet under a screen point, if any (AppKit screen coordinates).
    private func pet(at point: NSPoint) -> AgentKind? {
        for panel in panels.values where panel.isVisible && panel.alphaValue > 0.05 && panel.frame.contains(point) {
            let local = NSPoint(x: point.x - panel.frame.minX, y: point.y - panel.frame.minY)
            if let agent = panel.spriteView.agent(at: local) {
                return agent
            }
        }
        return nil
    }

    private func showPetMenu(at point: NSPoint) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for row in QuotaMenu.rows() {
            menu.addItem(row)
        }
        menu.addItem(.separator())
        let refresh = NSMenuItem(title: "Refresh Usage", action: #selector(refreshUsage), keyEquivalent: "")
        refresh.target = self
        menu.addItem(refresh)
        let pause = NSMenuItem(title: "Hide Pets (Pause)", action: #selector(togglePause), keyEquivalent: "")
        pause.target = self
        menu.addItem(pause)
        menu.popUp(positioning: nil, at: point, in: nil)
    }

    @objc private func refreshUsage() {
        QuotaStore.shared.refresh(force: true)
    }

    // MARK: - Menu Bar UI

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            if let symbol = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "AI Desk Pet") {
                symbol.isTemplate = true
                button.image = symbol
            } else {
                button.title = "✦"
            }
            button.toolTip = "AI Desk Pet"
        }

        let menu = NSMenu()

        // Usage rows are inserted here each time the menu opens (see refreshUsageRows)
        let usageSeparator = NSMenuItem.separator()
        usageSeparator.tag = QuotaMenu.rowTag
        menu.addItem(usageSeparator)

        pauseItem = NSMenuItem(title: "Hide Pets (Pause)", action: #selector(togglePause), keyEquivalent: "p")
        pauseItem.keyEquivalentModifierMask = [.command, .option]
        pauseItem.target = self
        menu.addItem(pauseItem)

        menu.addItem(.separator())

        let modeHeader = NSMenuItem(title: "Display Mode", action: nil, keyEquivalent: "")
        modeHeader.isEnabled = false
        menu.addItem(modeHeader)

        multiModeItem = NSMenuItem(title: "Multi-Window (Auto-Hide When Occluded)", action: #selector(selectMultiMode), keyEquivalent: "")
        multiModeItem.target = self
        menu.addItem(multiModeItem)

        frontModeItem = NSMenuItem(title: "Active Window Only", action: #selector(selectFrontMode), keyEquivalent: "")
        frontModeItem.target = self
        menu.addItem(frontModeItem)

        menu.addItem(.separator())

        let sizeMenu = NSMenu()
        for preset in PetSizePreset.allCases {
            let item = NSMenuItem(title: preset.label, action: #selector(selectSize(_:)), keyEquivalent: "")
            item.representedObject = preset.rawValue
            item.target = self
            sizeMenu.addItem(item)
            sizeItems[preset] = item
        }
        let sizeParent = NSMenuItem(title: "Pet Size", action: nil, keyEquivalent: "")
        sizeParent.submenu = sizeMenu
        menu.addItem(sizeParent)

        hoverFadeItem = NSMenuItem(title: "Fade on Hover", action: #selector(toggleHoverFade), keyEquivalent: "")
        hoverFadeItem.target = self
        menu.addItem(hoverFadeItem)

        let petsMenu = NSMenu()
        for agent in AgentKind.allCases {
            let item = NSMenuItem(title: agent.menuTitle, action: #selector(toggleAgent(_:)), keyEquivalent: "")
            item.representedObject = agent.rawValue
            item.target = self
            petsMenu.addItem(item)
            agentItems[agent] = item
        }
        petsMenu.addItem(.separator())
        let petsHint = NSMenuItem(title: "A pet that is off also stops reading her usage", action: nil, keyEquivalent: "")
        petsHint.isEnabled = false
        petsMenu.addItem(petsHint)
        let petsParent = NSMenuItem(title: "Pets", action: nil, keyEquivalent: "")
        petsParent.submenu = petsMenu
        menu.addItem(petsParent)

        showUsageItem = NSMenuItem(title: "Show Usage on Pets", action: #selector(toggleShowUsage), keyEquivalent: "")
        showUsageItem.target = self
        menu.addItem(showUsageItem)

        followInputItem = NSMenuItem(title: "Follow Chat Input Box", action: #selector(toggleFollowInput), keyEquivalent: "")
        followInputItem.target = self
        menu.addItem(followInputItem)

        grantAccessItem = NSMenuItem(title: "Grant Accessibility Access…", action: #selector(requestAccessibility), keyEquivalent: "")
        grantAccessItem.target = self
        grantAccessItem.indentationLevel = 1
        menu.addItem(grantAccessItem)

        antigravityItem = NSMenuItem(title: "Also Show on Antigravity App", action: #selector(toggleAntigravity), keyEquivalent: "")
        antigravityItem.target = self
        menu.addItem(antigravityItem)

        menu.addItem(.separator())

        let dragHint = NSMenuItem(title: "Tip: Hold ⌥ Option to Drag & Reposition", action: nil, keyEquivalent: "")
        dragHint.isEnabled = false
        menu.addItem(dragHint)

        let resetSeats = NSMenuItem(title: "Reset All Positions", action: #selector(resetSeats), keyEquivalent: "")
        resetSeats.target = self
        menu.addItem(resetSeats)

        menu.addItem(.separator())

        // Test animations submenu
        let testMenu = NSMenu()
        for agent in AgentKind.allCases {
            let workItem = NSMenuItem(title: "\(agent.displayName): Working", action: #selector(triggerTestState(_:)), keyEquivalent: "")
            workItem.representedObject = "\(agent.rawValue):working"
            workItem.target = self
            testMenu.addItem(workItem)
            testItems.append((agent, workItem))

            let doneItem = NSMenuItem(title: "\(agent.displayName): Done / Alert", action: #selector(triggerTestState(_:)), keyEquivalent: "")
            doneItem.representedObject = "\(agent.rawValue):done"
            doneItem.target = self
            testMenu.addItem(doneItem)
            testItems.append((agent, doneItem))
        }
        testMenu.addItem(.separator())
        let idleAll = NSMenuItem(title: "Reset All to Idle", action: #selector(resetAllStates), keyEquivalent: "")
        idleAll.target = self
        testMenu.addItem(idleAll)

        // Preview the usage looks without using up a limit
        testMenu.addItem(.separator())
        let looks: [(QuotaLevel, String)] = [(.low, "Low Usage"), (.critical, "Almost Out"), (.exhausted, "Out of Usage")]
        for agent in AgentKind.allCases {
            for (level, name) in looks {
                let item = NSMenuItem(title: "\(agent.displayName): \(name)", action: #selector(previewUsageLook(_:)), keyEquivalent: "")
                item.representedObject = "\(agent.rawValue):\(level.rawValue)"
                item.target = self
                testMenu.addItem(item)
                testItems.append((agent, item))
            }
        }
        let realUsage = NSMenuItem(title: "Usage Looks: Back to Real Data", action: #selector(clearUsagePreviews), keyEquivalent: "")
        realUsage.target = self
        testMenu.addItem(realUsage)

        let testParent = NSMenuItem(title: "Test Animations", action: nil, keyEquivalent: "")
        testParent.submenu = testMenu
        menu.addItem(testParent)

        diagnosticsItem = NSMenuItem(title: "Save Input Box Diagnostics", action: #selector(saveDiagnostics), keyEquivalent: "")
        diagnosticsItem.target = self
        menu.addItem(diagnosticsItem)

        menu.addItem(.separator())

        launchAtLoginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLoginItem.target = self
        menu.addItem(launchAtLoginItem)

        let quitItem = NSMenuItem(title: "Quit AI Desk Pet", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        menu.delegate = self
        statusItem.menu = menu
        refreshMenuCheckmarks()
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshMenuCheckmarks()
        refreshUsageRows(in: menu)
    }

    /// Replaces the usage rows at the top of the menu bar menu with current numbers.
    private func refreshUsageRows(in menu: NSMenu) {
        for item in menu.items where item.tag == QuotaMenu.rowTag && !item.isSeparatorItem {
            menu.removeItem(item)
        }
        for (index, row) in QuotaMenu.rows().enumerated() {
            menu.insertItem(row, at: index)
        }
    }

    private func refreshMenuCheckmarks() {
        let prefs = Preferences.shared
        pauseItem.title = prefs.isPaused ? "Show Pets (Resume)" : "Hide Pets (Pause)"
        multiModeItem.state = prefs.displayMode == .multiWindow ? .on : .off
        frontModeItem.state = prefs.displayMode == .frontmostOnly ? .on : .off
        hoverFadeItem.state = prefs.hoverFadeEnabled ? .on : .off
        showUsageItem.state = prefs.showUsageOnPets ? .on : .off
        for (agent, item) in agentItems {
            item.state = prefs.isAgentEnabled(agent) ? .on : .off
        }
        for (agent, item) in testItems {
            item.isHidden = !prefs.isAgentEnabled(agent)
        }
        let trusted = AXIsProcessTrusted()
        followInputItem.state = prefs.followInputBox ? .on : .off
        followInputItem.title = (prefs.followInputBox && !trusted)
            ? "Follow Chat Input Box (needs Accessibility)"
            : "Follow Chat Input Box"
        grantAccessItem.isHidden = trusted || !prefs.followInputBox
        antigravityItem.state = prefs.enableAntigravityApp ? .on : .off
        launchAtLoginItem.state = isLaunchAgentInstalled() ? .on : .off

        for (preset, item) in sizeItems {
            item.state = (prefs.sizePreset == preset) ? .on : .off
        }
    }

    // MARK: - Actions

    @objc private func togglePause() {
        Preferences.shared.isPaused.toggle()
    }

    @objc private func selectMultiMode() {
        Preferences.shared.displayMode = .multiWindow
    }

    @objc private func selectFrontMode() {
        Preferences.shared.displayMode = .frontmostOnly
    }

    @objc private func selectSize(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String,
           let preset = PetSizePreset(rawValue: raw) {
            Preferences.shared.sizePreset = preset
        }
    }

    @objc private func toggleHoverFade() {
        Preferences.shared.hoverFadeEnabled.toggle()
    }

    @objc private func toggleShowUsage() {
        Preferences.shared.showUsageOnPets.toggle()
    }

    @objc private func toggleAgent(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let agent = AgentKind(rawValue: raw) else { return }
        let prefs = Preferences.shared
        prefs.setAgent(agent, enabled: !prefs.isAgentEnabled(agent))
    }

    /// Rebuilds the rows of pets right away when one is switched on or off, and tells the usage readers.
    private func applyEnabledAgents() {
        let enabled = Preferences.shared.enabledAgents
        guard enabled != lastEnabledAgents else { return }
        lastEnabledAgents = enabled
        QuotaStore.shared.setEnabledAgents(enabled)
        nextFullScan = 0
        tick()
    }

    @objc private func previewUsageLook(_ sender: NSMenuItem) {
        guard let spec = sender.representedObject as? String else { return }
        let parts = spec.split(separator: ":")
        guard parts.count == 2,
              let agent = AgentKind(rawValue: String(parts[0])),
              let raw = Int(parts[1]),
              let level = QuotaLevel(rawValue: raw) else { return }
        QuotaStore.shared.setPreviewLevel(level, for: agent)
    }

    @objc private func clearUsagePreviews() {
        QuotaStore.shared.clearPreviews()
    }

    @objc private func toggleFollowInput() {
        Preferences.shared.followInputBox.toggle()
    }

    @objc private func requestAccessibility() {
        // Registers the app in System Settings › Privacy & Security › Accessibility and shows the system prompt
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Writes ~/.ai-desk-pet/diagnostics-<time>.txt describing what the input box tracker sees right now.
    @objc private func saveDiagnostics() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ai-desk-pet/diagnostics-\(formatter.string(from: Date())).txt")

        let prefs = Preferences.shared
        let geometry = inputTracker.currentGeometry()
        var header = "AI Desk Pet diagnostics \(Date())\n"
        header += "accessibilityTrusted=\(AXIsProcessTrusted())\n"
        header += "followInputBox=\(prefs.followInputBox) size=\(prefs.sizePreset.rawValue) mode=\(prefs.displayMode.rawValue)\n"
        header += "rightClickTap=\(rightClickTap.isRunning) showUsageOnPets=\(prefs.showUsageOnPets)\n"
        for line in QuotaStore.shared.diagnosticsLines() {
            header += line + "\n"
        }
        for (number, win) in windows.sorted(by: { $0.key < $1.key }) {
            let input = geometry[number].map { "\($0.rect(in: win.frame))" } ?? "none"
            let panel = panels[number].map { "\($0.frame) anchoredToInput=\($0.anchoredToInput) visible=\($0.isVisible)" } ?? "none"
            header += "window \(number) \(win.appKind.rawValue) pid=\(win.pid) frame=\(win.frame) input=\(input) panel=\(panel)\n"
            let host = geometry[number]?.host
            header += "  anchors: window=\(prefs.anchor(for: win.appKind)) input=\(prefs.inputAnchor(for: win.appKind, host: host)) host=\(host ?? "-")\n"
        }

        diagnosticsItem.title = "Saving Diagnostics…"
        inputTracker.writeDiagnostics(header: header, to: url) { [weak self] ok in
            DispatchQueue.main.async {
                self?.diagnosticsItem.title = ok
                    ? "Save Input Box Diagnostics (saved ✓)"
                    : "Save Input Box Diagnostics (failed)"
                NSSound(named: ok ? "Glass" : "Basso")?.play()
            }
        }
    }

    @objc private func toggleAntigravity() {
        Preferences.shared.enableAntigravityApp.toggle()
    }

    @objc private func resetSeats() {
        Preferences.shared.resetAllAnchors()
    }

    @objc private func triggerTestState(_ sender: NSMenuItem) {
        guard let spec = sender.representedObject as? String else { return }
        let parts = spec.split(separator: ":")
        guard parts.count == 2,
              let agent = AgentKind(rawValue: String(parts[0])),
              let state = PetState(rawValue: String(parts[1])) else { return }
        HookStateStore.shared.setManualState(state, for: agent)
    }

    @objc private func resetAllStates() {
        HookStateStore.shared.resetAllToIdle()
    }

    @objc private func toggleLaunchAtLogin() {
        if isLaunchAgentInstalled() {
            uninstallLaunchAgent()
        } else {
            installLaunchAgent()
        }
        refreshMenuCheckmarks()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - LaunchAgent Helper

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    private func isLaunchAgentInstalled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    private func installLaunchAgent() {
        guard let exePath = Bundle.main.executablePath else { return }
        let dir = launchAgentURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "Label": launchAgentLabel,
            "ProgramArguments": [exePath],
            "RunAtLoad": true,
            "KeepAlive": false
        ]
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: launchAgentURL, options: .atomic)
        }
    }

    private func uninstallLaunchAgent() {
        try? FileManager.default.removeItem(at: launchAgentURL)
    }
}

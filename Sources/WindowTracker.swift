import AppKit
import CoreGraphics
import Foundation

struct TrackedWindow {
    let windowNumber: Int
    let pid: pid_t
    let appKind: TargetAppKind
    /// AppKit global coordinates (bottom-left origin).
    var frame: NSRect
    /// Quartz / Accessibility global coordinates (top-left origin).
    var cgFrame: CGRect
    /// Frames of the normal windows stacked in front of this one (AppKit coordinates).
    let occluders: [NSRect]
    let usesChromium: Bool
}

final class WindowTracker {
    private struct AppInfo {
        let bundleID: String?
        let usesChromium: Bool
    }

    private struct RawWindow {
        let number: Int
        let pid: pid_t
        let cgFrame: CGRect
        let frame: NSRect
    }

    private var appInfoCache: [pid_t: AppInfo] = [:]
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    /// Full scan: every on-screen window, in z-order, to find target windows and what covers them.
    func scanWindows(displayMode: DisplayMode, enableAntigravity: Bool) -> [TrackedWindow] {
        // Read as NSArray/NSDictionary: bridging the whole list to [[String: Any]] converted every key of every
        // window, a large part of the scan's cost. Only the few values needed are read below.
        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as NSArray? else {
            return []
        }

        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        guard primaryHeight > 0 else { return [] }

        // Normal-layer windows, front to back
        var stack: [RawWindow] = []
        for case let info as NSDictionary in rawList {
            guard let layer = (info[kCGWindowLayer] as? NSNumber)?.intValue,
                  layer == 0,
                  let pid = (info[kCGWindowOwnerPID] as? NSNumber)?.int32Value,
                  pid != ownPID,
                  let alpha = (info[kCGWindowAlpha] as? NSNumber)?.doubleValue,
                  alpha > 0.05,
                  let boundsDict = info[kCGWindowBounds] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict),
                  let windowNumber = (info[kCGWindowNumber] as? NSNumber)?.intValue else {
                continue
            }
            // Ignore tiny utility popups / invisible helper windows
            guard cgRect.width >= 320, cgRect.height >= 240 else {
                continue
            }
            stack.append(RawWindow(
                number: windowNumber,
                pid: pid,
                cgFrame: cgRect,
                frame: Self.appKitRect(fromQuartz: cgRect, primaryHeight: primaryHeight)
            ))
        }

        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
        var occluders: [NSRect] = []
        var results: [TrackedWindow] = []
        var pickedFrontmost = false

        for win in stack {
            // Every normal-layer visible window occludes the windows behind it
            defer { occluders.append(win.frame) }

            let info = appInfo(for: win.pid)
            guard let bundleID = info.bundleID,
                  let appKind = TargetAppKind.from(bundleIdentifier: bundleID),
                  appKind != .antigravity || enableAntigravity else {
                continue
            }

            // Open/Save panels, sheets and other dialogs are separate windows of the same app sitting on top of
            // the main window. Without this they would get a second set of pets.
            if Self.isAuxiliaryWindow(win, in: stack) {
                continue
            }

            if displayMode == .frontmostOnly {
                guard win.pid == frontmostPID, !pickedFrontmost else { continue }
                pickedFrontmost = true
                results.append(TrackedWindow(
                    windowNumber: win.number,
                    pid: win.pid,
                    appKind: appKind,
                    frame: win.frame,
                    cgFrame: win.cgFrame,
                    occluders: [],
                    usesChromium: info.usesChromium
                ))
            } else {
                results.append(TrackedWindow(
                    windowNumber: win.number,
                    pid: win.pid,
                    appKind: appKind,
                    frame: win.frame,
                    cgFrame: win.cgFrame,
                    occluders: occluders,
                    usesChromium: info.usesChromium
                ))
            }
        }

        // Trim stale PIDs occasionally
        if appInfoCache.count > 128 {
            appInfoCache.removeAll(keepingCapacity: true)
        }

        return results
    }

    /// Cheap per-frame refresh of a few known windows (~5x cheaper than a full scan), used while windows move.
    func currentFrames(for windowNumbers: [Int]) -> [Int: (frame: NSRect, cgFrame: CGRect)] {
        guard !windowNumbers.isEmpty,
              let primaryHeight = NSScreen.screens.first?.frame.height,
              primaryHeight > 0 else {
            return [:]
        }
        var ids: [UnsafeRawPointer?] = windowNumbers.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let array = CFArrayCreate(nil, &ids, ids.count, nil),
              let list = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] else {
            return [:]
        }

        var frames: [Int: (frame: NSRect, cgFrame: CGRect)] = [:]
        for info in list {
            guard let number = info[kCGWindowNumber as String] as? Int,
                  (info[kCGWindowIsOnscreen as String] as? Bool) ?? false,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            frames[number] = (Self.appKitRect(fromQuartz: cgRect, primaryHeight: primaryHeight), cgRect)
        }
        return frames
    }

    func forget(pid: pid_t) {
        appInfoCache.removeValue(forKey: pid)
    }

    // MARK: - Geometry

    /// Fallback seat relative to the window corner. `offsetFromBottom` marks where the pets sit (their seat line),
    /// so a seat calibrated on top of an input box keeps them sitting on it with legs hanging over its front.
    static func petFrame(for windowFrame: NSRect, petSize: NSSize, seatHeight: CGFloat, anchor: AnchorConfig) -> NSRect {
        let x = windowFrame.maxX - anchor.offsetFromRight - petSize.width
        let y = windowFrame.minY + anchor.offsetFromBottom - seatHeight
        return NSRect(x: round(x), y: round(y), width: petSize.width, height: petSize.height)
    }

    /// Seats the pets on the input box's top border, legs hanging over its front.
    static func petFrame(
        onInputBox inputFrame: NSRect,
        petSize: NSSize,
        seatHeight: CGFloat,
        anchor: InputAnchorConfig
    ) -> NSRect {
        let x = inputFrame.maxX - anchor.offsetFromRight - petSize.width
        let y = inputFrame.maxY - seatHeight + anchor.offsetFromTop
        return NSRect(x: round(x), y: round(y), width: petSize.width, height: petSize.height)
    }

    static func isRectOccluded(_ petRect: NSRect, by higherWindows: [NSRect]) -> Bool {
        let petArea = max(1.0, petRect.width * petRect.height)
        let center = NSPoint(x: petRect.midX, y: petRect.midY)

        for blocker in higherWindows {
            if blocker.contains(center) {
                return true
            }
            let intersection = petRect.intersection(blocker)
            if !intersection.isNull {
                let ratio = (intersection.width * intersection.height) / petArea
                if ratio > 0.22 {
                    return true
                }
            }
        }
        return false
    }

    private static func appKitRect(fromQuartz rect: CGRect, primaryHeight: CGFloat) -> NSRect {
        NSRect(
            x: rect.origin.x,
            y: primaryHeight - (rect.origin.y + rect.height),
            width: rect.width,
            height: rect.height
        )
    }

    /// A window that lies (almost) entirely inside a clearly bigger window of the same app is a dialog, sheet or
    /// panel belonging to it, not a separate workspace.
    private static func isAuxiliaryWindow(_ win: RawWindow, in stack: [RawWindow]) -> Bool {
        let area = win.cgFrame.width * win.cgFrame.height
        for other in stack where other.pid == win.pid && other.number != win.number {
            let otherArea = other.cgFrame.width * other.cgFrame.height
            guard otherArea >= area * 1.2 else { continue }
            let overlap = win.cgFrame.intersection(other.cgFrame)
            if !overlap.isNull, overlap.width * overlap.height >= area * 0.9 {
                return true
            }
        }
        return false
    }

    /// Electron apps (VS Code, Claude) and apps built on a renamed Chromium core (ChatGPT's "Codex Framework")
    /// all ship Chromium's ICU data file inside one of their frameworks.
    private static func bundlesChromium(_ bundleURL: URL) -> Bool {
        let frameworks = bundleURL.appendingPathComponent("Contents/Frameworks")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: frameworks.path) else { return false }
        return names.contains { name in
            name.hasSuffix(".framework")
                && FileManager.default.fileExists(
                    atPath: frameworks.appendingPathComponent("\(name)/Resources/icudtl.dat").path)
        }
    }

    private func appInfo(for pid: pid_t) -> AppInfo {
        if let cached = appInfoCache[pid] {
            return cached
        }
        let app = NSRunningApplication(processIdentifier: pid)
        let bundleID = app?.bundleIdentifier
        var usesChromium = false
        if let bundleID, TargetAppKind.from(bundleIdentifier: bundleID) != nil, let url = app?.bundleURL {
            usesChromium = Self.bundlesChromium(url)
        }
        let info = AppInfo(bundleID: bundleID, usesChromium: usesChromium)
        appInfoCache[pid] = info
        return info
    }
}

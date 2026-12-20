import AppKit
import CoreGraphics

/// Catches right-clicks on the pets.
///
/// The pet panels let every click through to the app underneath, so a right-click on a pet is taken out of the
/// event stream here instead, with an event tap (it needs the Accessibility permission the app already has for
/// following the input box). Every other click, and every left click, passes through untouched.
final class RightClickTap {
    /// Whether a pet is drawn at a point in AppKit screen coordinates.
    var hitTest: ((NSPoint) -> Bool)?
    var onRightClick: ((NSPoint) -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var swallowNextUp = false

    var isRunning: Bool { tap != nil }

    /// Installs the tap. Fails without the Accessibility permission; call again once it is granted.
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = (CGEventMask(1) << CGEventType.rightMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.rightMouseUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            return Unmanaged<RightClickTap>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }
        // On the main run loop: the hit test reads the panels, and it is only a few rectangle checks
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        DebugLog.log("Right-click tap installed")
        return true
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        tap = nil
        source = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        case .rightMouseDown:
            let point = Self.appKitPoint(event.location)
            if hitTest?(point) == true {
                swallowNextUp = true
                DispatchQueue.main.async { [weak self] in
                    self?.onRightClick?(point)
                }
                return nil
            }
        case .rightMouseUp:
            if swallowNextUp {
                swallowNextUp = false
                return nil
            }
        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }

    /// Quartz event locations start at the top-left of the main display; AppKit's at its bottom-left.
    private static func appKitPoint(_ point: CGPoint) -> NSPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSPoint(x: point.x, y: primaryHeight - point.y)
    }
}

import AppKit
import Combine
import CoreGraphics

// Integrate held keys between events so a quick tap between display ticks is retained.
struct FlightMotion {
    // Physical key positions work independently of the active input method.
    private enum Movement: UInt16 { case left = 0, back = 1, right = 2, forward = 13, up = 49 }
    private var keys = Set<Movement>()
    private var descending = false
    private var previous, frameStart: TimeInterval
    private var travel = SIMD3<Double>.zero
    private var look = SIMD2<Double>.zero
    private var previousLocation: CGPoint?

    init(at time: TimeInterval) {
        previous = time
        frameStart = time
    }

    private mutating func accumulate(to time: TimeInterval) {
        let seconds = max(0, time - previous)
        previous = time
        let forward = (keys.contains(.forward) ? 1.0 : 0) - (keys.contains(.back) ? 1.0 : 0)
        let strafe = (keys.contains(.right) ? 1.0 : 0) - (keys.contains(.left) ? 1.0 : 0)
        let rise = (keys.contains(.up) ? 1.0 : 0) - (descending ? 1.0 : 0)
        travel += SIMD3(forward, strafe, rise) * seconds
    }

    mutating func key(_ code: UInt16, pressed: Bool, at time: TimeInterval) {
        guard let key = Movement(rawValue: code) else { return }
        accumulate(to: time)
        if pressed { keys.insert(key) } else { keys.remove(key) }
    }

    mutating func shift(_ pressed: Bool, at time: TimeInterval) {
        accumulate(to: time)
        descending = pressed
    }

    mutating func anchor(at location: CGPoint?) {
        previousLocation = location
    }

    mutating func turn(dx: Double, dy: Double, location: CGPoint? = nil) {
        defer { previousLocation = location }
        guard dx.isFinite, dy.isFinite else { return }
        if dx != 0 || dy != 0 {
            look += SIMD2(dx, dy)
        } else if let location, let previousLocation {
            // Absolute pointing devices may only update the window position.
            // AppKit window coordinates increase upwards, unlike mouse deltaY.
            let change = SIMD2<Double>(location.x - previousLocation.x, previousLocation.y - location.y)
            if change.x.isFinite && change.y.isFinite { look += change }
        }
    }

    mutating func sample(at time: TimeInterval) -> Payload? {
        let elapsed = time - frameStart
        guard elapsed > 0 else { return nil }
        accumulate(to: time)
        frameStart = time
        guard travel != .zero || look != .zero else { return nil }
        let axis = travel / elapsed
        defer { travel = .zero; look = .zero }
        return ["forward": axis.x, "strafe": axis.y, "rise": axis.z,
                "dx": look.x, "dy": look.y, "dt": min(0.05, elapsed)]
    }
}

@MainActor final class FlightInput: NSObject, ObservableObject {
    @Published private(set) var active = false
    private weak var window: NSWindow?
    private weak var canvas: NSView?
    private var monitor: Any?
    private var timer: Timer?
    private var motion = FlightMotion(at: 0)
    private var onStep: ((Payload) -> Void)?
    private var onEnd: (() -> Void)?
    private var originalCursor = CGPoint.zero
    private var acceptedMouseMoves = false

    private static let events: NSEvent.EventTypeMask = [
        .keyDown, .keyUp, .flagsChanged, .mouseMoved, .leftMouseDragged,
        .rightMouseDragged, .otherMouseDragged, .leftMouseDown, .leftMouseUp,
        .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
        .scrollWheel, .magnify, .rotate, .swipe, .smartMagnify
    ]

    @discardableResult
    func start(in window: NSWindow, canvas: NSView,
               onStep: @escaping (Payload) -> Void, onEnd: @escaping () -> Void) -> Bool {
        guard !active, NSApp.isActive, window.isKeyWindow, canvas.window === window,
              window.attachedSheet == nil, !canvas.isHiddenOrHasHiddenAncestor,
              let primary = NSScreen.screens.first, window.makeFirstResponder(canvas),
              let token = NSEvent.addLocalMonitorForEvents(matching: Self.events, handler: { [weak self] event in
                  guard let self else { return event }
                  return self.handle(event)
              }) else { return false }

        // AppKit screen coordinates start at the bottom of the primary display.
        let old = NSEvent.mouseLocation
        originalCursor = CGPoint(x: old.x, y: primary.frame.maxY - old.y)
        let center = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        let screen = window.convertPoint(toScreen: canvas.convert(center, to: nil))
        let anchor = CGPoint(x: screen.x, y: primary.frame.maxY - screen.y)
        guard CGWarpMouseCursorPosition(anchor) == .success,
              CGAssociateMouseAndMouseCursorPosition(0) == .success else {
            CGWarpMouseCursorPosition(originalCursor)
            NSEvent.removeMonitor(token)
            return false
        }

        NSCursor.hide()
        acceptedMouseMoves = window.acceptsMouseMovedEvents
        window.acceptsMouseMovedEvents = true
        self.window = window
        self.canvas = canvas
        self.monitor = token
        self.onStep = onStep
        self.onEnd = onEnd
        motion = FlightMotion(at: ProcessInfo.processInfo.systemUptime)
        let notifications = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.willBeginSheetNotification,
                     NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification] {
            notifications.addObserver(self, selector: #selector(cancel(_:)), name: name, object: window)
        }
        for name in [NSApplication.willResignActiveNotification, NSApplication.willTerminateNotification,
                     NSApplication.willHideNotification, NSMenu.didBeginTrackingNotification] {
            notifications.addObserver(self, selector: #selector(cancel(_:)), name: name, object: nil)
        }
        let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(tick(_:)),
                          userInfo: nil, repeats: true)
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        active = true
        return true
    }

    private var focused: Bool {
        guard let window, let canvas else { return false }
        return NSApp.isActive && window.isKeyWindow && window.firstResponder === canvas &&
            window.attachedSheet == nil && canvas.window === window && !canvas.isHiddenOrHasHiddenAncestor
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard active else { return event }
        guard focused, !event.modifierFlags.contains(.command) else { stop(); return event }
        let now = ProcessInfo.processInfo.systemUptime
        switch event.type {
        case .keyDown, .keyUp:
            if event.keyCode == 53 || event.keyCode == 48 {
                if event.type == .keyDown && !event.isARepeat { stop() }
            } else if !event.isARepeat {
                motion.key(event.keyCode, pressed: event.type == .keyDown, at: now)
            }
        case .flagsChanged:
            motion.shift(event.modifierFlags.contains(.shift), at: now)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown,
             .leftMouseUp, .rightMouseUp, .otherMouseUp:
            motion.anchor(at: event.window === window ? event.locationInWindow : nil)
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            motion.turn(dx: event.deltaX, dy: event.deltaY,
                        location: event.window === window ? event.locationInWindow : nil)
        default: break
        }
        return nil
    }

    @objc private func tick(_ timer: Timer) {
        guard active && focused else { stop(); return }
        if let input = motion.sample(at: ProcessInfo.processInfo.systemUptime) { onStep?(input) }
    }

    @objc private func cancel(_ notification: Notification) { stop() }

    func stop() {
        guard active else { return }
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.removeObserver(self)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window?.acceptsMouseMovedEvents = acceptedMouseMoves
        CGAssociateMouseAndMouseCursorPosition(1)
        if NSApp.isActive { CGWarpMouseCursorPosition(originalCursor) }
        NSCursor.unhide()
        window = nil
        canvas = nil
        motion = FlightMotion(at: 0)
        onStep = nil
        let end = onEnd
        onEnd = nil
        active = false
        end?()
    }
}

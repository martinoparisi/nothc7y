import AppKit
import SwiftUI

/// Borderless panel above the menu bar, centred on the notch. It stays click-through
/// except while the pointer is over the expanded shape, so the menu bar keeps working around it.
final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
        ignoresMouseEvents = true
        // No mouse-moved events into the SwiftUI view: AppKit/SwiftUI handling of each one cost ~17 % of a core
        // while the pointer moved over the open panel. The controller samples the pointer itself (see expand()).
        acceptsMouseMovedEvents = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    // AppKit would push the frame below the menu bar; the whole point is to sit over it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class FirstMouseHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Times the gaps between display-link callbacks on the main thread (see `openBench`).
private final class FrameProbe: NSObject {
    private(set) var gaps: [Double] = []
    private var last: Double?
    private var link: CADisplayLink?

    init(view: NSView) {
        super.init()
        link = view.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    func reset() { gaps = []; last = nil }
    func stop() { link?.invalidate(); link = nil }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        if let last { gaps.append(now - last) }
        last = now
    }
}

final class NotchWindowController {
    /// Room for the widest and tallest expanded panel plus its shadow, never more than the screen.
    static func canvas(on screen: NSScreen) -> CGSize {
        CGSize(width: min(820, screen.frame.width), height: min(760, screen.frame.height))
    }

    private let hub: Hub
    private let panel = NotchPanel()
    private var screen: NSScreen?
    private var monitors: [Any] = []
    private var pendingExpand: DispatchWorkItem?
    private var pendingCollapse: DispatchWorkItem?
    /// While open, the pointer is also sampled on a timer: mouse-moved events over a non-key panel
    /// of an inactive app are not guaranteed, and a missed exit would leave the panel stuck open.
    private var exitWatch: Timer?
    /// Opened from the keyboard: stays up until the shortcut again, a click outside, or the pointer passes through it.
    private var pinned = false
    private var swipe = SwipeTracker()
    /// The drag pasteboard's count at the last mouse-down: a different count during a drag means a new drag session.
    private var dragBoardCount = NSPasteboard(name: .drag).changeCount

    init(hub: Hub) {
        self.hub = hub
        let host = FirstMouseHostingView(rootView: NotchRootView(hub: hub))
        host.sizingOptions = []
        panel.contentView = host
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if UserDefaults.standard.string(forKey: Pref.screenMode) == "main" { self?.layout() }
                    self?.checkFullscreen()
                    // The full-screen transition animates for ~0.7 s; look again once it has settled.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.checkFullscreen() }
                }
            }
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.pointer(event.type) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.pointer(event.type)
            return event
        }) { monitors.append(local) }
        // Closed, the panel is click-through and the scroll goes to the app below: the global monitor sees it.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.scroll(event) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            if event.window === self?.panel { self?.scroll(event) }
            return event
        }) { monitors.append(local) }
        layout()
    }

    // MARK: Placement

    func layout() {
        let screens = NSScreen.screens
        let notched = screens.first { $0.safeAreaInsets.top > 0 }
        let preferred: NSScreen? = UserDefaults.standard.string(forKey: Pref.screenMode) == "main" ? NSScreen.main : (notched ?? NSScreen.main)
        guard let target = preferred ?? screens.first else { return }
        screen = target

        let hardware = target.safeAreaInsets.top > 0
        guard hardware || Pref.bool(Pref.virtualNotch) else {
            panel.orderOut(nil)
            return
        }
        var centerX = target.frame.midX
        if hardware, let left = target.auxiliaryTopLeftArea, let right = target.auxiliaryTopRightArea {
            let width = target.frame.width - left.width - right.width
            hub.notchSize = CGSize(width: width, height: target.safeAreaInsets.top + Pref.double(Pref.notchHeightAdjust))
            centerX = target.frame.minX + left.width + width / 2
        } else {
            let menuBar = target.frame.maxY - target.visibleFrame.maxY
            hub.notchSize = CGSize(width: 185, height: menuBar > 0 ? menuBar : 24)
        }
        hub.hasHardwareNotch = hardware
        let size = Self.canvas(on: target)
        hub.canvas = size
        panel.setFrame(NSRect(x: (centerX - size.width / 2).rounded(), y: target.frame.maxY - size.height,
                              width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        checkFullscreen()
    }

    /// A normal-layer window of the frontmost app exactly covering the notch screen = full screen.
    /// Window bounds need no Screen Recording permission (titles would).
    private func checkFullscreen() {
        guard let screen, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let primary = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return }
        let target = CGRect(x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
        hub.fullscreenApp = windows.contains { w in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict) else { return false }
            return bounds.integral == target.integral
        }
    }

    // MARK: Hover / click

    /// The black shape in screen coordinates (it hangs from the top of the panel, around the notch).
    private var shapeRect: NSRect {
        let f = panel.frame, r = hub.bubbleFrames.values.reduce(hub.shapeFrame) { $0.union($1) }
        guard hub.shapeFrame != .zero else { let n = hub.notchSize; return NSRect(x: f.midX - n.width / 2, y: f.maxY - n.height, width: n.width, height: n.height) }
        return NSRect(x: f.minX + r.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// Only on change: each assignment is a window-server round trip, and this runs on every mouse move.
    private func setClickThrough(_ value: Bool) {
        if panel.ignoresMouseEvents != value { panel.ignoresMouseEvents = value }
    }

    /// The visible shape, a little wider, reaching the very top pixel row.
    private var hoverZone: NSRect {
        var zone = shapeRect.insetBy(dx: -10, dy: 0)
        zone.origin.y -= 6
        zone.size.height += 8
        return zone
    }

    /// Two-finger swipe over the notch or the open panel: left for the next song, right for the previous one.
    private func scroll(_ event: NSEvent) {
        // Trackpads only (a mouse wheel has no phase), fingers down only (no momentum).
        guard panel.isVisible, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return }
        let phase: SwipeTracker.Phase
        switch event.phase {
        case .began:
            let p = NSEvent.mouseLocation
            let q = CGPoint(x: p.x - panel.frame.minX, y: panel.frame.maxY - p.y)
            // The shelf scrolls sideways on its own.
            guard (hub.expanded ? shapeRect : hoverZone).contains(p), !hub.shelfFrame.contains(q),
                  Pref.bool(Pref.swipeTracks), hub.media.track != nil else { return }
            phase = .began
        case .changed: phase = .changed
        default: phase = .ended
        }
        let sign = event.isDirectionInvertedFromDevice ? 1.0 : -1.0 // "natural" deltas already follow the fingers
        guard let direction = swipe.feed(dx: event.scrollingDeltaX * sign, dy: event.scrollingDeltaY * sign, phase: phase) else { return }
        if direction == .left { hub.media.next() } else { hub.media.previous() }
        if Pref.bool(Pref.haptics) { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
    }

    private func pointer(_ type: NSEvent.EventType) {
        guard panel.isVisible else { return }
        let p = NSEvent.mouseLocation
        if type == .leftMouseDown { dragBoardCount = NSPasteboard(name: .drag).changeCount }
        if type == .leftMouseUp { hub.fileDragActive = false }
        // Files dragged onto the notch: open at once as a drop target for the shelf.
        if type == .leftMouseDragged, !hub.expanded, hoverZone.contains(p) {
            let board = NSPasteboard(name: .drag)
            if board.changeCount != dragBoardCount, board.types?.contains(.fileURL) == true {
                hub.fileDragActive = true
                expand()
                return
            }
        }
        if hub.expanded {
            let q = CGPoint(x: p.x - panel.frame.minX, y: panel.frame.maxY - p.y)
            hub.updateHover(at: q)
        }
        if hub.expanded && pinned {
            let inside = shapeRect.insetBy(dx: -4, dy: -4).contains(p)
            setClickThrough(!inside)
            if inside { pinned = false } else if type == .leftMouseDown { collapse() }
            return
        }
        if hub.expanded {
            let inside = shapeRect.insetBy(dx: -4, dy: -4).contains(p)
            let dragging = NSEvent.pressedMouseButtons != 0
            setClickThrough(!(inside || dragging))
            if inside || dragging {
                pendingCollapse?.cancel()
                pendingCollapse = nil
            } else if pendingCollapse == nil {
                schedule(&pendingCollapse, after: Pref.double(Pref.collapseDelay)) { [weak self] in self?.collapse() }
            }
            return
        }
        let inside = hoverZone.contains(p)
        if type == .leftMouseDown, inside, Pref.bool(Pref.clickToExpand) {
            expand()
        } else if inside, Pref.bool(Pref.hoverToExpand), NSEvent.pressedMouseButtons == 0 {
            if pendingExpand == nil {
                schedule(&pendingExpand, after: Pref.double(Pref.hoverDelay)) { [weak self] in
                    // A missed exit event must not open the panel once the pointer has already gone.
                    guard let self, self.hoverZone.contains(NSEvent.mouseLocation) else { self?.pendingExpand = nil; return }
                    self.expand()
                }
            }
        } else {
            pendingExpand?.cancel()
            pendingExpand = nil
        }
    }

    /// Dev self-test (`-NCDebugState hovertest -NCDebugLog <file>`): moves the real cursor with synthetic events
    /// (needs the Accessibility grant), checks open/close, then puts the cursor back.
    func hoverSelfTest(log path: String) {
        guard let screen, let primary = NSScreen.screens.first else { return }
        var lines: [String] = []
        let original = NSEvent.mouseLocation
        let cg = { (p: NSPoint) in CGPoint(x: p.x, y: primary.frame.maxY - p.y) }
        let move = { (p: NSPoint) in
            CGWarpMouseCursorPosition(cg(p))
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: cg(p), mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        let notch = NSPoint(x: panel.frame.midX, y: screen.frame.maxY - 4)
        let away = NSPoint(x: panel.frame.midX, y: panel.frame.minY - 20)
        let side = NSPoint(x: panel.frame.midX + hub.notchSize.width / 2 + 120, y: screen.frame.maxY - 6)
        lines.append("trusted=\(AXIsProcessTrusted()) notch=\(hub.notchSize)")
        move(side)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            lines.append("menu bar beside notch -> expanded=\(self.hub.expanded) (want false)")
            move(notch)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                lines.append("on notch -> expanded=\(self.hub.expanded) clickThrough=\(self.panel.ignoresMouseEvents) shape=\(self.hub.shapeFrame.size) (want true/false)")
                move(NSPoint(x: notch.x, y: screen.frame.maxY - self.hub.shapeFrame.size.height + 20))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    lines.append("inside panel bottom -> expanded=\(self.hub.expanded) shape=\(self.hub.shapeFrame.size) pointerFromTop=\(Int(self.panel.frame.maxY - NSEvent.mouseLocation.y)) (want true)")
                    // The battery chip sits at the right end of the top strip, just left of the gear.
                    let chip = self.hub.batteryChipFrame
                    move(NSPoint(x: self.panel.frame.minX + chip.midX, y: self.panel.frame.maxY - chip.midY))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        let over = self.hub.pointer.map { self.hub.batteryChipFrame.insetBy(dx: -1, dy: -1).contains($0) } ?? false
                        lines.append("on battery chip -> pointer over chip=\(over) (want true)")
                        move(away)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            lines.append("away -> expanded=\(self.hub.expanded) clickThrough=\(self.panel.ignoresMouseEvents) (want false/true)")
                            move(original)
                            try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
                        }
                    }
                }
            }
        }
    }

    /// Dev self-test (`-NCDebugState hoverload -NCDebugLog <file>`): sweeps the pointer over the open panel
    /// for 3 s at 120 Hz and logs the CPU time the app spent.
    func hoverLoadTest(log path: String) {
        guard let top = NSScreen.screens.first?.frame.maxY else { return }
        let original = NSEvent.mouseLocation
        // `-NCHoverLoadAway YES`: same sweep far from the notch, panel closed, to measure the test's own cost.
        let away = UserDefaults.standard.bool(forKey: "NCHoverLoadAway")
        let still = UserDefaults.standard.bool(forKey: "NCHoverLoadStill") // open, pointer parked: the panel's own cost
        if !away { hub.setExpanded(true) }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3)) // past launch work and the panel's first render
            let start = Self.cpuTime(), sysStart = Self.sysTime()
            let f = away ? panel.frame.offsetBy(dx: 0, dy: -500) : panel.frame, s = hub.shapeFrame.size
            for i in 0..<360 {
                let t = Double(i) / 120
                // A Lissajous sweep across the whole open panel (CG coordinates: origin top-left).
                let p = CGPoint(x: f.midX + (s.width / 2 - 30) * sin(t * 2.1), y: top - f.maxY + s.height / 2 + (s.height / 2 - 20) * cos(t * 3.3))
                if !still || i == 0 {
                    CGWarpMouseCursorPosition(p)
                    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
                }
                try? await Task.sleep(for: .milliseconds(8))
            }
            let used = Self.cpuTime() - start
            CGWarpMouseCursorPosition(CGPoint(x: original.x, y: top - original.y))
            try? String(format: "3 s of pointer moves: %.2f s CPU (%.0f%% of one core, %.2f s in the kernel), expanded=%@",
                        used, used / 3 * 100, Self.sysTime() - sysStart, "\(hub.expanded)")
                .write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    /// Dev micro-benchmark (`-NCDebugState pointerbench -NCDebugLog <file>`): cost of what pointer() calls.
    func pointerBench(log path: String) {
        hub.setExpanded(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            func time(_ name: String, _ body: () -> Void) -> String {
                let t = Date()
                for _ in 0..<200 { body() }
                return String(format: "%@: %.3f ms/call", name, Date().timeIntervalSince(t) * 1000 / 200)
            }
            let lines = [
                time("mouseLocation") { _ = NSEvent.mouseLocation },
                time("pressedMouseButtons") { _ = NSEvent.pressedMouseButtons },
                time("shapeRect") { _ = self.shapeRect },
                time("Pref.double") { _ = Pref.double(Pref.collapseDelay) },
                time("updateHover") { self.hub.updateHover(at: CGPoint(x: 400, y: 200)) },
                time("ignoresMouseEvents read") { _ = self.panel.ignoresMouseEvents },
                time("pointer()") { self.pointer(.mouseMoved) },
            ]
            try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    /// Dev benchmark (`-NCDebugState openbench -NCDebugLog <file>`): opens and closes the panel five times without
    /// the pointer and logs the main-thread stalls (gaps between display frames) and the CPU time spent.
    func openBench(log path: String) {
        guard let view = panel.contentView else { return }
        let probe = FrameProbe(view: view)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3)) // past launch work
            probe.reset()
            let start = Self.cpuTime()
            for _ in 0..<5 {
                hub.setExpanded(true)
                try? await Task.sleep(for: .seconds(1))
                hub.setExpanded(false)
                try? await Task.sleep(for: .seconds(0.8))
            }
            let cpu = Self.cpuTime() - start, gaps = probe.gaps.sorted()
            probe.stop()
            guard !gaps.isEmpty else { return }
            try? String(format: "frames=%d median=%.1fms p95=%.1fms p99=%.1fms worst=%.1fms over25ms=%d cpu=%.2fs", gaps.count,
                        gaps[gaps.count / 2] * 1000, gaps[gaps.count * 95 / 100] * 1000, gaps[gaps.count * 99 / 100] * 1000,
                        gaps[gaps.count - 1] * 1000, gaps.filter { $0 > 0.025 }.count, cpu)
                .write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    nonisolated private static func cpuTime() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    nonisolated private static func sysTime() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6
    }

    /// Dev self-test (`-NCDebugState hotkeytest -NCDebugLog <file>`): presses ⌃⌥⌘N twice with real key events.
    func hotKeySelfTest(log path: String) {
        var lines: [String] = []
        let press = {
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 45, keyDown: down) // kVK_ANSI_N
                e?.flags = [.maskControl, .maskAlternate, .maskCommand]
                e?.post(tap: .cghidEventTap)
            }
        }
        press()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            lines.append("after shortcut -> expanded=\(self.hub.expanded) pinned=\(self.pinned) (want true/true)")
            press()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                lines.append("after second shortcut -> expanded=\(self.hub.expanded) (want false)")
                try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
            }
        }
    }

    private func schedule(_ slot: inout DispatchWorkItem?, after delay: Double, _ action: @escaping () -> Void) {
        let work = DispatchWorkItem(block: action)
        slot = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay), execute: work)
    }

    private func expand() {
        pendingExpand?.cancel()
        pendingExpand = nil
        panel.ignoresMouseEvents = false
        hub.setExpanded(true)
        exitWatch?.invalidate()
        // 60 Hz while open: drives hover effects and the exit check. A wake that finds nothing changed is nearly free.
        exitWatch = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointer(.mouseMoved) }
        }
        exitWatch?.tolerance = 0.004
    }

    func toggleFromKeyboard() {
        if hub.expanded {
            collapse()
        } else {
            expand()
            pinned = true
            panel.ignoresMouseEvents = !shapeRect.contains(NSEvent.mouseLocation)
        }
    }

    func collapse() {
        pinned = false
        pendingCollapse?.cancel()
        pendingCollapse = nil
        exitWatch?.invalidate()
        exitWatch = nil
        panel.ignoresMouseEvents = true
        hub.setExpanded(false)
    }
}

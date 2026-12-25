import AppKit
import ApplicationServices

/// Swallows the volume / brightness / keyboard-backlight keys so macOS does not draw its own HUD,
/// and hands them to the notch instead. Needs Accessibility; without it the app falls back to observing changes.
final class MediaKeyTap {
    enum Key {
        case volumeUp, volumeDown, mute, brightnessUp, brightnessDown, keyboardUp, keyboardDown
    }

    /// Decides per key whether the notch owns it (e.g. a disabled HUD type is left to macOS).
    var shouldHandle: (Key) -> Bool = { _ in false }
    var perform: (Key, NSEvent.ModifierFlags) -> Void = { _, _ in }
    private(set) var active = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retryTimer: Timer?
    private var onActivate: ((Bool) -> Void)?

    var trusted: Bool { AXIsProcessTrusted() }

    func requestAccess() {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Starts now if allowed, otherwise keeps checking every 2 s (the grant arrives without a relaunch).
    func enable(onChange: @escaping (Bool) -> Void) {
        retryTimer?.invalidate()
        onActivate = onChange
        if install() { onChange(true); return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.install() else { return }
                self.retryTimer?.invalidate()
                self.retryTimer = nil
                self.onActivate?(true)
            }
        }
    }

    func disable() {
        retryTimer?.invalidate()
        retryTimer = nil
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        active = false
    }

    private func install() -> Bool {
        if active { return true }
        guard trusted else { return false }
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let consume = MainActor.assumeIsolated {
                Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue().consumes(type: type, event: event)
            }
            return consume ? nil : Unmanaged.passUnretained(event)
        }, userInfo: refcon) else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        active = true
        return true
    }

    private func consumes(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return false }
        let code = (ns.data1 & 0xFFFF_0000) >> 16
        let state = (ns.data1 & 0xFF00) >> 8 // 0xA down, 0xB up
        let key: Key? = switch code {
        case 0: .volumeUp          // NX_KEYTYPE_SOUND_UP
        case 1: .volumeDown        // NX_KEYTYPE_SOUND_DOWN
        case 7: .mute              // NX_KEYTYPE_MUTE
        case 2: .brightnessUp      // NX_KEYTYPE_BRIGHTNESS_UP
        case 3: .brightnessDown    // NX_KEYTYPE_BRIGHTNESS_DOWN
        case 21: .keyboardUp       // NX_KEYTYPE_ILLUMINATION_UP
        case 22: .keyboardDown     // NX_KEYTYPE_ILLUMINATION_DOWN
        default: nil
        }
        guard let key, shouldHandle(key) else { return false }
        // Key-up carries no action but is swallowed too, or macOS sees half a key press.
        if state == 0xA { perform(key, ns.modifierFlags.intersection(.deviceIndependentFlagsMask)) }
        return true
    }
}

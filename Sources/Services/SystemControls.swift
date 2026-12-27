import AppKit
import AudioToolbox
import CoreAudio
import Observation

enum HUDKind: Hashable {
    case volume, brightness, keyboard
}

/// Output volume (CoreAudio), built-in display brightness (DisplayServices) and keyboard backlight
/// (CoreBrightness). The last two are private frameworks resolved at runtime: missing symbols just hide the slider.
@Observable
final class SystemControls {
    private(set) var volume: Double = 0
    private(set) var muted = false
    private(set) var hasVolume = false
    /// Name of the current output ("AirPods Pro", "Altoparlanti MacBook Air").
    private(set) var outputName = ""
    /// SF Symbol for headphones-type outputs; nil for speakers (the wave icons are used then).
    private(set) var outputSymbol: String?
    /// AirPods and other Bluetooth headphones: their battery, read when they become the output.
    private(set) var outputBattery: BudsBattery?
    @ObservationIgnored private var outputIsBluetooth = false
    private(set) var brightness: Double = 0
    private(set) var hasBrightness = false
    private(set) var keyboard: Double = 0
    private(set) var hasKeyboard = false

    /// Fired for changes made outside the panel (keys, Control Center, other apps).
    @ObservationIgnored var onExternalChange: ((HUDKind) -> Void)?
    /// The default output switched (AirPods connected, speakers picked…).
    @ObservationIgnored var onOutputChange: (() -> Void)?
    /// When the media-key tap owns the keys, polling only keeps the sliders fresh and never raises a HUD.
    @ObservationIgnored var keysHandledByTap = false
    @ObservationIgnored var panelOpen = false

    private var device = AudioObjectID(kAudioObjectUnknown)
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private let display = SystemControls.builtInDisplay()
    private var pollTimer: Timer?
    private var lastPoll = Date.distantPast
    private var brightnessAnimation: Timer?

    // MARK: Lifecycle

    func start() {
        var defaultDevice = Self.address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultDevice, .main) { _, _ in
            MainActor.assumeIsolated {
                let previous = self.device
                self.attachToDefaultDevice()
                if self.device != previous && !self.outputName.isEmpty {
                    self.onOutputChange?()
                    self.readOutputBattery()
                }
            }
        }
        attachToDefaultDevice()
        brightness = readBrightness() ?? 0
        keyboard = readKeyboard() ?? 0
        hasBrightness = readBrightness() != nil && DisplayServices.set != nil
        hasKeyboard = readKeyboard() != nil
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated { self.poll() }
        }
        pollTimer?.tolerance = 0.05
    }

    // MARK: Volume

    private func attachToDefaultDevice() {
        if let volumeListener, device != kAudioObjectUnknown {
            for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
                var addr = Self.address(selector)
                AudioObjectRemovePropertyListenerBlock(device, &addr, .main, volumeListener)
            }
        }
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = Self.address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        device = id
        readOutputIdentity()
        let listener: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { self.readVolume(external: true) }
        }
        volumeListener = listener
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
            var a = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(device, &a, .main, listener)
        }
        readVolume(external: false)
    }

    private func readOutputIdentity() {
        var addr = Self.address(kAudioObjectPropertyName, scope: kAudioObjectPropertyScopeGlobal)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        outputName = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &name) == noErr ? (name?.takeRetainedValue() as String? ?? "") : ""
        var transport = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        addr = Self.address(kAudioDevicePropertyTransportType, scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &transport)
        outputIsBluetooth = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        outputSymbol = Self.symbol(name: outputName, bluetooth: outputIsBluetooth)
    }

    #if DEBUG
    func debugOutputBattery(_ b: BudsBattery) { outputBattery = b; outputSymbol = "airpods"; outputName = "AirPods di Marty" }
    func debugKeyboard(_ value: Double) { keyboard = value } // the poll leaves the backlight alone while the panel is closed
    #endif

    /// AirPods report their levels a moment after connecting: one retry.
    private func readOutputBattery() {
        outputBattery = nil
        guard outputIsBluetooth else { return }
        let name = outputName
        Task {
            for delay in [0.0, 2.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard name == outputName else { return }
                if let b = await BudsBattery.read(name: name) { outputBattery = b; return }
            }
        }
    }

    nonisolated static func symbol(name: String, bluetooth: Bool) -> String? {
        let n = name.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("beats") { return "beats.headphones" }
        return bluetooth || n.contains("headphone") || n.contains("cuffie") ? "headphones" : nil
    }

    private func readVolume(external: Bool) {
        var addr = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        var settable = DarwinBoolean(false)
        hasVolume = AudioObjectHasProperty(device, &addr)
            && AudioObjectIsPropertySettable(device, &addr, &settable) == noErr && settable.boolValue
            && AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr
        var muteAddr = Self.address(kAudioDevicePropertyMute)
        var mute = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        let newMuted = AudioObjectGetPropertyData(device, &muteAddr, 0, nil, &size, &mute) == noErr && mute != 0
        let changed = abs(Double(value) - volume) > 0.001 || newMuted != muted
        volume = Double(value)
        muted = newMuted
        if external && changed && !keysHandledByTap { onExternalChange?(.volume) }
    }

    func setVolume(_ value: Double) {
        guard hasVolume else { return }
        let v = min(max(value, 0), 1)
        volume = v
        var addr = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var f = Float32(v)
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &f)
        // Like macOS: raising the volume unmutes, dragging to zero mutes.
        if (v > 0) == muted { setMuted(v == 0) }
    }

    struct OutputDevice: Identifiable, Equatable {
        let id: AudioObjectID
        let name: String
    }

    var currentOutput: AudioObjectID { device }

    /// Every device with output streams, as listed in Settings → Sound.
    func outputDevices() -> [OutputDevice] {
        var addr = Self.address(kAudioHardwarePropertyDevices, scope: kAudioObjectPropertyScopeGlobal)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = Self.address(kAudioDevicePropertyStreams)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return nil }
            var nameAddr = Self.address(kAudioObjectPropertyName, scope: kAudioObjectPropertyScopeGlobal)
            var name: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &nameAddr, 0, nil, &nameSize, &name) == noErr,
                  let n = name?.takeRetainedValue() as String?, !n.hasPrefix("CADefaultDevice") else { return nil }
            return OutputDevice(id: id, name: n)
        }
    }

    /// Same as picking it in Settings → Sound: output and alert sounds follow.
    func selectOutput(_ id: AudioObjectID) {
        var value = id
        let size = UInt32(MemoryLayout<AudioObjectID>.size)
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice] {
            var addr = Self.address(selector, scope: kAudioObjectPropertyScopeGlobal)
            AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &value)
        }
    }

    func setMuted(_ value: Bool) {
        var addr = Self.address(kAudioDevicePropertyMute)
        var m = UInt32(value ? 1 : 0)
        if AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m) == noErr { muted = value }
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    // MARK: Brightness

    private func poll() {
        // Without the key tap this poll is what notices brightness keys; with it, only an open panel needs fresh values.
        let needed = panelOpen || !keysHandledByTap
        if !needed && Date.now.timeIntervalSince(lastPoll) < 2 { return }
        lastPoll = .now
        if hasBrightness, brightnessAnimation == nil, let b = readBrightness(), abs(b - brightness) > 0.002 {
            // shortcut: a key press moves brightness ≥ 1/16 in a few frames, ambient auto-brightness drifts slowly;
            // a 0.03 step per 200 ms tells them apart well enough. The key tap (Accessibility) is exact.
            let jump = abs(b - brightness) > 0.03
            brightness = b
            if jump && !keysHandledByTap && !panelOpen { onExternalChange?(.brightness) }
        }
        // Keyboard backlight fades on idle, so its polling never raises a HUD: only the keys (via the tap) do.
        if hasKeyboard, panelOpen, let k = readKeyboard(), k != keyboard { keyboard = k } // unchanged: no redraw
    }

    func refreshAll() {
        readVolume(external: false)
        if let b = readBrightness() { brightness = b }
        if let k = readKeyboard() { keyboard = k }
    }

    func setBrightness(_ value: Double) {
        guard hasBrightness, let set = DisplayServices.set else { return }
        brightness = min(max(value, 0), 1)
        _ = set(display, Float(brightness))
    }

    /// Keys glide like macOS does (~120 ms) instead of jumping. DisplayServicesSetBrightnessSmooth is not used:
    /// it takes a delta, not a level.
    private func animateBrightness(to target: Double) {
        guard hasBrightness, DisplayServices.set != nil else { return }
        brightnessAnimation?.invalidate()
        let start = readBrightness() ?? brightness, end = min(max(target, 0), 1)
        brightness = end
        var frame = 0
        let frames = 8
        brightnessAnimation = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                frame += 1
                let t = Double(frame) / Double(frames)
                let eased = 1 - pow(1 - t, 3)
                _ = DisplayServices.set?(self.display, Float(start + (end - start) * eased))
                if frame >= frames { self.brightnessAnimation?.invalidate(); self.brightnessAnimation = nil }
            }
        }
    }

    private func readBrightness() -> Double? {
        guard let get = DisplayServices.get else { return nil }
        var value: Float = 0
        return get(display, &value) == 0 ? Double(value) : nil
    }

    private static func builtInDisplay() -> CGDirectDisplayID {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &count)
        return ids.prefix(Int(count)).first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? CGMainDisplayID()
    }

    // MARK: Keyboard backlight

    func setKeyboard(_ value: Double) {
        guard hasKeyboard, let kb = KeyboardBacklight.shared else { return }
        keyboard = min(max(value, 0), 1)
        kb.set(Float(keyboard))
    }

    private func readKeyboard() -> Double? {
        KeyboardBacklight.shared?.get().map(Double.init)
    }

    // MARK: Steps (used by the media-key tap)

    /// macOS steps: 1/16, or 1/64 with ⌥⇧.
    func step(_ kind: HUDKind, up: Bool, fine: Bool) {
        let delta = (fine ? 1.0 / 64 : 1.0 / 16) * (up ? 1 : -1)
        let snap = { (v: Double) in ((v + delta) * (fine ? 64 : 16)).rounded() / (fine ? 64 : 16) }
        switch kind {
        case .volume:
            if muted && up { setMuted(false) }
            setVolume(snap(volume))
        case .brightness: animateBrightness(to: snap(brightness))
        case .keyboard: setKeyboard(snap(keyboard))
        }
    }
}

private enum DisplayServices {
    typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    nonisolated(unsafe) static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    static let get: Get? = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: Get.self) }
    static let set: Set? = dlsym(handle, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: Set.self) }
}

private final class KeyboardBacklight {
    typealias Get = @convention(c) (AnyObject, Selector, UInt64) -> Float
    typealias Set = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool

    static let shared = KeyboardBacklight()

    private let client: NSObject
    private let id: UInt64
    private let getter: Get
    private let setter: Set
    private let getSel = NSSelectorFromString("brightnessForKeyboard:")
    private let setSel = NSSelectorFromString("setBrightness:forKeyboard:")

    private init?() {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        guard let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        let client = cls.init()
        let idsSel = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard client.responds(to: idsSel), client.responds(to: getSel), client.responds(to: setSel),
              let ids = client.perform(idsSel)?.takeRetainedValue() as? [NSNumber], let first = ids.first else { return nil }
        self.client = client
        id = first.uint64Value
        getter = unsafeBitCast(client.method(for: getSel), to: Get.self)
        setter = unsafeBitCast(client.method(for: setSel), to: Set.self)
    }

    func get() -> Float? { getter(client, getSel, id) }
    func set(_ value: Float) { _ = setter(client, setSel, value, id) }
}

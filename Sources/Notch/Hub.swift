import AppKit
import IOKit.pwr_mgt
import Observation

/// What the notch is showing. Ordered by priority: expanded > hud > charging > playing > idle.
enum NotchMode: Hashable {
    case idle, awake, usage, chargeTime, playing, working, track, charging, output, alert, notice, hud(HUDKind), expanded
}

/// A plan window that just crossed 80 % or 95 %.
struct UsageAlert: Equatable {
    let provider: Provider
    let window: UsageWindow
    /// true: the window reset after being exhausted.
    var freed = false
}

/// Services plus the notch's transient UI state, shared by the window controller, the views and settings.
@Observable
final class Hub {
    static let shared = Hub()

    let media = MediaController()
    let controls = SystemControls()
    let battery = Battery()
    let usage = UsageService()
    let devices = DeviceBatteries()
    let stats = SystemStats()
    let calendar = CalendarService()
    let lyrics = Lyrics()
    @ObservationIgnored let files = FileWatcher()

    /// Claude Code sessions mid-turn (UserPromptSubmit seen, Stop not yet), by session id.
    struct ClaudeRun: Equatable {
        let project: String
        let since: Date
        let transcript: String
    }
    private(set) var claudeRuns: [String: ClaudeRun] = [:]
    @ObservationIgnored private var claudeSweep: Timer?
    @ObservationIgnored let keys = MediaKeyTap()

    var expanded = false
    private(set) var hud: HUDKind?
    private(set) var chargingFlash = false
    private(set) var trackToast = false
    private(set) var outputFlash = false
    /// Pointer in the panel's SwiftUI space (top-left origin) while the panel is open, nil otherwise.
    /// SwiftUI hover tracking and tooltips never fire in this non-activating panel: `PanelHover` uses this.
    /// Not observed: views only hear about `hovered`, which changes on entering or leaving a region,
    /// not on every mouse move (that cost ~30 % of a core while sweeping the panel).
    @ObservationIgnored private(set) var pointer: CGPoint?
    @ObservationIgnored var hoverRegions: [UUID: CGRect] = [:]
    private(set) var hovered: Set<UUID> = []

    func updateHover(at point: CGPoint?) {
        pointer = point
        let now = point.map { p in Set(hoverRegions.filter { $0.value.contains(p) }.keys) } ?? []
        if now != hovered { hovered = now }
    }
    /// Self-test hook: where the battery chip is.
    @ObservationIgnored var batteryChipFrame: CGRect = .zero
    @ObservationIgnored private var outputHide: DispatchWorkItem?
    private(set) var lowBatteryFlash = false
    @ObservationIgnored private var lowHide: DispatchWorkItem?
    private(set) var alert: UsageAlert?
    private(set) var notice: Notice?
    /// Files parked on the notch: references, not copies (a moved or deleted file drops out). Persisted as paths.
    private(set) var shelf: [URL] = (UserDefaults.standard.stringArray(forKey: Pref.shelfItems) ?? [])
        .map { URL(fileURLWithPath: $0) }
        .filter { FileManager.default.fileExists(atPath: $0.path) }
    /// A file drag reached the notch: the panel is open as a drop target until the button is released.
    var fileDragActive = false

    func addToShelf(_ urls: [URL]) {
        shelf += urls.filter { !shelf.contains($0) }
        UserDefaults.standard.set(shelf.map(\.path), forKey: Pref.shelfItems)
    }

    func removeFromShelf(_ url: URL) {
        shelf.removeAll { $0 == url }
        UserDefaults.standard.set(shelf.map(\.path), forKey: Pref.shelfItems)
    }

    func clearShelf() {
        shelf = []
        UserDefaults.standard.set([String](), forKey: Pref.shelfItems)
    }

    /// "Mac sempre sveglio": an idle-sleep assertion, held only while the app runs (never persisted).
    private(set) var keepAwake = false
    @ObservationIgnored private var awakeAssertion: IOPMAssertionID = 0
    @ObservationIgnored private var noticeHide: DispatchWorkItem?
    /// Highest threshold already announced per provider/window, so each crossing is shown once.
    @ObservationIgnored private var announced: [String: Double] = [:]
    @ObservationIgnored private var toastHide: DispatchWorkItem?
    @ObservationIgnored private var alertHide: DispatchWorkItem?
    var notchSize = CGSize(width: 185, height: 32)
    var hasHardwareNotch = true
    /// Size of the transparent window the notch is drawn in: the panel has to fit inside it.
    var canvas = CGSize(width: 820, height: 760)
    private(set) var tapActive = false
    /// The frontmost app covers the notch screen (video, game…): ambient wings step aside, HUDs still show.
    var fullscreenApp = false
    /// Laid-out size of the black shape, reported by the view; the window controller hit-tests against it.
    /// The black shape in the panel (top-left origin): asymmetric wings put it off centre.
    @ObservationIgnored var shapeFrame: CGRect = .zero
    /// The split-off bubbles beside it (same space), by position (1 right, 2 left), for the same hit-testing.
    /// The file shelf in the open panel (same space), zero when it is not there.
    @ObservationIgnored var shelfFrame: CGRect = .zero
    @ObservationIgnored var bubbleFrames: [Int: CGRect] = [:]

    @ObservationIgnored private var hudHide: DispatchWorkItem?
    @ObservationIgnored private var chargeHide: DispatchWorkItem?

    func start() {
        controls.onExternalChange = { [unowned self] kind in showHUD(kind) }
        battery.onPlugged = { [unowned self] in flashCharging() }
        battery.onFull = { [unowned self] in flashCharging() }
        battery.onEstimate = { [unowned self] in flashCharging() }
        controls.onOutputChange = { [unowned self] in
            guard Pref.bool(Pref.liveOutputChange), !expanded else { return }
            outputFlash = true
            flash(&outputHide, seconds: 4) { $0.outputFlash = false } // room for the AirPods battery to arrive
        }
        battery.onLow = { [unowned self] in
            guard Pref.bool(Pref.liveLowBattery) else { return }
            lowBatteryFlash = true
            flash(&lowHide, seconds: 4.5) { $0.lowBatteryFlash = false }
        }
        media.onTrackChange = { [unowned self] in
            guard Pref.bool(Pref.liveTrackChange), !expanded else { return }
            trackToast = true
            flash(&toastHide, seconds: 3.5) { $0.trackToast = false }
        }
        usage.onUpdate = { [unowned self] in checkUsageAlerts(announce: true) }
        keys.shouldHandle = { [unowned self] key in
            guard Pref.bool(Pref.replaceSystemHUD) else { return false }
            switch key {
            case .volumeUp, .volumeDown, .mute: return Pref.bool(Pref.hudVolume) && controls.hasVolume
            case .brightnessUp, .brightnessDown: return Pref.bool(Pref.hudBrightness) && controls.hasBrightness
            case .keyboardUp, .keyboardDown: return Pref.bool(Pref.hudKeyboard) && controls.hasKeyboard
            }
        }
        keys.perform = { [unowned self] key, flags in handleKey(key, flags) }
        files.onNew = { [unowned self] url, kind in
            let shelve = Pref.bool(Pref.filesToShelf)
            if shelve { addToShelf([url]) }
            show(kind == .download
                 ? Notice(symbol: "arrow.down.circle.fill", text: url.lastPathComponent, detail: shelve ? "sulla mensola" : "scaricato")
                 : Notice(symbol: "camera.viewfinder", text: "Screenshot", detail: shelve ? "sulla mensola" : "salvato"))
        }
        devices.onLow = { [unowned self] d in
            guard Pref.bool(Pref.liveDeviceLow) else { return }
            show(Notice(symbol: d.symbol, text: "\(d.name) al \(d.level)%", detail: "da ricaricare"))
        }
        stats.onAlert = { [unowned self] text, detail in
            guard Pref.bool(Pref.liveStatsAlerts) else { return }
            show(Notice(symbol: "exclamationmark.triangle.fill", text: text, detail: detail))
        }
        calendar.onSoon = { [unowned self] next in
            guard Pref.bool(Pref.liveCalendar) else { return }
            show(Notice(symbol: "calendar", text: next.title, detail: "tra 5 min"))
        }
        media.start()
        controls.start()
        battery.start()
        usage.start()
        applyPrefs()
        checkUsageAlerts(announce: false) // cached numbers already seen: do not re-announce them on launch
        applyKeyTapPref()
    }

    /// Mirrors macOS: ⌥ alone opens the matching Settings pane, ⌥⇧ moves in quarter steps,
    /// and the volume "pop" follows the system preference (⇧ inverts it).
    private func handleKey(_ key: MediaKeyTap.Key, _ flags: NSEvent.ModifierFlags) {
        let kind: HUDKind = switch key {
        case .volumeUp, .volumeDown, .mute: .volume
        case .brightnessUp, .brightnessDown: .brightness
        case .keyboardUp, .keyboardDown: .keyboard
        }
        if flags.contains(.option) && !flags.contains(.shift) {
            let pane = switch kind {
            case .volume: "com.apple.Sound-Settings.extension"
            case .brightness: "com.apple.Displays-Settings.extension"
            case .keyboard: "com.apple.Keyboard-Settings.extension"
            }
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:\(pane)")!)
            return
        }
        let fine = flags.contains([.option, .shift])
        switch key {
        case .volumeUp, .volumeDown:
            controls.step(.volume, up: key == .volumeUp, fine: fine)
            let feedback = UserDefaults.standard.integer(forKey: "com.apple.sound.beep.feedback") == 1
            if feedback != flags.contains(.shift) && !controls.muted { Self.playVolumeFeedback() }
        case .mute: controls.setMuted(!controls.muted)
        case .brightnessUp, .brightnessDown: controls.step(.brightness, up: key == .brightnessUp, fine: fine)
        case .keyboardUp, .keyboardDown: controls.step(.keyboard, up: key == .keyboardUp, fine: fine)
        }
        showHUD(kind)
    }

    private static let feedbackSound = NSSound(contentsOfFile: "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff", byReference: true)

    private static func playVolumeFeedback() {
        feedbackSound?.stop()
        feedbackSound?.play()
    }

    func applyKeyTapPref() {
        if Pref.bool(Pref.replaceSystemHUD) {
            if !keys.trusted && !UserDefaults.standard.bool(forKey: "axPrompted") {
                UserDefaults.standard.set(true, forKey: "axPrompted")
                keys.requestAccess()
            }
            keys.enable { [unowned self] active in
                tapActive = active
                controls.keysHandledByTap = active
            }
        } else {
            keys.disable()
            tapActive = false
            controls.keysHandledByTap = false
        }
    }

    func showHUD(_ kind: HUDKind) {
        let enabled = switch kind {
        case .volume: Pref.bool(Pref.hudVolume)
        case .brightness: Pref.bool(Pref.hudBrightness)
        case .keyboard: Pref.bool(Pref.hudKeyboard)
        }
        guard enabled, !expanded else { return }
        hud = kind
        hudHide?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hud = nil }
        hudHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.5, Pref.double(Pref.hudDuration)), execute: work)
    }

    private func flash(_ slot: inout DispatchWorkItem?, seconds: Double, reset: @escaping (Hub) -> Void) {
        slot?.cancel()
        let work = DispatchWorkItem { [weak self] in if let self { reset(self) } }
        slot = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func checkUsageAlerts(announce: Bool) {
        for (provider, state) in usage.states {
            guard case .ok(let snapshot) = state, Pref.bool(provider.prefKey) else { continue }
            for window in snapshot.windows {
                let key = provider.rawValue + window.label
                let previous = announced[key, default: 0]
                let low = Pref.double(Pref.usageAlertLow), high = max(Pref.double(Pref.usageAlertHigh), low)
                let (level, crossed) = UsageParsing.alertBand(used: window.used, announced: previous, low: low, high: high)
                let freed = UsageParsing.freedUp(used: window.used, announced: previous, high: high)
                if (crossed || freed) && announce && Pref.bool(Pref.usageAlerts) && Pref.bool(Pref.showUsage) && !expanded {
                    alert = UsageAlert(provider: provider, window: window, freed: freed)
                    flash(&alertHide, seconds: 4.5) { $0.alert = nil }
                    Self.play(Pref.soundLimit)
                }
                announced[key] = level // drops back after the window resets
            }
        }
    }

    /// Holds the display, not just the system: once the display idles off or the screen saver starts, macOS locks the session.
    /// Closing the lid still sleeps the Mac (unless on power with an external display).
    func setKeepAwake(_ on: Bool) {
        guard on != keepAwake else { return }
        if on {
            guard IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                              "nothc7y: Mac sempre sveglio" as CFString, &awakeAssertion) == kIOReturnSuccess else { return }
        } else {
            IOPMAssertionRelease(awakeAssertion)
        }
        keepAwake = on
    }

    /// `nothc7y://notify?…` from Resources/nothc7y-notify (scripts, Claude Code hooks).
    func handle(url: URL) {
        guard url.scheme == "nothc7y", url.host == "notify",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return }
        let query = Dictionary(items.compactMap { i in i.value.map { (i.name, $0) } }, uniquingKeysWith: { first, _ in first })
        if query["source"] == "claude", let session = query["session"], !session.isEmpty {
            trackClaude(session: session, event: query["event"] ?? "", project: query["project"] ?? "", transcript: query["transcript"] ?? "")
        }
        guard Pref.bool(Pref.liveNotices), let notice = Notice(query: query) else { return }
        show(notice)
        if notice.claude { Self.play(Pref.soundAttention) }
    }

    func show(_ notice: Notice) {
        self.notice = notice
        flash(&noticeHide, seconds: 4.5) { $0.notice = nil }
    }

    private func trackClaude(session: String, event: String, project: String, transcript: String) {
        switch event {
        case "UserPromptSubmit" where Pref.bool(Pref.liveClaudeWorking):
            claudeRuns[session] = ClaudeRun(project: project.isEmpty ? "Claude Code" : project,
                                            since: claudeRuns[session]?.since ?? .now, transcript: transcript)
        case "Stop", "SessionEnd":
            claudeRuns[session] = nil
        default:
            return
        }
        // An interrupted turn (Esc) sends no Stop: drop sessions whose transcript went quiet for 10 minutes.
        if claudeRuns.isEmpty {
            claudeSweep?.invalidate()
            claudeSweep = nil
        } else if claudeSweep == nil {
            claudeSweep = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let hub = Hub.shared
                    hub.claudeRuns = hub.claudeRuns.filter { _, run in
                        let touched = (try? FileManager.default.attributesOfItem(atPath: run.transcript)[.modificationDate]) as? Date
                        return Date.now.timeIntervalSince(touched ?? run.since) < 600
                    }
                    if hub.claudeRuns.isEmpty { hub.claudeSweep?.invalidate(); hub.claudeSweep = nil }
                }
            }
        }
    }

    /// Starts or stops each optional service to match Settings (called at launch and on every preference change).
    func applyPrefs() {
        files.setEnabled(Pref.bool(Pref.liveFiles))
        devices.setEnabled(Pref.bool(Pref.showDevices) || Pref.bool(Pref.liveDeviceLow))
        stats.configure(panelOpen: expanded && Pref.statsVisible, alerts: Pref.bool(Pref.liveStatsAlerts))
        calendar.setEnabled(Pref.bool(Pref.showCalendar) || Pref.bool(Pref.liveCalendar))
        if !Pref.bool(Pref.liveClaudeWorking) { claudeRuns = [:] }
    }

    /// A system sound picked in Settings ("" = silent).
    static func play(_ key: String) {
        guard let name = UserDefaults.standard.string(forKey: key), !name.isEmpty else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    /// Dev hook for screenshots without a pointer (`-NCDebugState …`).
    func debug(_ state: String) {
        switch state {
        case "awake": setKeepAwake(true); setExpanded(true)
        case "awakeidle": setKeepAwake(true)
        case "split": // Claude at work, keep-awake (and the music, if playing), then a HUD on top pushes them aside
            claudeRuns["a"] = ClaudeRun(project: "nothc7y", since: .now.addingTimeInterval(-95), transcript: "")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.setKeepAwake(true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { self.showHUD(.volume) }
        case "working":
            claudeRuns["a"] = ClaudeRun(project: "nothc7y", since: .now.addingTimeInterval(-260), transcript: "")
            claudeRuns["b"] = ClaudeRun(project: "MART", since: .now.addingTimeInterval(-30), transcript: "")
        case "download": files.onNew?(URL(fileURLWithPath: NSHomeDirectory() + "/Downloads/fattura-dicembre.pdf"), .download)
        case "notice": handle(url: URL(string: "nothc7y://notify?source=claude&event=Notification&type=permission_prompt&project=nothc7y")!)
        case "expanded":
            setExpanded(true)
            // `-NCDebugPointer x,y`: a fake hover point in panel coordinates, for hover screenshots.
            let xy = (UserDefaults.standard.string(forKey: "NCDebugPointer") ?? "").split(separator: ",").compactMap { Double($0) }
            if xy.count == 2 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.updateHover(at: CGPoint(x: xy[0], y: xy[1])) } }
        case "hud": showHUD(.volume)
        case "charging": flashCharging()
        case "lowbattery": battery.onLow?()
        case "settings": SettingsWindow.show(tab: UserDefaults.standard.integer(forKey: "NCSettingsTab"))
        case "track": media.onTrackChange?()
        case "output": outputFlash = true
        case "batteryhover": setExpanded(true); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.updateHover(at: CGPoint(x: self.batteryChipFrame.midX, y: self.batteryChipFrame.midY)) }
        #if DEBUG
        case "longtitle":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self.media.debugFakeTitle("Bohemian Rhapsody - Remastered 2011 (Live at Wembley Stadium, July 1986)")
                self.setExpanded(true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.updateHover(at: CGPoint(x: 330, y: 158)) } // over the title
            }
        case "pace":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { // after the launch refresh
                self.usage.debugSet(.claude, UsageSnapshot(windows: [
                    UsageWindow(label: "5h", used: 0.7, resetsAt: .now.addingTimeInterval(2.5 * 3600), length: 5 * 3600),
                    UsageWindow(label: "7g", used: 0.22, resetsAt: .now.addingTimeInterval(70 * 3600), length: 7 * 86400)], plan: "pro"))
                self.setExpanded(true)
            }
        case "history":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self.usage.debugHistory()
                self.setExpanded(true)
                let xy = (UserDefaults.standard.string(forKey: "NCDebugPointer") ?? "").split(separator: ",").compactMap { Double($0) }
                if xy.count == 2 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.updateHover(at: CGPoint(x: xy[0], y: xy[1])) } }
            }
        case "shelf":
            // Not saved: the Debug build shares the real app's defaults.
            shelf = ["project.yml", "Resources/nothc7y-notify", "Sources/App.swift"].map { URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/" + $0) }
            if UserDefaults.standard.bool(forKey: "NCShelfEmpty") { shelf = []; fileDragActive = true }
            setExpanded(true)
        case "hud100": // 99 → 100 → 99: the resize animation
            controls.debugKeyboard(0.99); showHUD(.keyboard)
            for (t, v) in [(1.0, 1.0), (2.0, 0.99)] {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) { self.controls.debugKeyboard(v); self.showHUD(.keyboard) }
            }
        case "airpods": controls.debugOutputBattery(BudsBattery(left: 100, right: 96, caseLevel: 27)); outputFlash = true
        case "chargingtime": battery.debugFakeCharging(minutesToFull: 83); flashCharging()
        case "chargeidle": battery.debugFakeCharging(minutesToFull: 83)
        case "chargingpanel": battery.debugFakeCharging(minutesToFull: 83); setExpanded(true)
        #endif
        case "alert": alert = UsageAlert(provider: .claude, window: UsageWindow(label: "5h", used: 0.92, resetsAt: nil))
        case "freed": alert = UsageAlert(provider: .claude, window: UsageWindow(label: "5h", used: 0, resetsAt: nil), freed: true)
        default: break
        }
    }

    /// Dev self-test (`-NCDebugState keytest -NCDebugLog <file>`): posts real volume/brightness key events,
    /// checks the tap consumed them and moved the level, then restores the exact starting values.
    func keySelfTest(log path: String) {
        var lines = ["tap=\(keys.active)"]
        let startVolume = controls.volume, startMuted = controls.muted, startBrightness = controls.brightness
        func press(_ code: Int) {
            for state in [0xA, 0xB] {
                NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                   context: nil, subtype: 8, data1: (code << 16) | (state << 8), data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
            }
        }
        press(0) // NX_KEYTYPE_SOUND_UP
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            lines.append(String(format: "volume up: %.3f -> %.3f hud=%@ (want +0.0625, volume)", startVolume, controls.volume, String(describing: hud)))
            press(3) // NX_KEYTYPE_BRIGHTNESS_DOWN
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                lines.append(String(format: "brightness down: %.3f -> %.3f hud=%@ (want -0.0625, brightness)", startBrightness, controls.brightness, String(describing: hud)))
                controls.setVolume(startVolume)
                controls.setMuted(startMuted)
                controls.setBrightness(startBrightness)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in
                    controls.refreshAll()
                    lines.append(String(format: "restored volume %.3f brightness %.3f", controls.volume, controls.brightness))
                    try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
                }
            }
        }
    }

    func flashCharging() {
        guard Pref.bool(Pref.liveCharging) else { return }
        chargingFlash = true
        chargeHide?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.chargingFlash = false }
        chargeHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    func setExpanded(_ value: Bool) {
        guard value != expanded else { return }
        expanded = value
        controls.panelOpen = value
        stats.configure(panelOpen: value && Pref.statsVisible, alerts: Pref.bool(Pref.liveStatsAlerts))
        if value { devices.read() }
        updateHover(at: nil)
        if value {
            hud = nil
            trackToast = false
            outputFlash = false
            alert = nil
            controls.refreshAll()
            usage.refresh(maxAge: 180) // hovering often must not hammer the rate-limited usage endpoints
            if Pref.bool(Pref.haptics) { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
        }
    }

    /// The most used window among the enabled providers, for the optional idle indicator.
    var peakUsage: (provider: Provider, window: UsageWindow)? {
        guard Pref.bool(Pref.showUsage) else { return nil }
        return Provider.allCases.compactMap { p -> (provider: Provider, window: UsageWindow)? in
            guard Pref.bool(p.prefKey), case .ok(let snapshot) = usage.states[p],
                  let w = snapshot.windows.max(by: { $0.used < $1.used }) else { return nil }
            return (p, w)
        }.max { $0.window.used < $1.window.used }
    }

    /// Everything that wants the closed notch right now, most important first (empty: idle). The view puts the first
    /// in the notch and, as Settings allow, the next two in bubbles beside it. Repeats of the same thing are left out.
    func activities(liveNowPlaying: Bool, idleUsage: Bool = false, idleCharging: Bool = false) -> [NotchMode] {
        if expanded { return [.expanded] }
        let ambient = !(fullscreenApp && Pref.bool(Pref.hideLiveInFullscreen))
        let toast = trackToast && media.track != nil && ambient
        var list: [NotchMode] = []
        if let hud { list.append(.hud(hud)) }
        if alert != nil { list.append(.alert) }
        if notice != nil { list.append(.notice) }
        if outputFlash { list.append(.output) }
        if chargingFlash || lowBatteryFlash { list.append(.charging) }
        if toast { list.append(.track) }
        if !claudeRuns.isEmpty && ambient { list.append(.working) }
        if liveNowPlaying && media.recentlyActive && ambient && !toast { list.append(.playing) }
        if idleCharging && battery.charging && battery.minutesToFull != nil && ambient && !chargingFlash { list.append(.chargeTime) }
        if idleUsage && peakUsage != nil && ambient && alert == nil { list.append(.usage) }
        if keepAwake && ambient { list.append(.awake) }
        return list
    }
}

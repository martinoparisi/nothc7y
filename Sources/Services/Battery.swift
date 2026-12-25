import Foundation
import IOKit.ps
import Observation

@Observable
final class Battery {
    private(set) var present = false
    private(set) var level: Double = 0          // 0...1
    private(set) var onAC = false
    private(set) var charging = false
    /// Charge finished (100 %, or the macOS charge limit).
    private(set) var charged = false
    /// The connected charger's rating, e.g. 30 W.
    private(set) var adapterWatts: Int?
    private(set) var minutesToFull: Int?
    private(set) var minutesToEmpty: Int?
    private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    /// Fired when the Mac goes from battery to a charger.
    @ObservationIgnored var onPlugged: (() -> Void)?
    /// Fired once when, on battery, the level drops through 20 % and again through 10 %.
    @ObservationIgnored var onLow: (() -> Void)?
    /// Fired once per charger session when the charge completes.
    @ObservationIgnored var onFull: (() -> Void)?
    /// Fired once, shortly after plugging in, when macOS has worked out the time to full
    /// (it says "calculating" for a while, so the plug-in notice usually has no time yet).
    @ObservationIgnored var onEstimate: (() -> Void)?
    private var source: CFRunLoopSource?
    private var tracker = ChargeTracker()
    private var poll: Timer?

    func start() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            MainActor.assumeIsolated { Unmanaged<Battery>.fromOpaque(context).takeUnretainedValue().read() }
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
        read()
        // Power-source notifications do not cover every estimate update: re-read now and then.
        poll = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in
            MainActor.assumeIsolated { self.read() }
        }
        poll?.tolerance = 5
    }

    /// Low Power Mode needs root. The first time, one admin prompt installs a sudoers rule that allows only
    /// `pmset -a lowpowermode 0` and `... 1`, so later clicks are silent.
    static func setLowPower(_ on: Bool) {
        let value = on ? "1" : "0"
        Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
            p.arguments = ["-n", "/usr/bin/pmset", "-a", "lowpowermode", value]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil {
                p.waitUntilExit()
                if p.terminationStatus == 0 { return }
            }
            await MainActor.run { installLowPowerRule(then: value) }
        }
    }

    private static func installLowPowerRule(then value: String) {
        let user = NSUserName()
        guard !user.isEmpty, user.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else { return }
        let rule = "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a lowpowermode 0, /usr/bin/pmset -a lowpowermode 1"
        // Written inside the root-only sudoers.d under a dotted name (sudo skips those), checked, then renamed.
        let shell = "umask 0337; F=/etc/sudoers.d/.nothc7y.tmp; printf '%s\\n' '# nothc7y: risparmio energetico dalla notch' '\(rule)' > $F"
            + " && /usr/sbin/visudo -cf $F >/dev/null && mv $F /etc/sudoers.d/nothc7y || { rm -f $F; exit 1; }; /usr/bin/pmset -a lowpowermode \(value)"
        let script = "do shell script \"\(shell)\" with prompt \"nothc7y vuole attivare e disattivare il risparmio energetico dalla notch. La password serve solo questa volta.\" with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
    }

    #if DEBUG
    /// Screenshot hook: pretend to be charging with an estimate.
    func debugFakeCharging(minutesToFull: Int) {
        onAC = true; charging = true; charged = false; self.minutesToFull = minutesToFull; adapterWatts = 30
        poll?.invalidate()
    }
    #endif

    private func read() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              let battery = list.lazy.compactMap({ IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] })
                .first(where: { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }) else {
            present = false
            return
        }
        present = true
        let current = battery[kIOPSCurrentCapacityKey] as? Double ?? 0
        let max = battery[kIOPSMaxCapacityKey] as? Double ?? 100
        level = max > 0 ? current / max : 0
        onAC = battery[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        charging = battery[kIOPSIsChargingKey] as? Bool ?? false
        charged = battery[kIOPSIsChargedKey] as? Bool ?? false
        let adapter = onAC ? IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] : nil
        adapterWatts = (adapter?[kIOPSPowerAdapterWattsKey] as? Int).flatMap { $0 > 0 ? $0 : nil }
        let full = battery[kIOPSTimeToFullChargeKey] as? Int ?? -1
        let empty = battery[kIOPSTimeToEmptyKey] as? Int ?? -1
        minutesToFull = full > 0 ? full : nil
        minutesToEmpty = empty > 0 ? empty : nil
        let events = tracker.update(PowerReading(onAC: onAC, charging: charging, charged: charged, level: level,
                                                 minutesToFull: minutesToFull), now: .now)
        for event in events {
            switch event {
            case .plugged: onPlugged?()
            case .estimate: onEstimate?()
            case .full: onFull?()
            case .low: onLow?()
            }
        }
    }
}

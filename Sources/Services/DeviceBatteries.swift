import Foundation
import IOKit
import Observation

/// Bluetooth mice, keyboards and trackpads that report a battery level (Magic devices and most HID peripherals).
@Observable
final class DeviceBatteries {
    struct Device: Equatable, Identifiable {
        var id: String { name }
        let name: String
        let level: Int

        var symbol: String {
            let n = name.lowercased()
            if n.contains("mouse") { return "magicmouse.fill" }
            if n.contains("keyboard") || n.contains("tastiera") { return "keyboard.fill" }
            if n.contains("trackpad") { return "rectangle.and.hand.point.up.left.fill" }
            return "dot.radiowaves.right"
        }
    }

    private(set) var devices: [Device] = []
    /// Fired once when a device drops to 20 %, again only after it was charged above 25 %.
    @ObservationIgnored var onLow: ((Device) -> Void)?
    @ObservationIgnored private var warned: Set<String> = []
    @ObservationIgnored private var timer: Timer?

    func setEnabled(_ on: Bool) {
        if on, timer == nil {
            read()
            timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in MainActor.assumeIsolated { self.read() } }
            timer?.tolerance = 30
        } else if !on {
            timer?.invalidate()
            timer = nil
            devices = []
        }
    }

    func read() {
        guard timer != nil || devices.isEmpty else { return }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        var found: [String: Int] = [:]
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> Any? { IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
            if let level = property("BatteryPercent") as? Int, let name = property("Product") as? String, !name.isEmpty {
                found[name] = level
            }
        }
        let list = found.map { Device(name: $0.key, level: $0.value) }.sorted { $0.name < $1.name }
        if list != devices { devices = list }
        for d in list {
            if d.level <= 20, warned.insert(d.name).inserted { onLow?(d) }
            if d.level > 25 { warned.remove(d.name) }
        }
    }
}

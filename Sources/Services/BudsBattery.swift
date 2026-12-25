import Foundation

/// Battery of Bluetooth headphones (AirPods: each bud and the case), as macOS reports it.
nonisolated struct BudsBattery: Equatable, Sendable {
    var left: Int?
    var right: Int?
    var caseLevel: Int?
    /// Single-battery headphones.
    var main: Int?

    /// The buds as one number, like iPhone shows them: the lower of the two.
    var buds: Int? { [left, right].compactMap { $0 }.min() ?? main }

    /// From `system_profiler SPBluetoothDataType -json`: the connected device called `name`, nil without levels.
    static func parse(_ data: Data, name: String) -> BudsBattery? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = root["SPBluetoothDataType"] as? [[String: Any]] else { return nil }
        for section in sections {
            for device in section["device_connected"] as? [[String: Any]] ?? [] {
                for (deviceName, value) in device where deviceName.caseInsensitiveCompare(name) == .orderedSame {
                    guard let p = value as? [String: Any] else { continue }
                    let level = { (key: String) in (p[key] as? String).flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "% "))) } }
                    let b = BudsBattery(left: level("device_batteryLevelLeft"), right: level("device_batteryLevelRight"),
                                        caseLevel: level("device_batteryLevelCase"), main: level("device_batteryLevelMain"))
                    return b.buds == nil ? nil : b
                }
            }
        }
        return nil
    }

    /// Runs system_profiler (~0.1 s) off the main thread.
    static func read(name: String) async -> BudsBattery? {
        await Task.detached(priority: .utility) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            p.arguments = ["SPBluetoothDataType", "-json"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return parse(data, name: name)
        }.value
    }
}

import Darwin
import Foundation
import Observation

/// CPU, memory, network and thermal state. Samples every 2 s while the panel is open, every 10 s otherwise
/// (only for the alerts), not at all when both are off.
@Observable
final class SystemStats {
    private(set) var cpu: Double = 0                  // 0...1, all cores
    private(set) var memoryUsed: Double = 0           // bytes, like Activity Monitor's "Memory Used"
    let memoryTotal = Double(ProcessInfo.processInfo.physicalMemory)
    private(set) var down: Double = 0                 // bytes/s, Wi-Fi and Ethernet
    private(set) var up: Double = 0
    private(set) var thermal = ProcessInfo.processInfo.thermalState
    /// text, detail
    @ObservationIgnored var onAlert: ((String, String) -> Void)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var interval: TimeInterval = 0
    @ObservationIgnored private var lastTicks: (busy: UInt64, total: UInt64)?
    @ObservationIgnored private var lastNet: (rx: UInt64, tx: UInt64, at: Date)?
    @ObservationIgnored private var busySince: Date?
    @ObservationIgnored private var cpuAlerted = false

    /// panelOpen: the stats row is visible; alerts: background watch for a pegged CPU or a hot Mac.
    func configure(panelOpen: Bool, alerts: Bool) {
        let wanted: TimeInterval = panelOpen ? 2 : alerts ? 10 : 0
        guard wanted != interval else { return }
        interval = wanted
        timer?.invalidate()
        timer = nil
        guard wanted > 0 else { return }
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: wanted, repeats: true) { _ in MainActor.assumeIsolated { self.sample() } }
        timer?.tolerance = wanted / 4
    }

    private func sample() {
        let now = Date()
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        if withUnsafeMutablePointer(to: &load, { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) } }) == KERN_SUCCESS {
            let t = load.cpu_ticks // user, system, idle, nice
            let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3), total = busy + UInt64(t.2)
            if let last = lastTicks, total > last.total { cpu = Double(busy - last.busy) / Double(total - last.total) }
            lastTicks = (busy, total)
        }
        var vm = vm_statistics64()
        var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        if withUnsafeMutablePointer(to: &vm, { $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
            host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &vmCount) } }) == KERN_SUCCESS {
            let pages = Double(vm.internal_page_count) - Double(vm.purgeable_count) + Double(vm.wire_count) + Double(vm.compressor_page_count)
            memoryUsed = pages * Double(getpagesize())
        }
        let (rx, tx) = Self.networkBytes()
        if let last = lastNet, rx >= last.rx, tx >= last.tx { // a 32-bit counter wrapped: skip this sample
            let dt = now.timeIntervalSince(last.at)
            down = Double(rx - last.rx) / dt
            up = Double(tx - last.tx) / dt
        }
        lastNet = (rx, tx, now)
        let newThermal = ProcessInfo.processInfo.thermalState
        if newThermal != thermal, newThermal.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
            onAlert?("Il Mac è molto caldo", newThermal == .critical ? "critico" : "rallenta")
        }
        thermal = newThermal
        if cpu > 0.9 {
            busySince = busySince ?? now
            if !cpuAlerted, now.timeIntervalSince(busySince!) > 120 {
                cpuAlerted = true
                onAlert?("CPU al massimo da 2 min", Self.topProcess())
            }
        } else if cpu < 0.6 {
            busySince = nil
            cpuAlerted = false
        }
    }

    private static func networkBytes() -> (UInt64, UInt64) {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return (0, 0) }
        defer { freeifaddrs(head) }
        var rx: UInt64 = 0, tx: UInt64 = 0
        for p in sequence(first: head, next: { $0?.pointee.ifa_next }) {
            guard let a = p?.pointee, a.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let data = a.ifa_data,
                  String(cString: a.ifa_name).hasPrefix("en") else { continue } // physical links only, not VPN tunnels
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            rx += UInt64(d.ifi_ibytes)
            tx += UInt64(d.ifi_obytes)
        }
        return (rx, tx)
    }

    /// "Xcode 312%": the busiest process, for the alert.
    private static func topProcess() -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-Aceo", "pcpu=,comm=", "-r"]
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return "" }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard let line = out.split(separator: "\n").first else { return "" }
        let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let pct = Double(parts[0]) else { return "" }
        return "\(parts[1]) \(Int(pct))%"
    }
}

import Foundation

/// One look at the battery, as IOKit reports it.
nonisolated struct PowerReading: Equatable, Sendable {
    var onAC: Bool
    var charging: Bool
    var charged: Bool
    var level: Double          // 0...1
    var minutesToFull: Int?
}

/// Turns successive readings into the notch's battery notices. Pure, so the edge cases are unit-tested.
nonisolated struct ChargeTracker: Sendable {
    enum Event: Equatable, Sendable { case plugged, estimate, full, low }

    private var last: PowerReading?
    private var announcedFull = false
    private var pluggedAt: Date?

    /// The first reading only sets the baseline: launching the app on the charger is not "plugging in".
    mutating func update(_ r: PowerReading, now: Date) -> [Event] {
        defer { last = r }
        guard let last else {
            announcedFull = r.charged
            return []
        }
        var events: [Event] = []
        if r.onAC && !last.onAC {
            pluggedAt = now
            events.append(.plugged)
        }
        // macOS says "calculating" for a while after plug-in: announce the time to full once it exists.
        if let pluggedAt, r.charging, last.minutesToFull == nil, r.minutesToFull != nil, now.timeIntervalSince(pluggedAt) > 3 {
            self.pluggedAt = nil
            if now.timeIntervalSince(pluggedAt) < 180 { events.append(.estimate) }
        }
        if !r.onAC { announcedFull = false; pluggedAt = nil }
        // Trickle top-ups at 100 % flip "charged" off and on for hours: one notice per plug-in.
        if r.onAC && last.onAC && r.charged && !announcedFull { events.append(.full) }
        if r.charged { announcedFull = true }
        if !r.onAC && [0.2, 0.1].contains(where: { last.level > $0 && r.level <= $0 }) { events.append(.low) }
        return events
    }
}

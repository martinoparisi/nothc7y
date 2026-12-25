import Foundation

/// One rate-limit window of an AI plan, e.g. "5h" at 62 % used, resetting at 14:00.
nonisolated struct UsageWindow: Equatable, Sendable, Identifiable, Codable {
    let label: String
    /// 0...1, fraction of the window already consumed.
    let used: Double
    let resetsAt: Date?
    /// The window's span (5 h, 7 days…), for pacing; nil in caches written before it existed.
    var length: TimeInterval? = nil
    var id: String { label }
}

/// One reading of a window, for the card's hover chart. Short keys: hundreds of these live in UserDefaults.
nonisolated struct UsagePoint: Equatable, Sendable, Codable {
    var t: TimeInterval // seconds since 1970
    var u: Double
}

nonisolated struct UsageSnapshot: Equatable, Sendable, Codable {
    let windows: [UsageWindow]
    let plan: String?
}

nonisolated enum UsageParseError: Error, Equatable {
    case malformed
}

/// Turns the raw answers of the three providers into `UsageSnapshot`s. Kept free of I/O so it can be tested.
nonisolated enum UsageParsing {
    /// `GET api.anthropic.com/api/oauth/usage` → five_hour / seven_day (+ per-model weekly windows when present).
    static func claude(_ data: Data, plan: String?) throws -> UsageSnapshot {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw UsageParseError.malformed }
        let week: TimeInterval = 7 * 86400
        let keys: [(String, String, TimeInterval)] = [("five_hour", "5h", 5 * 3600), ("seven_day", "7g", week),
                                                      ("seven_day_opus", "7g Opus", week), ("seven_day_sonnet", "7g Sonnet", week)]
        let windows = keys.compactMap { key, label, length -> UsageWindow? in
            guard let w = root[key] as? [String: Any], let pct = number(w["utilization"]) else { return nil }
            return UsageWindow(label: label, used: clamp(pct / 100), resetsAt: (w["resets_at"] as? String).flatMap(isoDate), length: length)
        }
        guard !windows.isEmpty else { throw UsageParseError.malformed }
        return UsageSnapshot(windows: windows, plan: plan)
    }

    /// `GET chatgpt.com/backend-api/wham/usage` (what Codex itself uses) → primary / secondary window.
    static func codex(_ data: Data) throws -> UsageSnapshot {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limits = root["rate_limit"] as? [String: Any] else { throw UsageParseError.malformed }
        let windows = ["primary_window", "secondary_window"].compactMap { key -> UsageWindow? in
            guard let w = limits[key] as? [String: Any], let pct = number(w["used_percent"]) else { return nil }
            let reset = number(w["reset_at"]).map { Date(timeIntervalSince1970: $0) }
            let length = number(w["limit_window_seconds"])
            return UsageWindow(label: length.map(windowLabel) ?? "—", used: clamp(pct / 100), resetsAt: reset, length: length)
        }
        guard !windows.isEmpty else { throw UsageParseError.malformed }
        return UsageSnapshot(windows: windows, plan: root["plan_type"] as? String)
    }

    /// `agy usage --json` → command.data.groups[].buckets[] with remaining_fraction.
    static func antigravity(_ data: Data) throws -> UsageSnapshot {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = root["command"] as? [String: Any],
              let payload = command["data"] as? [String: Any],
              let groups = payload["groups"] as? [[String: Any]] else { throw UsageParseError.malformed }
        let multiple = groups.count > 1
        let windows = groups.flatMap { group -> [UsageWindow] in
            let name = (group["name"] as? String ?? "").replacingOccurrences(of: " Models", with: "")
            return (group["buckets"] as? [[String: Any]] ?? []).compactMap { bucket in
                guard let remaining = number(bucket["remaining_fraction"]) else { return nil }
                let window = bucket["window"] as? String ?? ""
                let short = window == "weekly" ? "7g" : window
                return UsageWindow(label: multiple ? "\(short) \(name)" : short,
                                   used: clamp(1 - remaining),
                                   resetsAt: (bucket["reset_time"] as? String).flatMap(isoDate),
                                   length: window == "weekly" ? 7 * 86400 : window == "5h" ? 5 * 3600 : nil)
            }
        }
        guard !windows.isEmpty else { throw UsageParseError.malformed }
        // 5h first, like the other providers.
        return UsageSnapshot(windows: windows.sorted { $0.label.hasPrefix("5h") && !$1.label.hasPrefix("5h") }, plan: nil)
    }

    /// Claude Code's keychain item / ~/.claude/.credentials.json.
    static func claudeToken(_ data: Data, now: Date = .now) -> (token: String, plan: String?, expired: Bool)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
        let expires = number(oauth["expiresAt"]).map { Date(timeIntervalSince1970: $0 / 1000) }
        return (token, oauth["subscriptionType"] as? String, expires.map { $0 <= now } ?? false)
    }

    /// ~/.codex/auth.json
    static func codexToken(_ data: Data) -> (token: String, account: String?)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = root["tokens"] as? [String: Any],
              let token = tokens["access_token"] as? String, !token.isEmpty else { return nil }
        return (token, tokens["account_id"] as? String)
    }

    static func windowLabel(_ seconds: Double) -> String {
        let hours = (seconds / 3600).rounded()
        return hours < 24 ? "\(Int(hours))h" : "\(Int((hours / 24).rounded()))g"
    }

    /// Alert thresholds: returns the band `used` sits in (0, 0.8, 0.95) and whether it is above the last one announced.
    /// The band drops back to 0 when the window resets, so the next crossing alerts again.
    static func alertBand(used: Double, announced: Double, low: Double = 0.8, high: Double = 0.95) -> (band: Double, crossed: Bool) {
        let band = used >= high ? high : used >= low ? low : 0
        return (band, band > announced)
    }

    /// When the window runs out at the pace used so far, if that comes before it resets.
    static func projectedExhaustion(_ w: UsageWindow, now: Date) -> Date? {
        guard let length = w.length, let reset = w.resetsAt, w.used >= 0.1, w.used < 1 else { return nil }
        let elapsed = length - reset.timeIntervalSince(now)
        guard elapsed > length * 0.1 else { return nil } // too early in the window to judge a pace
        let end = now.addingTimeInterval((1 - w.used) * elapsed / w.used)
        return end < reset.addingTimeInterval(-60) ? end : nil
    }

    /// Wait after the n-th consecutive 429 (0-based): 10, 20, 40, then 60 minutes.
    static func backoff(strikes: Int) -> TimeInterval {
        min(600 * pow(2, Double(min(strikes, 3))), 3600)
    }

    /// Adds a reading to a window's history, keeping one span of it at ~120 points at most:
    /// the newest point slides forward until it is a step away from the one before, then a new one starts.
    static func appendHistory(_ points: [UsagePoint], used: Double, at now: Date, span: TimeInterval) -> [UsagePoint] {
        let t = now.timeIntervalSince1970
        var out = points.filter { $0.t > t - span && $0.t <= t }
        let point = UsagePoint(t: t, u: used)
        if out.count >= 2, out[out.count - 1].t - out[out.count - 2].t < span / 120 {
            out[out.count - 1] = point
        } else {
            out.append(point)
        }
        return out
    }

    /// A window that had been (nearly) exhausted is usable again.
    static func freedUp(used: Double, announced: Double, high: Double = 0.95) -> Bool {
        announced >= high && used < 0.5
    }

    /// "45m", "2h 10m", "3g 4h" until the window resets.
    static func resetLabel(until date: Date, now: Date) -> String {
        durationLabel(minutes: Int((date.timeIntervalSince(now) / 60).rounded(.up)))
    }

    /// "45m", "3h 35m", "2g 4h".
    static func durationLabel(minutes raw: Int) -> String {
        let minutes = max(0, raw)
        if minutes < 60 { return "\(minutes)m" }
        if minutes < 24 * 60 { return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m" }
        let hours = minutes / 60
        return hours % 24 == 0 ? "\(hours / 24)g" : "\(hours / 24)g \(hours % 24)h"
    }

    static func isoDate(_ string: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: string) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: string)
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber).map(\.doubleValue)
    }

    private static func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }
}

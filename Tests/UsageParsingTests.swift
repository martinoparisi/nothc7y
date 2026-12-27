import XCTest

final class UsageParsingTests: XCTestCase {
    func testClaude() throws {
        let json = #"{"five_hour":{"utilization":7.0,"resets_at":"2026-12-25T11:40:00+00:00"},"seven_day":{"utilization":18.0,"resets_at":"2026-12-28T09:00:00.123+00:00"},"seven_day_opus":null}"#
        let s = try UsageParsing.claude(Data(json.utf8), plan: "max")
        XCTAssertEqual(s.windows.map(\.label), ["5h", "7g"])
        XCTAssertEqual(s.windows[0].used, 0.07, accuracy: 0.0001)
        XCTAssertEqual(s.windows[0].resetsAt, UsageParsing.isoDate("2026-12-25T11:40:00Z"))
        XCTAssertNotNil(s.windows[1].resetsAt, "fractional seconds must parse")
        XCTAssertEqual(s.plan, "max")
    }

    func testCodex() throws {
        let json = #"{"plan_type":"free","rate_limit":{"primary_window":{"used_percent":48,"limit_window_seconds":2592000,"reset_at":1798630843},"secondary_window":{"used_percent":120,"limit_window_seconds":18000,"reset_at":1798630000}}}"#
        let s = try UsageParsing.codex(Data(json.utf8))
        XCTAssertEqual(s.windows.map(\.label), ["30g", "5h"])
        XCTAssertEqual(s.windows[0].used, 0.48, accuracy: 0.0001)
        XCTAssertEqual(s.windows[1].used, 1, "clamped")
        XCTAssertEqual(s.windows[0].resetsAt, Date(timeIntervalSince1970: 1798630843))
        XCTAssertEqual(s.plan, "free")
    }

    func testAntigravity() throws {
        let json = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":1,"reset_time":"2026-12-26T19:05:40Z"},{"id":"gemini-5h","window":"5h","remaining_fraction":0.25,"reset_time":"2026-12-25T14:13:06Z"}]}]}}}"#
        let s = try UsageParsing.antigravity(Data(json.utf8))
        XCTAssertEqual(s.windows.map(\.label), ["5h", "7g"])
        XCTAssertEqual(s.windows[0].used, 0.75, accuracy: 0.0001)
        XCTAssertEqual(s.windows[1].used, 0, accuracy: 0.0001)
    }

    func testAntigravityMultipleGroupsArePrefixed() throws {
        let json = #"{"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.5}]},{"name":"Claude Models","buckets":[{"window":"5h","remaining_fraction":0.9}]}]}}}"#
        XCTAssertEqual(try UsageParsing.antigravity(Data(json.utf8)).windows.map(\.label), ["5h Gemini", "5h Claude"])
    }

    func testMalformed() {
        XCTAssertThrowsError(try UsageParsing.claude(Data("{}".utf8), plan: nil))
        XCTAssertThrowsError(try UsageParsing.codex(Data(#"{"rate_limit":{}}"#.utf8)))
        XCTAssertThrowsError(try UsageParsing.antigravity(Data("not json".utf8)))
    }

    func testTokens() {
        let claude = #"{"claudeAiOauth":{"accessToken":"abc","expiresAt":1000,"subscriptionType":"max"}}"#
        let t = UsageParsing.claudeToken(Data(claude.utf8), now: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(t?.token, "abc")
        XCTAssertEqual(t?.plan, "max")
        XCTAssertEqual(t?.expired, true)
        XCTAssertNil(UsageParsing.claudeToken(Data("{}".utf8)))
        XCTAssertEqual(UsageParsing.codexToken(Data(#"{"tokens":{"access_token":"x","account_id":"y"}}"#.utf8))?.account, "y")
    }

    func testResetLabel() {
        let now = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(UsageParsing.resetLabel(until: now.addingTimeInterval(45 * 60), now: now), "45m")
        XCTAssertEqual(UsageParsing.resetLabel(until: now.addingTimeInterval(130 * 60), now: now), "2h 10m")
        XCTAssertEqual(UsageParsing.resetLabel(until: now.addingTimeInterval(3 * 86400 + 4 * 3600), now: now), "3g 4h")
        XCTAssertEqual(UsageParsing.resetLabel(until: now.addingTimeInterval(-10), now: now), "0m")
        XCTAssertEqual(UsageParsing.durationLabel(minutes: 215), "3h 35m")
        XCTAssertEqual(UsageParsing.durationLabel(minutes: 120), "2h")
    }

    func testAlertBand() {
        XCTAssertEqual(UsageParsing.alertBand(used: 0.5, announced: 0).crossed, false)
        XCTAssertEqual(UsageParsing.alertBand(used: 0.82, announced: 0).crossed, true)
        XCTAssertEqual(UsageParsing.alertBand(used: 0.9, announced: 0.8).crossed, false, "same band: once")
        XCTAssertEqual(UsageParsing.alertBand(used: 0.97, announced: 0.8).band, 0.95)
        XCTAssertEqual(UsageParsing.alertBand(used: 0.1, announced: 0.95).band, 0, "reset re-arms")
        XCTAssertEqual(UsageParsing.alertBand(used: 0.55, announced: 0, low: 0.5, high: 0.9).band, 0.5, "custom thresholds")
        XCTAssertTrue(UsageParsing.freedUp(used: 0.1, announced: 0.9, high: 0.9))
    }

    func testFreedUp() {
        XCTAssertTrue(UsageParsing.freedUp(used: 0.02, announced: 0.95))
        XCTAssertFalse(UsageParsing.freedUp(used: 0.02, announced: 0.8), "only after a real near-exhaustion")
        XCTAssertFalse(UsageParsing.freedUp(used: 0.96, announced: 0.95))
    }

    func testSectionOrderRepair() {
        XCTAssertEqual(Pref.order("media,usage,controls,shelf"), ["media", "usage", "controls", "shelf", "calendar", "stats"])
        XCTAssertEqual(Pref.order("controls,bogus,controls"), ["controls", "usage", "media", "shelf", "calendar", "stats"])
        XCTAssertEqual(Pref.order(""), ["usage", "media", "controls", "shelf", "calendar", "stats"])
        XCTAssertEqual(Pref.order("media,usage,controls"), ["media", "usage", "controls", "shelf", "calendar", "stats"], "a new section joins at the end")
    }

    func testStatsOrderRepair() {
        XCTAssertEqual(Pref.order("heat,cpu", of: Pref.stats), ["heat", "cpu", "ram", "network"])
        XCTAssertEqual(Pref.order("usage,ram,ram", of: Pref.stats), ["ram", "cpu", "network", "heat"], "ids of other lists are dropped")
        XCTAssertEqual(Set(Pref.stats), Set(Pref.statKeys.keys), "every tile has its switch")
    }

    func testFillGridRows() {
        func rows(_ count: Int, _ width: CGFloat) -> [Int] { FillGrid.rows(count: count, width: width, minItemWidth: 100, spacing: 10) }
        XCTAssertEqual(rows(0, 500), [])
        XCTAssertEqual(rows(1, 500), [1])
        XCTAssertEqual(rows(4, 430), [4], "exactly four fit")
        XCTAssertEqual(rows(4, 429), [2, 2], "rows stay even: no lonely tile")
        XCTAssertEqual(rows(5, 330), [3, 2])
        XCTAssertEqual(rows(3, 50), [1, 1, 1], "narrower than a tile")
        XCTAssertEqual(FillGrid.rows(count: 3, width: 500, minItemWidth: .infinity, spacing: 7), [1, 1, 1])
    }

    func testSwipe() {
        var s = SwipeTracker()
        XCTAssertNil(s.feed(dx: -90, dy: 0, phase: .changed), "a swipe that began elsewhere")
        XCTAssertNil(s.feed(dx: -10, dy: 0, phase: .began))
        XCTAssertNil(s.feed(dx: -20, dy: 2, phase: .changed))
        XCTAssertEqual(s.feed(dx: -20, dy: 2, phase: .changed), .left)
        XCTAssertNil(s.feed(dx: -200, dy: 0, phase: .changed), "one song per swipe")
        XCTAssertNil(s.feed(dx: 0, dy: 0, phase: .began))
        XCTAssertEqual(s.feed(dx: 45, dy: 0, phase: .changed), .right)
        XCTAssertNil(s.feed(dx: 0, dy: 0, phase: .began))
        XCTAssertNil(s.feed(dx: 50, dy: 60, phase: .changed), "vertical or slanted scroll")
        XCTAssertNil(s.feed(dx: 0, dy: 0, phase: .ended))
        XCTAssertNil(s.feed(dx: 90, dy: 0, phase: .changed), "after the fingers lift")
    }

    func testBackoff() {
        XCTAssertEqual((0...4).map { UsageParsing.backoff(strikes: $0) }, [600, 1200, 2400, 3600, 3600])
    }

    func testChargeTracker() {
        var t = ChargeTracker()
        let t0 = Date(timeIntervalSince1970: 0)
        func r(_ ac: Bool, charging: Bool = false, charged: Bool = false, level: Double = 0.5, full: Int? = nil) -> PowerReading {
            PowerReading(onAC: ac, charging: charging, charged: charged, level: level, minutesToFull: full)
        }
        XCTAssertEqual(t.update(r(true, charging: true), now: t0), [], "launch on the charger is only a baseline")
        XCTAssertEqual(t.update(r(false), now: t0), [])
        XCTAssertEqual(t.update(r(true, charging: true), now: t0.addingTimeInterval(10)), [.plugged])
        XCTAssertEqual(t.update(r(true, charging: true, full: 80), now: t0.addingTimeInterval(40)), [.estimate], "time to full arrives later")
        XCTAssertEqual(t.update(r(true, charging: true, full: 70), now: t0.addingTimeInterval(60)), [], "estimate announced once")
        XCTAssertEqual(t.update(r(true, charged: true, level: 1), now: t0.addingTimeInterval(5000)), [.full])
        XCTAssertEqual(t.update(r(true, charging: true, level: 0.97), now: t0.addingTimeInterval(6000)), [])
        XCTAssertEqual(t.update(r(true, charged: true, level: 1), now: t0.addingTimeInterval(7000)), [], "trickle top-up: no second notice")
        XCTAssertEqual(t.update(r(false, level: 0.21), now: t0.addingTimeInterval(8000)), [])
        XCTAssertEqual(t.update(r(false, level: 0.19), now: t0.addingTimeInterval(9000)), [.low])
        XCTAssertEqual(t.update(r(false, level: 0.15), now: t0.addingTimeInterval(9100)), [], "20 % only once")
        XCTAssertEqual(t.update(r(false, level: 0.1), now: t0.addingTimeInterval(9200)), [.low])
    }

    func testProjectedExhaustion() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func w(_ used: Double, resetIn hours: Double, length: Double? = 5 * 3600) -> UsageWindow {
            UsageWindow(label: "5h", used: used, resetsAt: now.addingTimeInterval(hours * 3600), length: length)
        }
        // 50 % in the first 2 h of 5: the rest goes in 2 h, an hour before the reset.
        XCTAssertEqual(UsageParsing.projectedExhaustion(w(0.5, resetIn: 3), now: now), now.addingTimeInterval(2 * 3600))
        XCTAssertNil(UsageParsing.projectedExhaustion(w(0.31, resetIn: 1), now: now), "pace lasts until the reset")
        XCTAssertNil(UsageParsing.projectedExhaustion(w(0.5, resetIn: 4.8), now: now), "too early to judge")
        XCTAssertNil(UsageParsing.projectedExhaustion(w(0.5, resetIn: 3, length: nil), now: now), "unknown span")
        XCTAssertNil(UsageParsing.projectedExhaustion(w(1, resetIn: 3), now: now), "already exhausted")
    }

    func testWindowLabel() {
        XCTAssertEqual(UsageParsing.windowLabel(18000), "5h")
        XCTAssertEqual(UsageParsing.windowLabel(604800), "7g")
    }

    func testNotice() {
        let done = Notice(query: ["source": "claude", "event": "Stop", "project": "nothc7y"])
        XCTAssertEqual(done?.text, "Claude ha finito")
        XCTAssertEqual(done?.detail, "nothc7y")
        XCTAssertEqual(Notice(query: ["source": "claude", "event": "Notification", "type": "permission_prompt"])?.text, "Claude chiede l'ok")
        XCTAssertEqual(Notice(query: ["source": "claude", "event": "Notification", "text": "Claude needs your permission to use Bash"])?.text, "Claude chiede l'ok")
        XCTAssertEqual(Notice(query: ["source": "claude", "event": "Notification", "text": "Claude is waiting for your input"])?.text, "Claude ti aspetta")
        XCTAssertEqual(Notice(query: ["source": "claude", "event": "Stop"])?.detail, "Claude Code")
        XCTAssertNil(Notice(query: ["source": "claude", "event": "PreToolUse"]))
        XCTAssertNil(Notice(query: ["text": "   "]))
        let script = Notice(query: ["text": "Build ok", "title": "MART"])
        XCTAssertEqual(script?.text, "Build ok")
        XCTAssertEqual(script?.detail, "MART")
        XCTAssertEqual(Notice(query: ["text": String(repeating: "x", count: 200)])?.text.count, 80)
    }

    func testAppendHistory() {
        let span: TimeInterval = 12000 // step = 100 s
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var h: [UsagePoint] = []
        for i in 0..<10 { h = UsageParsing.appendHistory(h, used: Double(i) / 100, at: t0.addingTimeInterval(Double(i) * 30), span: span) }
        // 30 s apart: the newest point keeps sliding until it is 100 s from the one before.
        XCTAssertLessThanOrEqual(h.count, 4)
        XCTAssertEqual(h.last?.u, 0.09)
        XCTAssertEqual(h.last?.t, t0.addingTimeInterval(270).timeIntervalSince1970)
        for i in 0..<1000 { h = UsageParsing.appendHistory(h, used: 0.5, at: t0.addingTimeInterval(300 + Double(i) * 60), span: span) }
        XCTAssertLessThanOrEqual(h.count, 122, "about one point per step over one span")
        XCTAssertGreaterThanOrEqual(h.count, 90)
        let newest = h.last!.t
        XCTAssertTrue(h.allSatisfy { $0.t > newest - span }, "nothing older than one span")
    }

    func testBudsBattery() {
        let json = #"{"SPBluetoothDataType":[{"device_connected":[{"Mouse":{"device_minorType":"Mouse"}},{"AirPods di Marty":{"device_batteryLevelCase":"27%","device_batteryLevelLeft":"100%","device_batteryLevelRight":"90%"}}],"device_not_connected":[{"Echo":{"device_batteryLevelMain":"50%"}}]}]}"#
        let b = BudsBattery.parse(Data(json.utf8), name: "airpods di marty")
        XCTAssertEqual(b, BudsBattery(left: 100, right: 90, caseLevel: 27, main: nil))
        XCTAssertEqual(b?.buds, 90)
        XCTAssertNil(BudsBattery.parse(Data(json.utf8), name: "Echo"), "only connected devices")
        XCTAssertNil(BudsBattery.parse(Data(json.utf8), name: "Mouse"), "no levels")
        XCTAssertNil(BudsBattery.parse(Data("junk".utf8), name: "x"))
    }

    func testSpectrumBands() {
        func run(_ hz: Double) -> [Float] {
            var a = SpectrumAnalyzer()
            for frame in 0..<20 {
                let samples = (0..<SpectrumAnalyzer.size).map { n in
                    Float(0.5 * sin(2 * .pi * hz * Double(frame * SpectrumAnalyzer.size + n) / 48_000))
                }
                a.process(samples, sampleRate: 48_000)
            }
            return a.levels
        }
        let bass = run(60), treble = run(8_000), mid = run(800)
        XCTAssertEqual(bass.firstIndex(of: bass.max()!), 0, "\(bass)")
        XCTAssertEqual(mid.firstIndex(of: mid.max()!), 2, "\(mid)")
        XCTAssertEqual(treble.firstIndex(of: treble.max()!), 4, "\(treble)")
        XCTAssertLessThan(bass[4], 0.2, "no treble in a bass tone: \(bass)")
        var silent = SpectrumAnalyzer()
        silent.process([Float](repeating: 0, count: SpectrumAnalyzer.size), sampleRate: 48_000)
        XCTAssertEqual(silent.levels.max(), 0)
    }

    func testLRC() {
        let lines = LRC.parse("[ar:Artist]\n[00:01.50] Primo\n[00:10.00][01:00.25] Ritornello\n\n[00:05] Secondo\nniente")
        XCTAssertEqual(lines.map(\.text), ["Primo", "Secondo", "Ritornello", "Ritornello"])
        XCTAssertEqual(lines.map(\.time), [1.5, 5, 10, 60.25])
        XCTAssertNil(LRC.index(of: lines, at: 1))
        XCTAssertEqual(LRC.index(of: lines, at: 7), 1)
        XCTAssertEqual(LRC.index(of: lines, at: 120), 3)
    }

    func testMeetingLink() {
        XCTAssertEqual(MeetingLink.find(in: [nil, "Sala 2", "Entra: https://meet.google.com/abc-defg-hij?authuser=0 grazie"])?.absoluteString,
                       "https://meet.google.com/abc-defg-hij?authuser=0")
        XCTAssertEqual(MeetingLink.find(in: ["<https://us02web.zoom.us/j/123456789?pwd=xyz>"])?.host, "us02web.zoom.us")
        XCTAssertNil(MeetingLink.find(in: ["https://example.com/meet.google.com/x", "Ufficio"]))
    }

    func testNewFiles() {
        XCTAssertTrue(NewFiles.isFinishedDownload("report.pdf"))
        XCTAssertTrue(NewFiles.isFinishedDownload("Cartella"))
        XCTAssertFalse(NewFiles.isFinishedDownload("video.mp4.crdownload"))
        XCTAssertFalse(NewFiles.isFinishedDownload("setup.dmg.download"))
        XCTAssertFalse(NewFiles.isFinishedDownload(".DS_Store"))
        XCTAssertTrue(NewFiles.isScreenshot("Istantanea 2026-12-25 alle 21.10.00.png", customPrefix: nil))
        XCTAssertTrue(NewFiles.isScreenshot("Cattura 1.png", customPrefix: "Cattura"))
        XCTAssertFalse(NewFiles.isScreenshot("foto vacanze.png", customPrefix: nil))
        XCTAssertFalse(NewFiles.isScreenshot("Screenshot notes.txt", customPrefix: nil))
    }

    func testClaudeWorkingEventsAreNotNotices() {
        XCTAssertNil(Notice(query: ["source": "claude", "event": "UserPromptSubmit", "session": "s1"]))
        XCTAssertNotNil(Notice(query: ["source": "claude", "event": "Stop", "session": "s1"]))
    }
}

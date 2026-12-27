import AppKit
import CoreAudio
import SwiftUI

/// The panel shown on hover: AI limits first, then now playing, then the system sliders.
struct ExpandedView: View {
    let hub: Hub
    let notch: CGSize
    let accent: Color

    @AppStorage(Pref.showUsage) private var showUsage = true
    @AppStorage(Pref.usageClaude) private var usageClaude = true
    @AppStorage(Pref.usageAntigravity) private var usageAntigravity = true
    @AppStorage(Pref.usageChatGPT) private var usageChatGPT = true
    @AppStorage(Pref.usageShowRemaining) private var showRemaining = false
    @AppStorage(Pref.showNowPlaying) private var showNowPlaying = true
    @AppStorage(Pref.showSliders) private var showSliders = true
    @AppStorage(Pref.sliderVolume) private var sliderVolume = true
    @AppStorage(Pref.sliderBrightness) private var sliderBrightness = true
    @AppStorage(Pref.sliderKeyboard) private var sliderKeyboard = true
    @AppStorage(Pref.showBattery) private var showBattery = true
    @AppStorage(Pref.sectionOrder) private var sectionOrder = "usage,media,controls"
    @AppStorage(Pref.showLyrics) private var showLyrics = true
    @AppStorage(Pref.showDevices) private var showDevices = true
    @AppStorage(Pref.showStats) private var showStats = true
    @AppStorage(Pref.statCPU) private var statCPU = true
    @AppStorage(Pref.statRAM) private var statRAM = true
    @AppStorage(Pref.statNetwork) private var statNetwork = true
    @AppStorage(Pref.statHeat) private var statHeat = true
    @AppStorage(Pref.statsOrder) private var statsOrder = "cpu,ram,network,heat"
    @AppStorage(Pref.showCalendar) private var showCalendar = true
    @State private var dropTargeted = false
    @State private var sectionsHeight: CGFloat = 0

    private var providers: [Provider] {
        Provider.allCases.filter {
            switch $0 {
            case .claude: usageClaude
            case .antigravity: usageAntigravity
            case .chatgpt: usageChatGPT
            }
        }
    }

    private var stats: [String] {
        let on = ["cpu": statCPU, "ram": statRAM, "network": statNetwork, "heat": statHeat]
        return Pref.order(statsOrder, of: Pref.stats).filter { on[$0] == true }
    }

    var body: some View {
        VStack(spacing: 12) {
            topStrip
            // Everything on, on a small screen, can be taller than the window: then the sections scroll.
            // Measured once laid out: ViewThatFits would size both versions on every frame of the opening.
            let room = hub.canvas.height - notch.height - 66 // spacing, bottom padding and the shadow
            Group {
                if sectionsHeight > room {
                    ScrollView(.vertical, showsIndicators: false) { measuredSections }.frame(height: room)
                } else {
                    measuredSections
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .foregroundStyle(.white)
        // Files dropped anywhere on the panel land on the shelf.
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in Hub.shared.addToShelf([url]) }
                }
            }
            return true
        }
    }

    private var measuredSections: some View {
        sections.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { sectionsHeight = $0 }
    }

    private var sections: some View {
        VStack(spacing: 12) {
            ForEach(Pref.order(sectionOrder), id: \.self) { section($0) }
        }
    }

    @ViewBuilder
    private func section(_ id: String) -> some View {
        switch id {
        case "usage":
            if showUsage && !providers.isEmpty {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    FillGrid(minItemWidth: 150) {
                        ForEach(providers) { p in
                            UsageCard(provider: p, state: hub.usage.states[p], fetchedAt: hub.usage.fetchedAt[p], history: hub.usage.history,
                                      showRemaining: showRemaining, now: context.date, wide: providers.count == 1,
                                      signingIn: hub.usage.signingIn.contains(p), signIn: { hub.usage.signIn(p) })
                        }
                    }
                }
            }
        case "media":
            if showNowPlaying { NowPlayingSection(media: hub.media, lyrics: showLyrics ? hub.lyrics : nil, accent: accent) }
        case "calendar":
            if showCalendar, let next = hub.calendar.next { CalendarRow(next: next) }
        case "stats":
            if showStats && !stats.isEmpty { StatsRow(stats: hub.stats, tiles: stats) }
        case "shelf":
            if !hub.shelf.isEmpty || hub.fileDragActive { ShelfSection(hub: hub, targeted: dropTargeted) }
        default:
            if showSliders { sliders }
        }
    }

    // MARK: Top strip (beside the hardware notch)

    private var topStrip: some View {
        HStack(spacing: 8) {
            Button { SettingsWindow.show() } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityHint("Impostazioni")
            .accessibilityLabel("Impostazioni")
            if showDevices {
                ForEach(hub.devices.devices) { d in
                    HStack(spacing: 3) {
                        Image(systemName: d.symbol).font(.system(size: 10))
                        Text("\(d.level)%").font(.system(size: 10.5, weight: .semibold, design: .rounded)).monospacedDigit()
                    }
                    .foregroundStyle(d.level <= 20 ? Color.red : Color.secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(d.name) \(d.level) percento")
                }
            }
            Spacer(minLength: notch.width + 16)
            PanelHover { hovered in
                Button { hub.setKeepAwake(!hub.keepAwake) } label: {
                    HStack(spacing: 4) {
                        if hovered {
                            Text(hub.keepAwake ? "Sempre sveglio" : "Tieni sveglio").font(.system(size: 10, weight: .medium)).fixedSize()
                        }
                        Image(systemName: hub.keepAwake ? "cup.and.saucer.fill" : "cup.and.saucer").font(.system(size: 11))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(hub.keepAwake ? accent : .secondary)
                .accessibilityLabel(hub.keepAwake ? "Mac sempre sveglio, attivo" : "Mac sempre sveglio")
            }
            if showBattery && hub.battery.present { PanelHover { BatteryChip(battery: hub.battery, hovered: $0) }
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { hub.batteryChipFrame = $0 } }
        }
        .frame(height: notch.height)
    }

    // MARK: Sliders

    @ViewBuilder
    private var sliders: some View {
        let c = hub.controls
        let items = [sliderVolume && c.hasVolume, sliderBrightness && c.hasBrightness, sliderKeyboard && c.hasKeyboard]
        if items.contains(true) {
            HStack(spacing: 10) {
                if items[0] {
                    CapsuleSlider(label: "Volume", icon: HUDView.volumeIcon(c), value: c.muted ? 0 : c.volume,
                                  set: c.setVolume, iconAction: { c.setMuted(!c.muted) })
                        .accessibilityHint(c.outputName.isEmpty ? "Volume" : "Volume · \(c.outputName) (clic sull'icona: muto)")
                    OutputPicker(controls: c)
                }
                if items[1] {
                    CapsuleSlider(label: "Luminosità", icon: "sun.max.fill", value: c.brightness, set: c.setBrightness)
                }
                if items[2] {
                    CapsuleSlider(label: "Tastiera", icon: "light.max", value: c.keyboard, set: c.setKeyboard)
                }
            }
        }
    }
}

// MARK: - Usage

private struct UsageCard: View {
    let provider: Provider
    let state: UsageState?
    let fetchedAt: Date?
    let history: [String: [UsagePoint]]
    let showRemaining: Bool
    let now: Date
    /// The only card: its windows sit side by side instead of stretching across the panel.
    let wide: Bool
    let signingIn: Bool
    let signIn: () -> Void
    @AppStorage(Pref.usageRefreshMinutes) private var refreshMinutes = 5.0

    /// Numbers older than two refresh intervals (offline, rate-limited) say how old they are.
    private var staleMinutes: Int? {
        guard case .ok = state, let fetchedAt else { return nil }
        let minutes = Int(now.timeIntervalSince(fetchedAt) / 60)
        return Double(minutes) > refreshMinutes * 2 ? minutes : nil
    }

    private var needsLogin: Bool {
        if case .failed(_, needsLogin: true) = state { true } else { false }
    }

    var body: some View {
        PanelHover { hovered in
            if needsLogin {
                Button(action: signIn) { card(hovered: hovered, link: hovered) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Accedi a \(provider.name) dal Terminale")
            } else if let url = provider.usageURL {
                Button { NSWorkspace.shared.open(url) } label: { card(hovered: hovered, link: hovered) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Apri la pagina dei limiti di \(provider.name)")
            } else {
                card(hovered: hovered, link: false)
            }
        }
    }

    /// `hovered`: each bar shows its history instead. `link`: hovered and clickable, so the card says it opens the provider's page.
    private func card(hovered: Bool, link: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(provider.color).frame(width: 7, height: 7)
                Text(provider.name).font(.system(size: 12, weight: .semibold, design: .rounded))
                if link && !needsLogin {
                    Image(systemName: "arrow.up.right").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if let stale = staleMinutes {
                    Label(stale >= 60 ? "\(stale / 60)h" : "\(stale)m", systemImage: "clock")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHint("Dati di \(stale) minuti fa")
                }
                if case .ok(let s) = state, let plan = s.plan, !plan.isEmpty {
                    Text(plan.uppercased())
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                        .foregroundStyle(.secondary)
                }
            }
            switch state {
            case .ok(let s):
                FillGrid(minItemWidth: wide ? 150 : .infinity, spacing: wide ? 16 : 7) {
                    ForEach(s.windows.prefix(3)) { w in
                        // The chart sits over the row, same size: the card stays as clean as it is and never changes height.
                        let points = history[UsageService.historyKey(provider, w)] ?? []
                        let chart = hovered && points.count >= 2 && w.length != nil
                        row(w)
                            .opacity(chart ? 0 : 1)
                            .overlay { if chart, let span = w.length { historyRow(w, points, span: span) } }
                            .animation(.easeOut(duration: 0.18), value: chart)
                    }
                }
            case .failed(let message, needsLogin: true):
                Text(signingIn ? "Completa l'accesso nel browser" : message)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Label(signingIn ? "Riapri" : "Accedi", systemImage: "person.crop.circle")
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(hovered ? 0.24 : 0.14)))
            case .failed(let message, _):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            default:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) // as tall as its neighbours
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(link ? 0.11 : 0.07)))
        .accessibilityElement(children: .combine)
    }

    private func row(_ w: UsageWindow) -> some View {
        let shown = showRemaining ? 1 - w.used : w.used
        return PanelHover { hovered in VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(w.label).font(.system(size: 10, weight: .semibold, design: .rounded))
                if let reset = w.resetsAt {
                    // At this pace the window runs out before resetting: that matters more than the reset.
                    // Hovering always shows the clock time it resets at.
                    if !hovered, let end = UsageParsing.projectedExhaustion(w, now: now) {
                        Text("finisce ~" + Self.clock(end))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color(red: 1, green: 0.62, blue: 0.04))
                            .lineLimit(1)
                    } else {
                        Text("↻ " + (hovered ? Self.resetClock(reset) : UsageParsing.resetLabel(until: reset, now: now)))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                    }
                }
                Spacer(minLength: 2)
                Text("\(Int((shown * 100).rounded()))%")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            LevelBar(value: shown, color: Self.color(used: w.used)).frame(height: 5)
        } }
        .accessibilityHint(w.resetsAt.map { "Si azzera " + $0.formatted(.dateTime.weekday(.wide).hour().minute()) } ?? "")
        .accessibilityLabel("\(w.label): \(Int(w.used * 100)) percento usato"
                            + (UsageParsing.projectedExhaustion(w, now: now).map { ", a questo ritmo finisce verso le " + Self.clock($0) } ?? ""))
    }

    private func historyRow(_ w: UsageWindow, _ points: [UsagePoint], span: TimeInterval) -> some View {
        let shown = showRemaining ? 1 - w.used : w.used
        return HStack(spacing: 6) {
            Text(w.label).font(.system(size: 10, weight: .semibold, design: .rounded))
            Sparkline(points: points, span: span, now: now, color: Self.color(used: w.used))
                .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.white.opacity(0.06)))
            VStack(alignment: .trailing, spacing: 0) {
                Text("\(Int((shown * 100).rounded()))%")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                if let reset = w.resetsAt {
                    Text("↻ " + Self.resetClock(reset).replacingOccurrences(of: "alle ", with: ""))
                        .font(.system(size: 8.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: 60, alignment: .trailing) // same width on every row, so the charts line up
        }
        .transition(.opacity)
    }

    static func color(used: Double) -> Color { Provider.usageColor(used) }

    /// "alle 14:00" today, "lun 14:00" on another day.
    static func resetClock(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? "alle " + clock(date) : clock(date)
    }

    /// "14:00" today, "lun 14:00" on another day.
    static func clock(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}

extension Provider {
    static func usageColor(_ used: Double) -> Color {
        used < 0.6 ? Color(red: 0.19, green: 0.82, blue: 0.35) : used < 0.85 ? Color(red: 1, green: 0.62, blue: 0.04) : Color(red: 1, green: 0.27, blue: 0.23)
    }

    var color: Color {
        switch self {
        case .claude: Color(red: 0.85, green: 0.47, blue: 0.34)
        case .antigravity: Color(red: 0.34, green: 0.55, blue: 0.98)
        case .chatgpt: Color(red: 0.06, green: 0.64, blue: 0.5)
        }
    }
}

// MARK: - Now playing

private struct NowPlayingSection: View {
    let media: MediaController
    let lyrics: Lyrics?
    let accent: Color

    var body: some View {
        if let t = media.track {
            VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button { media.openSourceApp() } label: {
                    ArtworkView(image: media.artwork, size: 54, radius: 10)
                        .overlay(alignment: .bottomTrailing) {
                            if let icon = media.appIcon {
                                Image(nsImage: icon).resizable().frame(width: 20, height: 20).offset(x: 5, y: 5)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityHint(media.appName.isEmpty ? "Apri" : "Apri \(media.appName)")
                .accessibilityLabel("Apri \(media.appName)")

                VStack(alignment: .leading, spacing: 3) {
                    PanelHover { hovered in
                        MarqueeText(text: t.title.isEmpty ? "Sconosciuto" : t.title,
                                    font: .system(size: 13, weight: .semibold, design: .rounded), scrolling: hovered)
                    }
                    Text([t.artist, t.album].filter { !$0.isEmpty }.joined(separator: " — "))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if t.duration > 0 {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            ProgressRow(position: t.position(at: context.date), duration: t.duration, accent: accent, seek: media.seek)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    control("backward.fill", "Precedente", size: 15, action: media.previous)
                    control(t.playing ? "pause.fill" : "play.fill", t.playing ? "Pausa" : "Riproduci", size: 22, action: media.togglePlayPause)
                        .contentTransition(.symbolEffect(.replace))
                    control("forward.fill", "Successivo", size: 15, action: media.next)
                }
                .padding(.trailing, 4)
            }
                if let lyrics, !lyrics.lines.isEmpty {
                    LyricsLines(lines: lyrics.lines, track: t).padding(.leading, 66) // under the title, past the cover
                }
            }
            // Fetched only while the panel shows the player, once per song.
            .task(id: t.artist + "|" + t.title) { lyrics?.load(title: t.title, artist: t.artist, album: t.album, duration: t.duration) }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "music.note")
                Text("Niente in riproduzione")
                Spacer()
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
    }

    private func control(_ icon: String, _ label: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        PanelHover { hovered in
            Button(action: action) {
                Image(systemName: icon).font(.system(size: size)).frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(hovered ? 0.12 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .accessibilityLabel(label)
    }
}

/// The line being sung and the next one, following the playback position.
private struct LyricsLines: View {
    let lines: [LRC.Line]
    let track: MediaController.Track

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            let i = LRC.index(of: lines, at: track.position(at: context.date) + 0.2)
            VStack(alignment: .leading, spacing: 2) {
                Text(text(i)).font(.system(size: 13, weight: .semibold, design: .rounded))
                Text(text((i ?? -1) + 1)).font(.system(size: 11.5, design: .rounded)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeInOut(duration: 0.25), value: i)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Testo")
    }

    private func text(_ i: Int?) -> String {
        guard let i, lines.indices.contains(i) else { return i == nil ? "♪" : "" }
        return lines[i].text.isEmpty ? "♪" : lines[i].text
    }
}

/// The next event: time, how soon, and a join button when the event carries a video-call link.
private struct CalendarRow: View {
    let next: CalendarService.Next

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: next.color ?? .systemBlue)).frame(width: 4, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(next.title).font(.system(size: 12.5, weight: .semibold, design: .rounded)).lineLimit(1)
                    Text("\(Self.clock(next.start))–\(Self.clock(next.end)) · \(when(context.date))")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let link = next.link {
                    PanelHover { hovered in
                        Button { NSWorkspace.shared.open(link) } label: {
                            Label("Partecipa", systemImage: "video.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Capsule().fill(Color.green.opacity(hovered ? 0.35 : 0.22)))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.green)
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06)))
        }
        .accessibilityElement(children: .combine)
    }

    private func when(_ now: Date) -> String {
        if now >= next.start { return "in corso, finisce tra " + UsageParsing.durationLabel(minutes: max(1, Int(next.end.timeIntervalSince(now) / 60))) }
        let minutes = Int(ceil(next.start.timeIntervalSince(now) / 60))
        return Calendar.current.isDateInToday(next.start) || minutes < 120 ? "tra " + UsageParsing.durationLabel(minutes: minutes) : "domani"
    }

    private static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
}

/// CPU, memory, network and heat in small tiles: the ones picked in Settings, in that order, sharing the row.
private struct StatsRow: View {
    let stats: SystemStats
    let tiles: [String]

    var body: some View {
        FillGrid(minItemWidth: 112) {
            ForEach(tiles, id: \.self) { tile($0) }
        }
    }

    @ViewBuilder
    private func tile(_ id: String) -> some View {
        switch id {
        case "cpu":
            tile("cpu", "CPU", "\(Int((stats.cpu * 100).rounded()))%", level: stats.cpu)
        case "ram":
            tile("memorychip", "RAM", String(format: "%.1f / %.0f GB", stats.memoryUsed / 1_073_741_824, stats.memoryTotal / 1_073_741_824),
                 level: stats.memoryUsed / stats.memoryTotal)
        case "network":
            tile("arrow.up.arrow.down", "Rete", "↓\(Self.rate(stats.down)) ↑\(Self.rate(stats.up))", level: nil)
        default:
            tile("thermometer.medium", "Calore", heat.0, level: nil, tint: heat.1)
        }
    }

    private var heat: (String, Color) {
        switch stats.thermal {
        case .nominal: ("normale", .green)
        case .fair: ("tiepido", .yellow)
        case .serious: ("caldo", .orange)
        default: ("critico", .red)
        }
    }

    private func tile(_ icon: String, _ title: String, _ value: String, level: Double?, tint: Color = .white) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(tint)
            if let level { LevelBar(value: level, color: Provider.usageColor(level)).frame(height: 3) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
        .accessibilityElement(children: .combine)
    }

    private static func rate(_ bytes: Double) -> String {
        let kb = bytes / 1024
        return kb < 1000 ? "\(Int(kb)) KB/s" : String(format: "%.1f MB/s", kb / 1024)
    }
}

private struct ProgressRow: View {
    let position: Double
    let duration: Double
    let accent: Color
    let seek: (Double) -> Void
    @State private var dragging: Double?

    var body: some View {
        let shown = dragging ?? position
        HStack(spacing: 6) {
            Text(Self.time(shown)).frame(width: 34, alignment: .leading)
            GeometryReader { g in
                LevelBar(value: shown / duration, color: accent)
                    .frame(height: 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { dragging = min(max($0.location.x / g.size.width, 0), 1) * duration }
                        .onEnded { _ in
                            if let d = dragging { seek(d) }
                            dragging = nil
                        })
            }
            .frame(height: 12)
            Text("-" + Self.time(duration - shown)).frame(width: 38, alignment: .trailing)
        }
        .font(.system(size: 9.5, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .accessibilityElement()
        .accessibilityLabel("Posizione")
        .accessibilityValue(Self.time(shown))
    }

    static func time(_ s: Double) -> String {
        let t = Int(max(s, 0))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

// MARK: - Sliders & battery

private struct CapsuleSlider: View {
    let label: String
    let icon: String
    let value: Double
    let set: (Double) -> Void
    var iconAction: (() -> Void)?

    var body: some View {
        PanelHover { slider(hovered: $0) }
    }

    private func slider(hovered: Bool) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(Color.white)
                    .frame(width: max(g.size.height, g.size.width * min(max(value, 0), 1)))
                    .opacity(value <= 0 ? 0 : 1)
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(white: 0.45))
                    .frame(width: g.size.height + 6)
                    .contentShape(Rectangle())
                    .onTapGesture { iconAction?() }
                if hovered {
                    Text("\(Int((min(max(value, 0), 1) * 100).rounded()))%")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(value > 0.85 ? Color(white: 0.35) : Color.white.opacity(0.7))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 9)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).onChanged { set(min(max($0.location.x / g.size.width, 0), 1)) })
        }
        .frame(height: 24)
        .animation(.easeOut(duration: 0.08), value: value)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((value * 100).rounded())) percento")
        .accessibilityAdjustableAction { direction in
            set(value + (direction == .increment ? 1.0 / 16 : -1.0 / 16))
        }
    }
}

/// A plain button that builds its menu on click. A SwiftUI `Menu` here was the slowest thing in the panel: its label is an
/// AppKit view redrawn on every frame of the opening, and its items ask Core Audio for every device each time.
private struct OutputPicker: View {
    let controls: SystemControls

    var body: some View {
        PanelHover { hovered in
            Button { OutputMenu.show(controls) } label: {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(hovered ? .primary : .secondary)
        }
        .accessibilityHint("Uscita audio")
        .accessibilityLabel("Uscita audio: \(controls.outputName)")
    }
}

private final class OutputMenu: NSObject {
    private let controls: SystemControls
    private init(_ controls: SystemControls) { self.controls = controls }

    /// Returns once the menu closes: the target only has to live that long.
    static func show(_ controls: SystemControls) {
        let target = OutputMenu(controls), menu = NSMenu()
        for device in controls.outputDevices() {
            let item = menu.addItem(withTitle: device.name, action: #selector(pick), keyEquivalent: "")
            item.target = target
            item.tag = Int(device.id)
            item.state = device.id == controls.currentOutput ? .on : .off
        }
        withExtendedLifetime(target) { _ = menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }
    }

    @objc private func pick(_ item: NSMenuItem) { controls.selectOutput(AudioObjectID(item.tag)) }
}

private struct BatteryChip: View {
    let battery: Battery
    let hovered: Bool

    var body: some View {
        let pct = Int((battery.level * 100).rounded())
        Button { Battery.setLowPower(!battery.lowPower) } label: {
            HStack(spacing: 5) {
                // Charging: the time to full is always worth seeing. On battery: the time left, on hover.
                if let time = battery.charging || hovered ? timeText : nil {
                    Text(time)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
                Text("\(pct)%").font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit().fixedSize()
                Image(systemName: icon).font(.system(size: 13))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(battery.charging ? .green : battery.level < 0.2 ? .red : battery.lowPower ? .yellow : .white)
        .accessibilityHint(battery.lowPower ? "Clic: disattiva il risparmio energetico" : "Clic: attiva il risparmio energetico")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Batteria \(pct) percento" + (battery.lowPower ? ", risparmio energetico" : "") + (timeText.map { ", \($0)" } ?? ""))
        .accessibilityAddTraits(.isButton)
    }

    private var icon: String {
        if battery.charging { return "battery.100percent.bolt" }
        let l = battery.level
        return l > 0.87 ? "battery.100percent" : l > 0.62 ? "battery.75percent" : l > 0.37 ? "battery.50percent" : l > 0.12 ? "battery.25percent" : "battery.0percent"
    }

    /// nil only when there is nothing to say; "calcolo…" while macOS is still estimating.
    private var timeText: String? {
        if battery.charging { return battery.minutesToFull.map { "piena tra " + UsageParsing.durationLabel(minutes: $0) } ?? "calcolo…" }
        if battery.onAC { return battery.charged ? "carica completa" : "collegato, carica in pausa" }
        return battery.minutesToEmpty.map { UsageParsing.durationLabel(minutes: $0) + " rimanenti" } ?? "calcolo…"
    }
}

/// Hover for views in the panel: registers its frame, the window controller hit-tests the pointer (see `Hub.hovered`).
struct PanelHover<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @State private var id = UUID()

    var body: some View {
        let hub = Hub.shared
        let inside = hub.hovered.contains(id)
        content(inside)
            .animation(.easeOut(duration: 0.15), value: inside)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
                hub.hoverRegions[id] = frame
                hub.updateHover(at: hub.pointer) // the layout moved under a still pointer
            }
            .onDisappear {
                hub.hoverRegions[id] = nil
                hub.updateHover(at: hub.pointer)
            }
    }
}

/// One line of text; while `scrolling`, a title too long for its space glides back and forth to show the rest.
private struct MarqueeText: View {
    let text: String
    let font: Font
    let scrolling: Bool
    @State private var box: CGFloat = 0
    @State private var full: CGFloat = 0
    @State private var offset: CGFloat = 0

    var body: some View {
        let overflow = full - box > 1
        Text(text).font(font).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(scrolling && overflow ? 0 : 1)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { box = $0 }
            .background(alignment: .leading) {
                Text(text).font(font).fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { full = $0 }
            }
            .overlay(alignment: .leading) {
                if scrolling && overflow {
                    Text(text).font(font).fixedSize()
                        .offset(x: offset)
                        .onAppear {
                            offset = 0
                            withAnimation(.linear(duration: Double(full - box) / 30).delay(0.5).repeatForever(autoreverses: true)) {
                                offset = box - full
                            }
                        }
                }
            }
            .clipped()
            .mask {
                // Soft edges while gliding, so letters fade in and out instead of being cut.
                LinearGradient(stops: scrolling && overflow
                               ? [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                  .init(color: .black, location: 0.96), .init(color: .clear, location: 1)]
                               : [.init(color: .black, location: 0), .init(color: .black, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .accessibilityLabel(text)
    }
}

/// A window's use over its last span, oldest on the left (the drop is a reset). Only while hovering a card.
private struct Sparkline: View {
    let points: [UsagePoint]
    let span: TimeInterval
    let now: Date
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let t0 = now.timeIntervalSince1970 - span
            let pts = points.map { p in
                CGPoint(x: max(0, (p.t - t0) / span) * size.width, y: 1 + (1 - min(max(p.u, 0), 1)) * (size.height - 2))
            }
            guard let first = pts.first, let last = pts.last else { return }
            var line = Path()
            line.addLines(pts)
            var area = line
            area.addLine(to: CGPoint(x: last.x, y: size.height))
            area.addLine(to: CGPoint(x: first.x, y: size.height))
            area.closeSubpath()
            ctx.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.35), color.opacity(0)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: last.x - 2, y: last.y - 2, width: 4, height: 4)), with: .color(color))
        }
        .accessibilityHidden(true)
    }
}

/// Files parked on the notch: drag them out where they are needed, double-click to open, AirDrop them all.
private struct ShelfSection: View {
    let hub: Hub
    let targeted: Bool

    var body: some View {
        HStack(spacing: 8) {
            if hub.shelf.isEmpty {
                Label("Rilascia qui i file per tenerli a portata", systemImage: "tray.and.arrow.down.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 56)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(hub.shelf, id: \.self) { ShelfItem(url: $0, hub: hub) }
                    }
                }
                VStack(spacing: 8) {
                    Button {
                        NSApp.activate()
                        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: hub.shelf)
                    } label: { Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 12)) }
                        .accessibilityLabel("Invia tutto con AirDrop")
                    Button { hub.clearShelf() } label: { Image(systemName: "trash").font(.system(size: 11)) }
                        .accessibilityLabel("Svuota la mensola")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(targeted ? 0.12 : 0.06))
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(targeted ? 0.55 : 0), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        }
        .animation(.easeOut(duration: 0.15), value: targeted)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { hub.shelfFrame = $0 }
        .onDisappear { hub.shelfFrame = .zero }
    }
}

private struct ShelfItem: View {
    let url: URL
    let hub: Hub

    var body: some View {
        PanelHover { hovered in
            VStack(spacing: 3) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 34, height: 34)
                Text(url.lastPathComponent)
                    .font(.system(size: 9))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: 62)
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(hovered ? 0.1 : 0)))
            .overlay(alignment: .topTrailing) {
                if hovered {
                    Button { hub.removeFromShelf(url) } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Togli \(url.lastPathComponent) dalla mensola")
                }
            }
            .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
            .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(url.lastPathComponent)
            .accessibilityAddTraits(.isButton)
        }
    }
}


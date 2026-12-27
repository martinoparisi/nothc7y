import AppKit
import SwiftUI

// MARK: - Shape

/// The notch silhouette: concave "ears" where it meets the top edge, rounded bottom corners.
nonisolated struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let t = min(topRadius, r.width / 4), b = min(bottomRadius, (r.width - 2 * t) / 2, r.height - t)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Root

struct NotchRootView: View {
    let hub: Hub
    @AppStorage(Pref.liveNowPlaying) private var liveNowPlaying = true
    @AppStorage(Pref.expandedWidth) private var expandedWidth = 600.0
    @AppStorage(Pref.cornerRadius) private var cornerRadius = 26.0
    @AppStorage(Pref.artworkTint) private var artworkTint = true
    @AppStorage(Pref.accentHex) private var accentHex = "#FF9F0A"
    @AppStorage(Pref.idleUsage) private var idleUsage = false
    @AppStorage(Pref.idleCharging) private var idleCharging = false
    @AppStorage(Pref.usageShowRemaining) private var showRemaining = false
    @AppStorage(Pref.maxActivities) private var maxActivities = 3
    @AppStorage(Pref.hideLiveInFullscreen) private var hideLiveInFullscreen = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The mode currently on screen, to tell growing from shrinking when the next one arrives.
    @State private var shownMode: NotchMode = .idle

    var body: some View {
        let all = hub.activities(liveNowPlaying: liveNowPlaying, idleUsage: idleUsage, idleCharging: idleCharging)
        let mode = all.first ?? .idle
        let extra = Array(all.dropFirst().prefix(min(max(maxActivities, 1), 3) - 1))
        let notch = hub.notchSize
        let ear: CGFloat = mode == .expanded ? 12 : 6
        let bottom: CGFloat = switch mode {
        case .idle: 10
        case .awake, .usage, .chargeTime, .playing, .working, .charging, .output, .alert, .notice, .hud, .track: 12
        case .expanded: cornerRadius
        }
        let accent = artworkTint ? hub.media.tint.map(Color.init(nsColor:)) ?? Color(hex: accentHex) : Color(hex: accentHex)
        // Idle draws nothing over a real notch (it is black anyway), so screen recordings show no black box.
        // Without one the shape is all there is to see: it stays, except over full-screen apps.
        let hidden = mode == .idle && (hub.hasHardwareNotch || hub.fullscreenApp && hideLiveInFullscreen)
        // 9 → 10 → 100 changes the wing's width: that resize gets its own spring.
        let hudDigits = hub.hud.map { String(Int((HUDView.describe($0, hub.controls).0 * 100).rounded())).count } ?? 0

        // One container: modifiers on the bare switch would be applied to the old and the new content
        // separately, giving two shapes that cross-fade instead of one that grows.
        ZStack(alignment: Alignment(horizontal: .notchCenter, vertical: .top)) { content(mode, notch: notch, accent: accent) }
            .padding(.horizontal, ear)
            .frame(width: width(mode, notch: notch).map { $0 + 2 * ear }, height: height(mode, notch: notch), alignment: .top)
            .clipShape(NotchShape(topRadius: ear, bottomRadius: bottom))
            .background {
                // The shadow belongs to the plain shape: cast by the whole content, it would be redrawn on every frame.
                NotchShape(topRadius: ear, bottomRadius: bottom).fill(.black)
                    .shadow(color: .black.opacity(mode == .expanded ? 0.55 : 0), radius: 18, y: 8)
                    // The fade waits for the shape to shrink back behind the notch, so it never shows grey on screen.
                    .animation(hidden ? .linear(duration: 0.12).delay(0.38) : .linear(duration: 0.03)) { $0.opacity(hidden ? 0 : 1) }
            }
            // Second and third activity: bubbles that split off the shape, right then left. Drawn behind it,
            // so they emerge from under its edge.
            .background(alignment: .topTrailing) { bubble(extra.count > 0 ? extra[0] : nil, position: 1, notch: notch, accent: accent) }
            .background(alignment: .topLeading) { bubble(extra.count > 1 ? extra[1] : nil, position: 2, notch: notch, accent: accent) }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }, action: { hub.shapeFrame = $0 })
            .environment(\.colorScheme, .dark)
        // Lopsided wings stay put around the camera: the canvas is centred on the notch.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Alignment(horizontal: .notchCenter, vertical: .top))
        .animation(reduceMotion ? .easeInOut(duration: 0.18) : island(from: shownMode, to: mode), value: mode)
        .onChange(of: mode) { shownMode = $1 }
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.2), value: hudDigits) // outer: a mode change wins
        .animation(.easeInOut(duration: 0.25), value: notch)
    }

    /// Springs tuned by eye on the Dynamic Island: a lively overshoot when it grows,
    /// none when it shrinks, so closing never undershoots and flashes the real notch.
    private func island(from old: NotchMode, to new: NotchMode) -> Animation {
        if new == .expanded { return .spring(duration: 0.5, bounce: 0.28) }
        // Closing: an overshoot would dip inside the real notch and show its outline.
        if new == .idle || old == .expanded { return .spring(duration: 0.38, bounce: 0) }
        return .spring(duration: 0.45, bounce: 0.3) // wing to wing: never narrower than the notch
    }

    /// One split-off bubble, `position` 1 on the right, 2 on the left. The container always exists, so its
    /// animation drives the bubble's arrival and departure (a squeeze out of the shape with a Dynamic Island spring).
    private func bubble(_ mode: NotchMode?, position: Int, notch: CGSize, accent: Color) -> some View {
        let right = position == 1, gap: CGFloat = 2
        return ZStack {
            if let mode {
                // Same bubble while it stays occupied: it resizes and only the content swaps.
                Bubble(notch: notch) {
                    MiniActivity(mode: mode, hub: hub, notch: notch, accent: accent)
                        .id(mode)
                        .transition(reduceMotion ? .opacity : .island(scale: 0.6))
                }
                .transition(reduceMotion ? .opacity : .offset(x: right ? -28 : 28)
                        .combined(with: .scale(scale: 0.3, anchor: right ? .leading : .trailing)))
            }
        }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { hub.bubbleFrames[position] = $0.width > 0 ? $0 : nil }
        .alignmentGuide(right ? .trailing : .leading) { right ? $0[.leading] - gap : $0[.trailing] + gap }
        .animation(reduceMotion ? .easeInOut(duration: 0.18) : .spring(duration: 0.5, bounce: 0.32), value: mode)
    }

    /// nil: the wings size themselves around their content (see `Wings`).
    private func width(_ mode: NotchMode, notch: CGSize) -> CGFloat? {
        switch mode {
        case .idle: notch.width
        case .expanded: min(max(expandedWidth, notch.width + 260), hub.canvas.width - 40)
        default: nil
        }
    }

    private func height(_ mode: NotchMode, notch: CGSize) -> CGFloat? {
        switch mode {
        case .idle, .awake, .usage, .chargeTime, .playing, .working, .charging, .output, .alert, .notice, .hud, .track: notch.height
        case .expanded: nil // fits its content
        }
    }

    @ViewBuilder
    private func content(_ mode: NotchMode, notch: CGSize, accent: Color) -> some View {
        let wings: AnyTransition = reduceMotion ? .opacity : .island()
        switch mode {
        case .idle:
            Color.clear
        case .awake:
            AwakeWings(notch: notch, accent: accent)
                .transition(wings)
        case .usage:
            if let peak = hub.peakUsage {
                UsageWings(provider: peak.provider, window: peak.window, notch: notch, showRemaining: showRemaining)
                    .transition(wings)
            }
        case .chargeTime:
            ChargeTimeWings(battery: hub.battery, notch: notch)
                .transition(wings)
        case .playing:
            PlayingWings(media: hub.media, notch: notch, accent: accent)
                .transition(wings)
        case .working:
            WorkingWings(runs: Array(hub.claudeRuns.values), notch: notch)
                .transition(wings)
        case .charging:
            ChargingWings(battery: hub.battery, notch: notch, low: hub.lowBatteryFlash && !hub.chargingFlash)
                .transition(wings)
        case .output:
            OutputWings(controls: hub.controls, notch: notch)
                .transition(wings)
        case .alert:
            if let alert = hub.alert {
                AlertWings(alert: alert, notch: notch)
                    .transition(wings)
            }
        case .notice:
            if let notice = hub.notice {
                NoticeWings(notice: notice, notch: notch)
                    .transition(wings)
            }
        case .track:
            TrackToast(media: hub.media, notch: notch, accent: accent)
                .transition(wings)
        case .hud(let kind):
            HUDView(kind: kind, controls: hub.controls, notch: notch, accent: accent)
                .transition(wings)
        case .expanded:
            ExpandedView(hub: hub, notch: notch, accent: accent)
                // No scale or blur here: on a view this big they redraw every icon and text on each frame.
                .transition(.asymmetric(insertion: .opacity.animation(.smooth(duration: 0.28).delay(0.08)),
                                        removal: .opacity.animation(.smooth(duration: 0.12))))
        }
    }
}

/// A small notch-shaped bubble beside the main one; its content blurs in once the bubble is out.
private struct Bubble<Content: View>: View {
    let notch: CGSize
    @ViewBuilder let content: Content
    @State private var shown = false

    var body: some View {
        ZStack { content }
            .blur(radius: shown ? 0 : 6)
            .opacity(shown ? 1 : 0)
            .padding(.horizontal, 8)
            .frame(minWidth: notch.height - 14, maxHeight: .infinity)
            .padding(.horizontal, 6) // the ears
            .frame(height: notch.height)
            .background(Color.black)
            .clipShape(NotchShape(topRadius: 6, bottomRadius: 12))
            .foregroundStyle(.white)
            .accessibilityElement(children: .combine)
            .onAppear { withAnimation(.smooth(duration: 0.3).delay(0.12)) { shown = true } }
    }
}

/// The smallest form of each activity, for a bubble: one symbol, at most a number.
private struct MiniActivity: View {
    let mode: NotchMode
    let hub: Hub
    let notch: CGSize
    let accent: Color

    var body: some View {
        let number = Font.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit()
        let percent = "\(Int((hub.battery.level * 100).rounded()))%"
        switch mode {
        case .playing, .track:
            ArtworkView(image: hub.media.artwork, size: notch.height - 14, radius: 5)
                .opacity(hub.media.isPlaying ? 1 : 0.5)
                .accessibilityLabel("In riproduzione: \(hub.media.track?.title ?? "")")
        case .working:
            ClaudeSpinner().accessibilityLabel("Claude sta lavorando")
        case .charging where hub.lowBatteryFlash && !hub.chargingFlash:
            HStack(spacing: 3) { Image(systemName: "exclamationmark.triangle.fill"); Text(percent).font(number) }
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color(red: 1, green: 0.27, blue: 0.23))
        case .charging, .chargeTime:
            HStack(spacing: 3) { Image(systemName: "bolt.fill"); Text(percent).font(number) }
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.green)
        case .usage:
            if let peak = hub.peakUsage { dot(peak.provider, peak.window, number) }
        case .alert:
            if let alert = hub.alert { dot(alert.provider, alert.window, number) }
        case .awake:
            Image(systemName: "cup.and.saucer.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(accent)
                .accessibilityLabel("Mac sempre sveglio")
        case .output:
            Image(systemName: hub.controls.outputSymbol ?? "hifispeaker.fill").font(.system(size: 13, weight: .medium))
        case .notice:
            if let notice = hub.notice {
                Image(systemName: notice.symbol).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(notice.claude ? Provider.claude.color : .white)
                    .accessibilityLabel(notice.text)
            }
        case .hud(let kind):
            let (value, icon, _) = HUDView.describe(kind, hub.controls)
            HStack(spacing: 4) { Image(systemName: icon).font(.system(size: 11, weight: .semibold)); Text("\(Int((value * 100).rounded()))").font(number) }
        case .idle, .expanded:
            EmptyView()
        }
    }

    private func dot(_ provider: Provider, _ window: UsageWindow, _ number: Font) -> some View {
        HStack(spacing: 4) {
            Circle().fill(provider.color).frame(width: 6, height: 6)
            Text("\(Int((window.used * 100).rounded()))%").font(number).foregroundStyle(Provider.usageColor(window.used))
        }
        .accessibilityLabel("\(provider.name) \(window.label): \(Int((window.used * 100).rounded())) percento")
    }
}

/// Dynamic Island content: blurs and grows in once the shape has started to open, and leaves fast so the shape can close.
private struct IslandFX: ViewModifier {
    var blur: CGFloat, scale: CGFloat, opacity: Double, anchor: UnitPoint
    func body(content: Content) -> some View {
        content.blur(radius: blur).scaleEffect(scale, anchor: anchor).opacity(opacity)
    }
}

extension AnyTransition {
    static func island(scale: CGFloat = 0.7, anchor: UnitPoint = .center) -> AnyTransition {
        let hidden = IslandFX(blur: 8, scale: scale, opacity: 0, anchor: anchor)
        let shown = IslandFX(blur: 0, scale: 1, opacity: 1, anchor: anchor)
        return .asymmetric(
            insertion: .modifier(active: hidden, identity: shown).animation(.smooth(duration: 0.36).delay(0.1)),
            removal: .modifier(active: hidden, identity: shown).animation(.smooth(duration: 0.15)))
    }
}

// MARK: - Closed-state live activities

/// Wings that hug the notch: each side only as wide as its own content, pressed against the notch, so the notch
/// looks as small as it can. An empty (zero-width) side adds nothing. The shape is lopsided, so it reports where the
/// notch is through `.notchCenter`.
extension HorizontalAlignment {
    nonisolated private enum NotchCenter: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d.width / 2 }
    }
    /// The middle of the hardware notch: asymmetric wings line up on it, not on their own centre.
    nonisolated static let notchCenter = HorizontalAlignment(NotchCenter.self)
}

nonisolated struct Wings: Layout {
    let notchWidth: CGFloat
    /// From the content to the outer edge of the shape.
    var inset: CGFloat = 9
    /// From the content to the notch: never under the camera housing.
    var gap: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (left, right) = sides(subviews)
        return CGSize(width: left + notchWidth + right, height: proposal.height ?? subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let notchMin = bounds.minX + sides(subviews).0
        subviews[0].place(at: CGPoint(x: notchMin - gap, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: notchMin + notchWidth + gap, y: bounds.midY), anchor: .leading, proposal: .unspecified)
    }

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        guide == .notchCenter ? bounds.minX + sides(subviews).0 + notchWidth / 2 : nil
    }

    private func sides(_ subviews: Subviews) -> (CGFloat, CGFloat) {
        let w = subviews.map { $0.sizeThatFits(.unspecified).width }
        func side(_ w: CGFloat?) -> CGFloat { (w ?? 0) > 0 ? w! + inset + gap : 0 }
        return (side(w.first), side(w.count > 1 ? w.last : nil))
    }
}

private struct PlayingWings: View {
    let media: MediaController
    let notch: CGSize
    let accent: Color

    var body: some View {
        // Artwork inset the same on every side, like a compact Dynamic Island.
        Wings(notchWidth: notch.width, inset: 5, gap: 4) {
            ArtworkView(image: media.artwork, size: notch.height - 10, radius: 6)
                .opacity(media.isPlaying ? 1 : 0.5)
                .animation(.easeInOut(duration: 0.3), value: media.isPlaying)
            Visualizer(color: NSColor(accent), playing: media.isPlaying)
                .frame(width: 20, height: 14)
        }
        .frame(height: notch.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("In riproduzione: \(media.track?.title ?? "")")
    }
}

private struct ChargingWings: View {
    let battery: Battery
    let notch: CGSize
    var low = false

    var body: some View {
        let color: Color = low ? Color(red: 1, green: 0.27, blue: 0.23) : .green
        let full = !low && battery.charged
        let title = low ? "Batteria scarica" : full ? "Carica completa" : "In carica"
        let toFull = full || low ? nil : battery.minutesToFull
        Wings(notchWidth: notch.width) {
            HStack(spacing: 5) {
                Label(title, systemImage: low ? "exclamationmark.triangle.fill" : full ? "checkmark.circle.fill" : "bolt.fill")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 14, weight: .semibold))
                if !low, let watts = battery.adapterWatts {
                    Text("\(watts) W").font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
                }
                if let toFull {
                    Text("piena tra \(UsageParsing.durationLabel(minutes: toFull))")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                }
            }
            HStack(spacing: 4) {
                Text("\(Int((battery.level * 100).rounded()))%")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Image(systemName: low ? "battery.25percent" : full ? "battery.100percent" : "battery.100percent.bolt")
                    .font(.system(size: 13))
            }
        }
        .foregroundStyle(color)
        .frame(height: notch.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(Int(battery.level * 100)) percento" + (toFull.map { ", piena tra \(UsageParsing.durationLabel(minutes: $0))" } ?? ""))
    }
}

private struct OutputWings: View {
    let controls: SystemControls
    let notch: CGSize

    var body: some View {
        Wings(notchWidth: notch.width) {
            HStack(spacing: 6) {
                Image(systemName: controls.outputSymbol ?? "hifispeaker.fill")
                    .font(.system(size: 15, weight: .medium))
                if let b = controls.outputBattery, let buds = b.buds {
                    level(buds)
                    if let c = b.caseLevel {
                        Image(systemName: "airpods.chargingcase.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                            .padding(.leading, 2)
                        level(c)
                    }
                }
            }
            .animation(.easeOut(duration: 0.2), value: controls.outputBattery)
            Text(controls.outputName)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .frame(maxWidth: 150)
        }
        .foregroundStyle(.white)
        .frame(height: notch.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Uscita audio: \(controls.outputName)"
                            + (controls.outputBattery?.buds.map { ", batteria \($0) percento" } ?? ""))
    }

    private func level(_ value: Int) -> some View {
        Text("\(value)%")
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(value <= 20 ? Color(red: 1, green: 0.27, blue: 0.23) : .white)
    }
}

/// Compact, for staying up the whole charge: time to full on the left, level on the right.
private struct ChargeTimeWings: View {
    let battery: Battery
    let notch: CGSize

    var body: some View {
        let time = battery.minutesToFull.map { UsageParsing.durationLabel(minutes: $0) } ?? ""
        Wings(notchWidth: notch.width) {
            HStack(spacing: 3) {
                Image(systemName: "bolt.fill").font(.system(size: 10, weight: .bold))
                Text(time).font(.system(size: 10.5, weight: .semibold, design: .rounded)).lineLimit(1)
            }
            Text("\(Int((battery.level * 100).rounded()))%")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .foregroundStyle(.green)
        .frame(height: notch.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("In carica, \(Int((battery.level * 100).rounded())) percento, piena tra \(time)")
    }
}

private struct UsageWings: View {
    let provider: Provider
    let window: UsageWindow
    let notch: CGSize
    let showRemaining: Bool

    var body: some View {
        let shown = showRemaining ? 1 - window.used : window.used
        Wings(notchWidth: notch.width) {
            HStack(spacing: 4) {
                Circle().fill(provider.color).frame(width: 6, height: 6)
                Text(window.label).font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
            }
            Text("\(Int((shown * 100).rounded()))%")
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Provider.usageColor(window.used))
        }
        .frame(height: notch.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(provider.name), limite \(window.label): \(Int((shown * 100).rounded())) percento \(showRemaining ? "rimasto" : "usato")")
    }
}

private struct AlertWings: View {
    let alert: UsageAlert
    let notch: CGSize

    var body: some View {
        let color: Color = alert.freed ? Color(red: 0.19, green: 0.82, blue: 0.35)
            : alert.window.used >= Pref.double(Pref.usageAlertHigh) ? Color(red: 1, green: 0.27, blue: 0.23) : Color(red: 1, green: 0.62, blue: 0.04)
        Wings(notchWidth: notch.width) {
            HStack(spacing: 5) {
                Circle().fill(alert.provider.color).frame(width: 7, height: 7)
                Text(alert.provider.name).font(.system(size: 12, weight: .semibold, design: .rounded)).lineLimit(1)
            }
            HStack(spacing: 4) {
                Text(alert.window.label).font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
                Text(alert.freed ? "di nuovo libero" : "\(Int((alert.window.used * 100).rounded()))%")
                    .font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit().lineLimit(1)
            }
            .foregroundStyle(color)
        }
        .foregroundStyle(.white)
        .frame(height: notch.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(alert.freed ? "\(alert.provider.name): limite \(alert.window.label) di nuovo libero" : "\(alert.provider.name): limite \(alert.window.label) al \(Int(alert.window.used * 100)) percento")
    }
}

/// Claude Code mid-turn: the CLI's own spinner glyphs and the project on the left, time so far on the right.
private struct WorkingWings: View {
    let runs: [Hub.ClaudeRun]
    let notch: CGSize
    fileprivate static let frames = ["·", "✢", "✳", "✶", "✻", "✽", "✻", "✶", "✳", "✢"]

    var body: some View {
        let since = runs.map(\.since).min() ?? .now
        let label = runs.count == 1 ? runs[0].project : "\(runs.count) sessioni"
        TimelineView(.periodic(from: .now, by: 0.12)) { context in
            let seconds = Int(context.date.timeIntervalSince(since))
            Wings(notchWidth: notch.width) {
                HStack(spacing: 6) {
                    Text(Self.frames[Int(context.date.timeIntervalSinceReferenceDate / 0.12) % Self.frames.count])
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Provider.claude.color)
                        .frame(width: 12)
                    Text(label).font(.system(size: 11.5, weight: .semibold, design: .rounded)).lineLimit(1)
                }
                .frame(maxWidth: 160)
                Text(seconds < 60 ? "\(seconds)s" : UsageParsing.durationLabel(minutes: seconds / 60))
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.white)
        .frame(height: notch.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Claude sta lavorando: \(label)")
    }
}

/// The Claude Code CLI's spinner glyph, alone.
private struct ClaudeSpinner: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.12)) { context in
            Text(WorkingWings.frames[Int(context.date.timeIntervalSinceReferenceDate / 0.12) % WorkingWings.frames.count])
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Provider.claude.color)
                .frame(width: 12)
        }
    }
}

/// "Mac sempre sveglio" on, nothing else to show: just the cup beside the notch.
private struct AwakeWings: View {
    let notch: CGSize
    let accent: Color

    var body: some View {
        Wings(notchWidth: notch.width, inset: 8, gap: 5) {
            Image(systemName: "cup.and.saucer.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(accent)
            Color.clear.frame(width: 0)
        }
        .frame(height: notch.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mac sempre sveglio")
    }
}

/// A script or Claude Code: what happened on the left, where on the right.
private struct NoticeWings: View {
    let notice: Notice
    let notch: CGSize

    var body: some View {
        Wings(notchWidth: notch.width) {
            HStack(spacing: 6) {
                Image(systemName: notice.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(notice.claude ? Provider.claude.color : .white)
                Text(notice.text).font(.system(size: 11.5, weight: .semibold, design: .rounded)).lineLimit(1)
            }
            .frame(maxWidth: 190)
            Text(notice.detail)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: 130)
        }
        .foregroundStyle(.white)
        .frame(height: notch.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(notice.detail.isEmpty ? notice.text : "\(notice.text), \(notice.detail)")
    }
}

/// Song change, beside the notch: artwork and title on the left, artist and waves on the right.
private struct TrackToast: View {
    let media: MediaController
    let notch: CGSize
    let accent: Color

    var body: some View {
        Wings(notchWidth: notch.width, inset: 5) {
            HStack(spacing: 7) {
                ArtworkView(image: media.artwork, size: notch.height - 10, radius: 6)
                Text(media.track?.title ?? "").font(.system(size: 11.5, weight: .semibold, design: .rounded)).lineLimit(1)
            }
            .frame(maxWidth: 170)
            HStack(spacing: 7) {
                Text(media.track?.artist ?? "").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Visualizer(color: NSColor(accent), playing: media.isPlaying).frame(width: 20, height: 14)
            }
            .frame(maxWidth: 140)
        }
        .foregroundStyle(.white)
        .frame(height: notch.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ora in riproduzione: \(media.track?.title ?? ""), \(media.track?.artist ?? "")")
    }
}

struct HUDView: View {
    let kind: HUDKind
    let controls: SystemControls
    let notch: CGSize
    let accent: Color

    var body: some View {
        let (value, icon, label) = HUDView.describe(kind, controls)
        Wings(notchWidth: notch.width) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 20, alignment: .trailing)
            HStack(spacing: 6) {
                LevelBar(value: value, color: .white).frame(width: 44, height: 5)
                Text("\(Int((value * 100).rounded()))")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .fixedSize() // "100" widens the wing instead of wrapping
            }
        }
        .foregroundStyle(.white)
        .frame(height: notch.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(Int(value * 100)) percento")
    }

    static func describe(_ kind: HUDKind, _ c: SystemControls) -> (Double, String, String) {
        switch kind {
        case .volume:
            let v = c.muted ? 0 : c.volume
            return (v, volumeIcon(c), "Volume")
        case .brightness:
            return (c.brightness, c.brightness < 0.5 ? "sun.min.fill" : "sun.max.fill", "Luminosità")
        case .keyboard:
            return (c.keyboard, c.keyboard < 0.5 ? "light.min" : "light.max", "Tastiera")
        }
    }

    static func volumeIcon(_ c: SystemControls) -> String {
        if c.muted || c.volume < 0.01 { return "speaker.slash.fill" }
        if let headphones = c.outputSymbol { return headphones }
        return c.volume < 0.34 ? "speaker.wave.1.fill" : c.volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

// MARK: - Small pieces

struct LevelBar: View {
    var value: Double
    var color: Color

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.16))
                Capsule().fill(color).frame(width: max(g.size.height, g.size.width * min(max(value, 0), 1)))
                    .opacity(value <= 0 ? 0 : 1)
            }
        }
        .animation(.easeOut(duration: 0.15), value: value)
    }
}

struct ArtworkView: View {
    let image: NSImage?
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [Color(white: 0.25), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
                    Image(systemName: "music.note").font(.system(size: size * 0.42)).foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
    }
}

/// Bars animated by Core Animation in the render server: no SwiftUI redraws, ~0 % CPU while music plays.
struct Visualizer: NSViewRepresentable {
    var color: NSColor
    var playing: Bool

    func makeNSView(context: Context) -> VisualizerView { VisualizerView() }
    func updateNSView(_ view: VisualizerView, context: Context) { view.update(color: color, playing: playing) }
}

/// Five bars following the music (bass on the left, treble on the right). Music playing on another device (the Mac
/// hears nothing) shows an AirPlay icon instead; no audio tap at all falls back to a gentle canned animation.
final class VisualizerView: NSView {
    private let bars = (0..<5).map { _ in CALayer() }
    private let remote = NSImageView()
    private let durations = [0.46, 0.38, 0.52, 0.34, 0.44]
    private var playing = false
    private var link: CADisplayLink?
    private var canned = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        bars.forEach { $0.cornerRadius = 1.2; $0.transform = Self.rest; layer?.addSublayer($0) }
        remote.image = NSImage(systemSymbolName: "airplayaudio", accessibilityDescription: "In riproduzione su un altro dispositivo")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        remote.imageScaling = .scaleProportionallyDown
        remote.isHidden = true // even when transparent, AppKit redraws the symbol on every frame of a resize
        addSubview(remote)
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let rest = CATransform3DMakeScale(1, 0.18, 1)

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        remote.frame = bounds
        let w: CGFloat = 2.4, gap = (bounds.width - w * 5) / 4
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            // Centred, so they grow up and down at once; bounds + position, since `frame` is undefined under a scale.
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            bar.bounds = CGRect(x: 0, y: 0, width: w, height: bounds.height)
            bar.position = CGPoint(x: CGFloat(i) * (w + gap) + w / 2, y: bounds.midY)
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    func update(color: NSColor, playing: Bool) {
        bars.forEach { $0.backgroundColor = color.cgColor }
        remote.contentTintColor = color
        guard playing != self.playing else { return }
        self.playing = playing
        refresh()
    }

    /// The tap and the display link run only while the bars are on screen and the music plays.
    private func refresh() {
        let active = playing && window != nil
        if active, link == nil {
            AudioSpectrum.shared.retain()
            let link = displayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !active, let link {
            link.invalidate()
            self.link = nil
            AudioSpectrum.shared.release()
            setCanned(false)
            setRemote(false)
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.25)
            bars.forEach { $0.transform = Self.rest }
            CATransaction.commit()
        }
    }

    @objc private func tick() {
        switch AudioSpectrum.shared.signal {
        case .unavailable:
            setRemote(false)
            setCanned(true)
        case .silent:
            setCanned(false)
            setRemote(true)
        case .live(let levels):
            setCanned(false)
            setRemote(false)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (bar, level) in zip(bars, levels) {
                bar.transform = CATransform3DMakeScale(1, CGFloat(0.14 + 0.8 * level), 1)
            }
            CATransaction.commit()
        }
    }

    /// Swaps bars and icon; a no-op when already there, since this runs every frame.
    private func setRemote(_ on: Bool) {
        guard remote.isHidden == on else { return }
        remote.isHidden = !on
        if on {
            remote.alphaValue = 0
            NSAnimationContext.runAnimationGroup { $0.duration = 0.25; remote.animator().alphaValue = 1 }
        }
        bars.forEach { $0.opacity = on ? 0 : 1 } // implicit layer animation
    }

    private func setCanned(_ on: Bool) {
        guard on != canned else { return }
        canned = on
        for (i, bar) in bars.enumerated() {
            bar.removeAllAnimations()
            guard on else { continue }
            let a = CABasicAnimation(keyPath: "transform.scale.y")
            a.fromValue = 0.18
            a.toValue = 0.62
            a.duration = durations[i]
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.timeOffset = Double(i) * 0.13
            bar.add(a, forKey: "level")
        }
    }
}

extension Color {
    /// "#RRGGBB"; falls back to orange on garbage.
    /// "#RRGGBB", or "system" for the macOS accent colour (System Settings › Appearance).
    init(hex: String) {
        if hex == "system" { self = Color(nsColor: .controlAccentColor); return }
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard digits.count == 6, let v = UInt32(digits, radix: 16) else { self = .orange; return }
        self = Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    var hex: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .orange
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

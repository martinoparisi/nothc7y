import AppKit
import Observation

/// Now playing for the whole system, read from MediaRemote through the perl-hosted bridge
/// (MediaBridge/bridge.m). Local only: nothing here touches the network.
@Observable
final class MediaController {
    struct Track: Equatable {
        var title: String
        var artist: String
        var album: String
        var duration: Double
        var elapsed: Double
        var timestamp: Date
        var rate: Double
        var playing: Bool
        var bundle: String

        /// Elapsed time extrapolated to `now` while playing.
        func position(at now: Date) -> Double {
            let p = playing ? elapsed + now.timeIntervalSince(timestamp) * (rate > 0 ? rate : 1) : elapsed
            return duration > 0 ? min(max(p, 0), duration) : max(p, 0)
        }
    }

    private(set) var track: Track?
    private(set) var artwork: NSImage?
    private(set) var tint: NSColor?
    private(set) var appIcon: NSImage?
    private(set) var appName: String = ""
    var isPlaying: Bool { track?.playing == true }
    /// Playing, or paused less than 3 s ago: covers the gap between two songs without leaving a dead player up.
    private(set) var recentlyActive = false
    @ObservationIgnored private var lingerHide: DispatchWorkItem?
    @ObservationIgnored private var endCheck: DispatchWorkItem?
    /// A different song started while something was already known (not on launch).
    @ObservationIgnored var onTrackChange: (() -> Void)?

    private var process: Process?
    private var input: FileHandle?
    private var restartDelay: TimeInterval = 1
    private var artworkData: Data?

    func start() {
        guard process == nil,
              let dylib = Bundle.main.privateFrameworksURL?.appendingPathComponent("libMediaBridge.dylib"),
              FileManager.default.fileExists(atPath: dylib.path) else { return }
        let script = """
        use DynaLoader; my $l = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
        my $s = DynaLoader::dl_find_symbol($l, "nc_main") or die DynaLoader::dl_error();
        &{DynaLoader::dl_install_xsub("main::nc", $s)}();
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = ["-e", script, dylib.path]
        let out = Pipe(), inPipe = Pipe()
        p.standardOutput = out
        p.standardInput = inPipe
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { _ in
            Task { @MainActor in self.bridgeDied() }
        }
        do { try p.run() } catch { return }
        process = p
        input = inPipe.fileHandleForWriting
        let reader = out.fileHandleForReading
        Task.detached {
            do {
                for try await line in reader.bytes.lines {
                    guard let payload = try? JSONDecoder().decode(Payload.self, from: Data(line.utf8)) else { continue }
                    let art = payload.artwork.isEmpty ? nil : Data(base64Encoded: payload.artwork)
                    await MainActor.run { self.apply(payload, artwork: art) }
                }
            } catch {}
        }
    }

    func send(_ command: String) {
        guard let input else { return }
        try? input.write(contentsOf: Data((command + "\n").utf8))
    }

    func togglePlayPause() { send("toggle") }
    func next() { send("next") }
    func previous() { send("prev") }
    func seek(to seconds: Double) { send("seek \(seconds)") }

    func openSourceApp() {
        guard let bundle = track?.bundle, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    private func bridgeDied() {
        process = nil
        input = nil
        // Backoff so a broken bridge (e.g. a future macOS closing the hole) does not spin.
        DispatchQueue.main.asyncAfter(deadline: .now() + restartDelay) { self.start() }
        restartDelay = min(restartDelay * 2, 60)
    }

    #if DEBUG
    /// Screenshot hook: a track with a long title.
    func debugFakeTitle(_ title: String) {
        guard let t = track else { return }
        track = Track(title: title, artist: t.artist, album: t.album, duration: t.duration, elapsed: t.elapsed,
                      timestamp: t.timestamp, rate: t.rate, playing: false, bundle: t.bundle)
    }
    #endif

    private func apply(_ p: Payload, artwork data: Data?) {
        restartDelay = 1
        guard !p.title.isEmpty || p.playing else {
            track = nil; artwork = nil; tint = nil; artworkData = nil
            lingerHide?.cancel(); lingerHide = nil
            recentlyActive = false // nothing left to show: no grace period
            return
        }
        if data != artworkData {
            artworkData = data
            artwork = data.flatMap(NSImage.init(data:))
            tint = artwork.flatMap(Self.averageColor)
        }
        if p.bundle != track?.bundle {
            let url = p.bundle.isEmpty ? nil : NSWorkspace.shared.urlForApplication(withBundleIdentifier: p.bundle)
            appIcon = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
            appName = url.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleName") as? String } ?? ""
        }
        let changed = track != nil && (track?.title != p.title || track?.artist != p.artist) && p.playing
        defer { if changed { onTrackChange?() } }
        updateLinger(playing: p.playing)
        track = Track(title: p.title, artist: p.artist, album: p.album, duration: p.duration, elapsed: p.elapsed,
                      timestamp: Date(timeIntervalSince1970: p.timestamp), rate: p.rate, playing: p.playing,
                      bundle: p.bundle)
        scheduleEndCheck()
    }

    /// Some players skip the "track changed" notification at the end of a song: ask again a moment after it should end.
    private func scheduleEndCheck() {
        endCheck?.cancel()
        guard let t = track, t.playing, t.duration > 0 else { return }
        let remaining = t.duration - t.position(at: .now)
        guard remaining > 0.5 else { return } // already at the end: one refresh was enough, do not loop
        let work = DispatchWorkItem { [weak self] in self?.send("refresh") }
        endCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining / (t.rate > 0 ? t.rate : 1) + 2, execute: work)
    }

    private func updateLinger(playing: Bool) {
        if playing {
            lingerHide?.cancel(); lingerHide = nil
            recentlyActive = true
        } else if recentlyActive, lingerHide == nil {
            // Armed once: further paused updates (some players keep sending them) must not push it back forever.
            let work = DispatchWorkItem { [weak self] in self?.recentlyActive = false; self?.lingerHide = nil }
            lingerHide = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
        }
    }

    /// 1×1 downsample of the cover, brightened so it reads on black.
    private static func averageColor(_ image: NSImage) -> NSColor? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let color = NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return NSColor(hue: h, saturation: min(s * 1.2, 0.85), brightness: max(b, 0.75), alpha: 1)
    }
}

private nonisolated struct Payload: Decodable, Sendable {
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let elapsed: Double
    let rate: Double
    let timestamp: Double
    let playing: Bool
    let bundle: String
    let artwork: String
}

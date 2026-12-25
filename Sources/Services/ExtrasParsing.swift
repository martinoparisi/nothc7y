import Foundation

/// Synced lyrics in LRC format: "[01:02.34] line", several stamps per line allowed, tags like [ar:…] skipped.
nonisolated enum LRC {
    struct Line: Equatable, Sendable {
        var time: TimeInterval
        var text: String
    }

    static func parse(_ text: String) -> [Line] {
        let stamp = /\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]/
        var lines: [Line] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let stamps = raw.matches(of: stamp)
            guard let last = stamps.last else { continue }
            let words = raw[last.range.upperBound...].trimmingCharacters(in: .whitespaces)
            for m in stamps {
                guard let min = Double(m.output.1), let sec = Double(m.output.2.replacingOccurrences(of: ":", with: ".")) else { continue }
                lines.append(Line(time: min * 60 + sec, text: words))
            }
        }
        return lines.sorted { $0.time < $1.time }
    }

    /// The line being sung at `position`; nil before the first one.
    static func index(of lines: [Line], at position: TimeInterval) -> Int? {
        lines.lastIndex { $0.time <= position }
    }
}

/// The video-call link in a calendar event (URL field, location or notes).
nonisolated enum MeetingLink {
    static func find(in texts: [String?]) -> URL? {
        let pattern = /https:\/\/(?:[\w-]+\.)*(?:meet\.google\.com|zoom\.us|teams\.microsoft\.com|teams\.live\.com|facetime\.apple\.com|whereby\.com|webex\.com|meet\.jit\.si)\/[^\s<>"')\]]*/
        for text in texts.compactMap({ $0 }) {
            if let m = text.firstMatch(of: pattern.ignoresCase()) { return URL(string: String(m.output)) }
        }
        return nil
    }
}

/// Which new files in Downloads and the screenshot folder deserve a notice.
nonisolated enum NewFiles {
    /// Browsers write under these names and rename at the end: the rename is the "finished" moment.
    static let partial: Set<String> = ["crdownload", "download", "part", "partial", "tmp", "opdownload", "aria2", "!qb"]

    static func isFinishedDownload(_ name: String) -> Bool {
        guard !name.hasPrefix("."), !name.hasSuffix("~") else { return false }
        return !partial.contains((name as NSString).pathExtension.lowercased())
    }

    /// macOS names screenshots after the locale ("Istantanea…", "Screenshot…") or `defaults write com.apple.screencapture name`.
    static func isScreenshot(_ name: String, customPrefix: String?) -> Bool {
        guard !name.hasPrefix("."),
              ["png", "jpg", "jpeg", "heic", "tiff", "pdf", "mov", "mp4"].contains((name as NSString).pathExtension.lowercased()) else { return false }
        let prefixes = ["Screenshot", "Istantanea", "Schermata", "Registrazione schermo", "Screen Recording"] + [customPrefix].compactMap { $0 }
        return prefixes.contains { !$0.isEmpty && name.hasPrefix($0) }
    }
}

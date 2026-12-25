import Foundation
import Observation

/// Synced lyrics from LRCLIB (lrclib.net, free, no account). Sends only title, artist, album and duration,
/// and only while the panel shows the player; results are kept in memory for the session.
@Observable
final class Lyrics {
    private(set) var lines: [LRC.Line] = []
    @ObservationIgnored private var key = ""
    @ObservationIgnored private var cache: [String: [LRC.Line]] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    func load(title: String, artist: String, album: String, duration: Double) {
        let k = artist + "|" + title
        guard k != key else { return }
        key = k
        task?.cancel()
        if let cached = cache[k] { lines = cached; return }
        lines = []
        guard !title.isEmpty, !artist.isEmpty else { return }
        task = Task {
            let found = await Self.fetch(title: title, artist: artist, album: album, duration: duration)
            guard !Task.isCancelled, key == k else { return }
            cache[k] = found
            lines = found
        }
    }

    nonisolated private static func fetch(title: String, artist: String, album: String, duration: Double) async -> [LRC.Line] {
        struct Hit: Decodable { let syncedLyrics: String?; let duration: Double? }
        func get<T: Decodable>(_ path: String, _ query: [String: String]) async -> T? {
            var c = URLComponents(string: "https://lrclib.net/api/" + path)!
            c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            var request = URLRequest(url: c.url!, timeoutInterval: 8)
            request.setValue("nothc7y/1.0", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try? JSONDecoder().decode(T.self, from: data)
        }
        // Exact match needs all four fields; otherwise (or on a miss) search and take the closest duration.
        if !album.isEmpty, duration > 0,
           let hit: Hit = await get("get", ["track_name": title, "artist_name": artist, "album_name": album, "duration": String(Int(duration.rounded()))]),
           let synced = hit.syncedLyrics, !synced.isEmpty {
            return LRC.parse(synced)
        }
        let hits: [Hit] = await get("search", ["track_name": title, "artist_name": artist]) ?? []
        let best = hits.filter { !($0.syncedLyrics ?? "").isEmpty }
            .min { abs(($0.duration ?? 0) - duration) < abs(($1.duration ?? 0) - duration) }
        return best?.syncedLyrics.map(LRC.parse) ?? []
    }
}

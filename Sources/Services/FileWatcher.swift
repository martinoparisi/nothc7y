import Foundation

/// Finished downloads in ~/Downloads and new screenshots in the folder macOS saves them to.
/// Watches the folders only while enabled; files already there at start never count as new.
final class FileWatcher {
    enum Kind { case download, screenshot }
    var onNew: ((URL, Kind) -> Void)?
    private var watches: [DispatchSourceFileSystemObject] = []
    private var known: [URL: Set<String>] = [:]
    private var pending: [URL: DispatchWorkItem] = [:]
    private var downloads: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true) }

    func setEnabled(_ on: Bool) {
        if on, watches.isEmpty {
            for dir in Set([downloads, Self.screenshotFolder()]) { watch(dir) }
        } else if !on {
            watches.forEach { $0.cancel() }
            watches = []
            known = [:]
        }
    }

    private func watch(_ dir: URL) {
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        known[dir] = list(dir)
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.changed(dir) } }
        source.setCancelHandler { close(fd) }
        source.resume()
        watches.append(source)
    }

    /// Debounced: a download or a screenshot is a burst of creates and renames.
    private func changed(_ dir: URL) {
        pending[dir]?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scan(dir) }
        pending[dir] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func scan(_ dir: URL) {
        let now = list(dir)
        let added = now.subtracting(known[dir] ?? [])
        known[dir] = now
        let prefix = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "name")
        for name in added.sorted() {
            let url = dir.appendingPathComponent(name)
            if dir == Self.screenshotFolder(), NewFiles.isScreenshot(name, customPrefix: prefix) {
                onNew?(url, .screenshot)
            } else if dir == downloads, NewFiles.isFinishedDownload(name), Self.cameFromInternet(url) {
                onNew?(url, .download)
            }
        }
    }

    private func list(_ dir: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
    }

    /// `defaults write com.apple.screencapture location`, else the Desktop.
    static func screenshotFolder() -> URL {
        if let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    /// Browsers tag what they download; a file merely moved into Downloads carries neither tag.
    private static func cameFromInternet(_ url: URL) -> Bool {
        ["com.apple.quarantine", "com.apple.metadata:kMDItemWhereFroms"].contains { (name: String) in getxattr(url.path, name, nil, 0, 0, 0) >= 0 }
    }
}

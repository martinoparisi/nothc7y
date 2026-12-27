import AppKit
import Network
import Observation

enum Provider: String, CaseIterable, Identifiable {
    case claude, antigravity, chatgpt
    var id: String { rawValue }
    var name: String {
        switch self {
        case .claude: "Claude"
        case .antigravity: "AGY"
        case .chatgpt: "ChatGPT"
        }
    }
    /// Where the plan's own usage page lives (AGY has none on the web).
    var usageURL: URL? {
        switch self {
        case .claude: URL(string: "https://claude.ai/settings/usage")
        case .antigravity: nil
        case .chatgpt: URL(string: "https://chatgpt.com/codex/settings/usage")
        }
    }

    /// Shell command that signs its CLI in, and where to get the CLI when it is missing (agy has no login command).
    var login: (command: String, install: String)? {
        switch self {
        case .claude: ("claude auth login", "https://code.claude.com/docs/en/setup")
        case .antigravity: nil
        case .chatgpt: ("codex login", "https://developers.openai.com/codex/cli")
        }
    }

    var prefKey: String {
        switch self {
        case .claude: Pref.usageClaude
        case .antigravity: Pref.usageAntigravity
        case .chatgpt: Pref.usageChatGPT
        }
    }
}

enum UsageState: Equatable {
    case loading
    case ok(UsageSnapshot)
    /// needsLogin: signing in to the provider's CLI fixes it.
    case failed(String, needsLogin: Bool = false)
}

/// Reads plan limits with the credentials the official CLIs already keep on this Mac.
/// Tokens are only ever sent to their own provider and never refreshed here
/// (a refresh would rotate the refresh token and log the CLI out).
@Observable
final class UsageService {
    private(set) var states: [Provider: UsageState] = [:]
    private(set) var fetchedAt: [Provider: Date] = [:]
    var lastUpdate: Date? { fetchedAt.values.max() }
    @ObservationIgnored var onUpdate: (() -> Void)?
    @ObservationIgnored private var timer: Timer?
    private(set) var inFlight = false
    /// Providers whose login was started from here and has not finished yet.
    private(set) var signingIn: Set<Provider> = []
    /// After a 429 the provider is left alone until this date: 10, 20, 40, then 60 min (or Retry-After if longer).
    /// Persisted, so relaunching the app does not knock on a rate-limited endpoint again.
    @ObservationIgnored private var backoffUntil: [Provider: Date] = [:]
    @ObservationIgnored private var strikes: [Provider: Int] = [:]
    @ObservationIgnored private var resetTimer: Timer?
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private var online = true

    /// Readings per window ("claude|5h"), for the chart shown while hovering a card. Persisted.
    private(set) var history: [String: [UsagePoint]] = UsageService.loadHistory()
    private static let historyKey = "usageHistory"

    private static func loadHistory() -> [String: [UsagePoint]] {
        guard let data = UserDefaults.standard.data(forKey: historyKey) else { return [:] }
        return (try? JSONDecoder().decode([String: [UsagePoint]].self, from: data)) ?? [:]
    }

    static func historyKey(_ p: Provider, _ w: UsageWindow) -> String { "\(p.rawValue)|\(w.label)" }

    private func record(_ p: Provider, _ s: UsageSnapshot) {
        for w in s.windows {
            guard let span = w.length else { continue }
            let key = Self.historyKey(p, w)
            history[key] = UsageParsing.appendHistory(history[key] ?? [], used: w.used, at: .now, span: span)
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(history), forKey: Self.historyKey)
    }

    private static let cacheKey = "usageCache"
    private static let backoffKey = "usageBackoff"
    private nonisolated struct CacheEntry: Codable {
        let snapshot: UsageSnapshot
        let date: Date
    }

    private var interval: TimeInterval { max(1, UserDefaults.standard.double(forKey: Pref.usageRefreshMinutes)) * 60 }

    func start() {
        loadCache()
        // Back online (login before Wi-Fi, wake, hotspot): refresh now instead of waiting for the timer.
        network.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                if satisfied && !self.online { self.refresh(maxAge: 60) }
                self.online = satisfied
            }
        }
        network.start(queue: .global(qos: .utility))
        // Relaunching must not hammer the endpoints: only providers whose cached numbers are stale are fetched.
        refresh(maxAge: interval - 30)
        reschedule()
    }

    func reschedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { self.refresh(maxAge: self.interval - 30) }
        }
        timer?.tolerance = 30
    }

    /// Cheap to call often: skips providers fetched less than `maxAge` ago or backing off after a 429.
    func refresh(maxAge: TimeInterval = 0) {
        if inFlight { return }
        let now = Date.now
        let due = Provider.allCases.filter { p in
            UserDefaults.standard.bool(forKey: p.prefKey)
                && backoffUntil[p].map { now >= $0 } ?? true
                && fetchedAt[p].map { now.timeIntervalSince($0) >= maxAge } ?? true
        }
        guard !due.isEmpty else { return }
        inFlight = true
        Task {
            await withTaskGroup(of: (Provider, Result<UsageSnapshot, UsageError>).self) { group in
                for provider in due {
                    group.addTask { (provider, await Self.fetch(provider)) }
                }
                for await (provider, result) in group { apply(result, to: provider) }
            }
            inFlight = false
            finishUpdate()
        }
    }

    private func apply(_ result: Result<UsageSnapshot, UsageError>, to provider: Provider) {
        switch result {
        case .success(let snapshot):
            states[provider] = .ok(snapshot)
            fetchedAt[provider] = .now
            record(provider, snapshot)
            backoffUntil[provider] = nil
            strikes[provider] = nil
        case .failure(let error):
            if let retryAfter = error.retryAfter {
                let n = strikes[provider, default: 0]
                strikes[provider] = n + 1
                backoffUntil[provider] = .now.addingTimeInterval(max(retryAfter, UsageParsing.backoff(strikes: n)))
            }
            // Keep the last good numbers when a refresh fails transiently (offline, timeout, 429).
            if case .ok = states[provider] { return }
            let until = backoffUntil[provider].map { "Limitato dal servizio, riprovo alle " + $0.formatted(date: .omitted, time: .shortened) }
            states[provider] = .failed(error.retryAfter != nil ? until ?? error.message : error.message,
                                       needsLogin: error.needsLogin && provider.login != nil)
        }
    }

    private func finishUpdate() {
        saveCache()
        scheduleResetRefresh()
        onUpdate?()
    }

    // MARK: Sign in

    /// Runs the CLI's own login in Terminal (it opens the browser and stores the token itself), then waits
    /// up to 5 minutes for new credentials to appear and loads the limits.
    func signIn(_ provider: Provider) {
        guard let login = provider.login else { return }
        let script = FileManager.default.temporaryDirectory.appending(path: "nothc7y-login-\(provider.rawValue).command")
        let cli = login.command.split(separator: " ")[0]
        // A login shell, so the CLI is found wherever the user's PATH has it.
        let source = """
            #!/bin/zsh -li
            clear
            if ! command -v \(cli) >/dev/null; then
              echo "\(cli) non è installato. Apro la pagina per installarlo: poi riprova da nothc7y."
              open "\(login.install)"
            elif \(login.command); then
              echo; echo "Accesso completato: puoi chiudere questa finestra."
            else
              echo; echo "Accesso non riuscito: riprova da nothc7y."
            fi
            """
        do {
            try source.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch { return }
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())

        guard signingIn.insert(provider).inserted else { return } // already waiting: just show Terminal again
        Task {
            defer { signingIn.remove(provider) }
            let before = await Self.token(provider)
            for _ in 0..<100 {
                try? await Task.sleep(for: .seconds(3))
                // Only the local token is polled; the service is asked once it changes.
                guard let token = await Self.token(provider), token != before else { continue }
                apply(await Self.fetch(provider), to: provider)
                finishUpdate()
                return
            }
        }
    }

    private nonisolated static func token(_ provider: Provider) async -> String? {
        switch provider {
        case .claude: await claudeCredentials()?.token
        case .antigravity: nil
        case .chatgpt: codexCredentials()?.token
        }
    }

    #if DEBUG
    /// Screenshot hook: show made-up numbers for a provider.
    func debugSet(_ p: Provider, _ snapshot: UsageSnapshot) { states[p] = .ok(snapshot) }
    /// Screenshot data: a plausible last span for every window shown.
    func debugHistory() {
        for p in Provider.allCases {
            guard case .ok(let s) = states[p] else { continue }
            for w in s.windows {
                guard let span = w.length else { continue }
                let now = Date.now.timeIntervalSince1970
                history[Self.historyKey(p, w)] = (0...60).map { i in
                    let x = Double(i) / 60
                    let u = x < 0.3 ? min(0.9, x * 2.6) : x < 0.32 ? 0 : (x - 0.32) / 0.68 * w.used
                    return UsagePoint(t: now - span * (1 - x), u: u)
                }
            }
        }
    }
    #endif

    /// One line per enabled provider, e.g. "Claude: 5h 31% · 7g 22%" (menu bar, Shortcuts).
    func summaryLines(remaining: Bool) -> [String] {
        Provider.allCases.compactMap { p in
            guard Pref.bool(p.prefKey) else { return nil }
            switch states[p] {
            case .ok(let s):
                let parts = s.windows.map { w in
                    "\(w.label) \(Int(((remaining ? 1 - w.used : w.used) * 100).rounded()))%"
                        + (UsageParsing.projectedExhaustion(w, now: .now).map { " (finisce ~\($0.formatted(date: .omitted, time: .shortened)))" } ?? "")
                }
                return "\(p.name): " + (parts.isEmpty ? "nessun limite" : parts.joined(separator: " · "))
            case .failed(let message, _): return "\(p.name): \(message)"
            case .loading, nil: return "\(p.name): …"
            }
        }
    }

    /// A heavily used window that resets soon is refreshed right after it does, so "free again" shows on time.
    private func scheduleResetRefresh() {
        resetTimer?.invalidate()
        let next = states.values.compactMap { state -> Date? in
            guard case .ok(let s) = state else { return nil }
            return s.windows.filter { $0.used >= 0.8 }.compactMap(\.resetsAt).filter { $0 > .now }.min()
        }.min()
        guard let next, next.timeIntervalSinceNow < interval else { return }
        resetTimer = Timer.scheduledTimer(withTimeInterval: next.timeIntervalSinceNow + 20, repeats: false) { _ in
            MainActor.assumeIsolated { self.refresh() }
        }
    }

    private func loadCache() {
        if let raw = UserDefaults.standard.dictionary(forKey: Self.backoffKey) as? [String: [Double]] {
            for (key, value) in raw {
                guard let p = Provider(rawValue: key), value.count == 2 else { continue }
                backoffUntil[p] = Date(timeIntervalSince1970: value[0])
                strikes[p] = Int(value[1])
            }
        }
        guard let data = UserDefaults.standard.data(forKey: Self.cacheKey),
              let cache = try? JSONDecoder().decode([String: CacheEntry].self, from: data) else { return }
        for (key, entry) in cache {
            guard let provider = Provider(rawValue: key) else { continue }
            states[provider] = .ok(entry.snapshot)
            fetchedAt[provider] = entry.date
        }
    }

    private func saveCache() {
        var cache: [String: CacheEntry] = [:]
        for (provider, state) in states {
            if case .ok(let snapshot) = state, let date = fetchedAt[provider] {
                cache[provider.rawValue] = CacheEntry(snapshot: snapshot, date: date)
            }
        }
        if let data = try? JSONEncoder().encode(cache) { UserDefaults.standard.set(data, forKey: Self.cacheKey) }
        let backoff = Dictionary(uniqueKeysWithValues: backoffUntil.map { ($0.key.rawValue, [$0.value.timeIntervalSince1970, Double(strikes[$0.key, default: 0])]) })
        UserDefaults.standard.set(backoff, forKey: Self.backoffKey)
    }

    private nonisolated static func fetch(_ provider: Provider) async -> Result<UsageSnapshot, UsageError> {
        do {
            switch provider {
            case .claude: return .success(try await claude())
            case .antigravity: return .success(try await antigravity())
            case .chatgpt: return .success(try await chatgpt())
            }
        } catch let error as UsageError {
            return .failure(error)
        } catch is UsageParseError {
            return .failure(UsageError("Risposta non riconosciuta"))
        } catch {
            return .failure(UsageError("Offline o non raggiungibile"))
        }
    }

    // MARK: Providers

    private nonisolated static func claudeCredentials() async -> (token: String, plan: String?, expired: Bool)? {
        let keychain = try? await Shell.run("/usr/bin/security", ["find-generic-password", "-s", "Claude Code-credentials", "-w"])
        let file = FileManager.default.contents(atPath: NSHomeDirectory() + "/.claude/.credentials.json")
        let candidates = [keychain, file].compactMap { $0.flatMap { UsageParsing.claudeToken($0) } }
        return candidates.first(where: { !$0.expired }) ?? candidates.first
    }

    private nonisolated static func claude() async throws -> UsageSnapshot {
        guard let creds = await claudeCredentials() else { throw UsageError("Accedi a Claude Code", needsLogin: true) }
        if creds.expired { throw UsageError("Token scaduto: apri Claude Code", needsLogin: true) }
        let data = try await get("https://api.anthropic.com/api/oauth/usage",
                                 ["Authorization": "Bearer \(creds.token)", "anthropic-beta": "oauth-2025-04-20"],
                                 unauthorized: "Token scaduto: apri Claude Code")
        return try UsageParsing.claude(data, plan: creds.plan)
    }

    private nonisolated static func codexCredentials() -> (token: String, account: String?)? {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"
        return FileManager.default.contents(atPath: home + "/auth.json").flatMap(UsageParsing.codexToken)
    }

    private nonisolated static func chatgpt() async throws -> UsageSnapshot {
        guard let creds = codexCredentials() else { throw UsageError("Accedi a Codex", needsLogin: true) }
        var headers = ["Authorization": "Bearer \(creds.token)"]
        headers["ChatGPT-Account-Id"] = creds.account
        let data = try await get("https://chatgpt.com/backend-api/wham/usage", headers, unauthorized: "Sessione scaduta: apri Codex")
        return try UsageParsing.codex(data)
    }

    private nonisolated static func antigravity() async throws -> UsageSnapshot {
        guard let agy = agyPath() else { throw UsageError("CLI agy non trovata") }
        let data: Data
        do { data = try await Shell.run(agy, ["usage", "--json"], timeout: 30) } catch { throw UsageError("agy non risponde: esegui agy login") }
        return try UsageParsing.antigravity(data)
    }

    nonisolated static func agyPath() -> String? {
        let custom = UserDefaults.standard.string(forKey: Pref.agyPath) ?? ""
        let candidates = [custom, NSHomeDirectory() + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        return candidates.first { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0) }
    }

    private nonisolated static func get(_ url: String, _ headers: [String: String], unauthorized: String) async throws -> Data {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 20)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.setValue("nothc7y", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw UsageError(unauthorized, needsLogin: true) }
        if status == 429 {
            let header = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw UsageError("Troppe richieste, riprovo più tardi", retryAfter: header ?? 0)
        }
        guard (200..<300).contains(status) else { throw UsageError("Errore server \(status)") }
        return data
    }
}

nonisolated struct UsageError: Error {
    let message: String
    var retryAfter: TimeInterval?
    var needsLogin = false
    init(_ message: String, retryAfter: TimeInterval? = nil, needsLogin: Bool = false) {
        self.message = message
        self.needsLogin = needsLogin
        self.retryAfter = retryAfter
    }
}

nonisolated enum Shell {
    /// Runs a binary and returns stdout; kills it after `timeout`. Never blocks the caller's actor.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 10) async throws -> Data {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = args
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            try process.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if process.isRunning { process.terminate() } }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw UsageError("exit \(process.terminationStatus)") }
            return data
        }.value
    }
}

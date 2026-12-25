import Foundation

/// A message for the notch from a script or a Claude Code hook, delivered as `nothc7y://notify?…`
/// (see Resources/nothc7y-notify).
nonisolated struct Notice: Equatable, Sendable {
    var symbol: String
    var text: String
    /// Right wing: the project for Claude Code, the title a script passed otherwise.
    var detail: String
    var claude = false

    init(symbol: String, text: String, detail: String, claude: Bool = false) {
        (self.symbol, self.text, self.detail, self.claude) = (symbol, text, detail, claude)
    }

    /// `text` [+ `title`] from a script, or `source=claude&event=…&type=…&project=…&text=…` from a Claude Code hook.
    /// nil when there is nothing to show.
    init?(query q: [String: String]) {
        let clip = { (s: String?) in String((s ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) }
        if q["source"] == "claude" {
            claude = true
            detail = clip(q["project"]).isEmpty ? "Claude Code" : clip(q["project"])
            let message = clip(q["text"])
            switch q["event"] {
            case "Stop":
                (symbol, text) = ("checkmark.circle.fill", "Claude ha finito")
            case "Notification":
                if q["type"] == "permission_prompt" || message.localizedCaseInsensitiveContains("permission") {
                    (symbol, text) = ("hand.raised.fill", "Claude chiede l'ok")
                } else if q["type"] == "idle_prompt" || message.localizedCaseInsensitiveContains("waiting") {
                    (symbol, text) = ("ellipsis.bubble.fill", "Claude ti aspetta")
                } else if !message.isEmpty {
                    (symbol, text) = ("bell.fill", message)
                } else { return nil }
            default:
                return nil
            }
        } else {
            text = clip(q["text"])
            guard !text.isEmpty else { return nil }
            symbol = "bell.fill"
            detail = clip(q["title"])
        }
    }
}

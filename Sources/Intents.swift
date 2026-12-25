import AppIntents
import AppKit

/// Shortcuts, Spotlight and Siri: read the AI limits as text, or open the panel.
struct UsageIntent: AppIntent {
    static let title: LocalizedStringResource = "Limiti AI"
    static let description = IntentDescription("I limiti di utilizzo di Claude, AGY e ChatGPT, come li vede nothc7y.")

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let usage = Hub.shared.usage
        usage.refresh(maxAge: 180)
        let lines = usage.summaryLines(remaining: Pref.bool(Pref.usageShowRemaining))
        let text = lines.isEmpty ? "Nessun servizio attivo nelle impostazioni." : lines.joined(separator: "\n")
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }
}

struct TogglePanelIntent: AppIntent {
    static let title: LocalizedStringResource = "Apri o chiudi il pannello della notch"

    @MainActor func perform() async throws -> some IntentResult {
        (NSApp.delegate as? AppDelegate)?.togglePanel()
        return .result()
    }
}

struct Nothc7yShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: UsageIntent(), phrases: ["Limiti AI in \(.applicationName)", "Quanto mi resta di Claude in \(.applicationName)"],
                    shortTitle: "Limiti AI", systemImageName: "gauge.with.dots.needle.50percent")
        AppShortcut(intent: TogglePanelIntent(), phrases: ["Apri il pannello di \(.applicationName)"],
                    shortTitle: "Pannello notch", systemImageName: "menubar.rectangle")
    }
}

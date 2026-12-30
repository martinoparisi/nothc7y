import AppKit
import ServiceManagement
import SwiftUI

@main
struct Nothc7yApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage(Pref.showMenuBarIcon) private var showMenuBarIcon = true

    var body: some Scene {
        MenuBarExtra("nothc7y", systemImage: "menubar.rectangle", isInserted: $showMenuBarIcon) {
            UsageMenuItems(usage: Hub.shared.usage)
            Button("Impostazioni…") { SettingsWindow.show() }.keyboardShortcut(",")
            Button("Aggiorna limiti AI") { Hub.shared.usage.refresh() }
            Button("Apri/chiudi pannello") { (NSApp.delegate as? AppDelegate)?.togglePanel() }
            Toggle("Mac sempre sveglio", isOn: Binding(get: { Hub.shared.keepAwake }, set: { Hub.shared.setKeepAwake($0) }))
            Divider()
            Button("Esci") { NSApp.terminate(nil) }.keyboardShortcut("q")
        }
    }
}

/// The limits as plain menu lines: readable at a glance and by VoiceOver, without hovering the notch.
private struct UsageMenuItems: View {
    let usage: UsageService
    @AppStorage(Pref.showUsage) private var showUsage = true
    @AppStorage(Pref.usageShowRemaining) private var showRemaining = false

    var body: some View {
        let lines = showUsage ? usage.summaryLines(remaining: showRemaining) : []
        if !lines.isEmpty {
            ForEach(lines, id: \.self) { Text($0) }
            Divider()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var notch: NotchWindowController?
    private var refreshMinutes = 0.0
    private var settings: NSDictionary?
    private let hotKey = HotKey()

    func applicationDidFinishLaunching(_ notification: Notification) {
        quitOlderCopies()
        UserDefaults.standard.register(defaults: Pref.defaults)
        NSApp.setActivationPolicy(.accessory)
        let hub = Hub.shared
        hub.start()
        notch = NotchWindowController(hub: hub)
        refreshMinutes = Pref.double(Pref.usageRefreshMinutes)
        hotKey.action = { [weak self] in self?.notch?.toggleFromKeyboard() }
        hotKey.register(UserDefaults.standard.string(forKey: Pref.hotKey) ?? "none")
        // Dev hook for screenshots without a pointer: `-NCDebugState expanded|hud|charging`.
        if let state = UserDefaults.standard.string(forKey: "NCDebugState") {
            if state == "hovertest", let log = UserDefaults.standard.string(forKey: "NCDebugLog") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.notch?.hoverSelfTest(log: log) }
            } else if state == "pointerbench", let log = UserDefaults.standard.string(forKey: "NCDebugLog") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.notch?.pointerBench(log: log) }
            } else if state == "hoverload", let log = UserDefaults.standard.string(forKey: "NCDebugLog") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.notch?.hoverLoadTest(log: log) }
            } else if state == "openbench", let log = UserDefaults.standard.string(forKey: "NCDebugLog") {
                self.notch?.openBench(log: log)
            } else if state == "hotkeytest", let log = UserDefaults.standard.string(forKey: "NCDebugLog") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.notch?.hotKeySelfTest(log: log) }
            } else if state == "keytest", let log = UserDefaults.standard.string(forKey: "NCDebugLog") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { hub.keySelfTest(log: log) }
            } else {
                hub.debug(state)
            }
        }
        // One-shot from the shell, same effect as the toggle in Settings: `open nothc7y.app --args -NCLaunchAtLogin YES`.
        if UserDefaults.standard.bool(forKey: "NCLaunchAtLogin") { try? SMAppService.mainApp.register() }

        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.preferencesChanged() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Hub.shared.usage.refresh(maxAge: 60) }
        }
    }

    func togglePanel() { notch?.toggleFromKeyboard() }

    /// macOS runs two copies side by side when they sit at different paths (/Applications and the Xcode build),
    /// and each draws its own notch. Only older ones are asked to quit, so two simultaneous launches can't quit each other.
    private func quitOlderCopies() {
        let me = NSRunningApplication.current
        guard let id = me.bundleIdentifier, let mine = me.launchDate else { return }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id)
        where app != me && (app.launchDate ?? .distantPast) < mine {
            app.terminate()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach(Hub.shared.handle(url:))
    }

    /// Reopening the app from Finder/Spotlight is the way back to settings when the menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindow.show()
        return false
    }

    /// Posted for every write, usage numbers and history included: only actual settings are worth a new layout.
    private func preferencesChanged() {
        let now = NSDictionary(dictionary: Pref.defaults.keys.reduce(into: [:]) { $0[$1] = UserDefaults.standard.object(forKey: $1) })
        guard now != settings else { return }
        settings = now
        notch?.layout()
        Hub.shared.applyPrefs()
        hotKey.register(UserDefaults.standard.string(forKey: Pref.hotKey) ?? "none")
        let minutes = Pref.double(Pref.usageRefreshMinutes)
        if minutes != refreshMinutes {
            refreshMinutes = minutes
            Hub.shared.usage.reschedule()
        }
    }
}

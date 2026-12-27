import AppKit
import ServiceManagement
import SwiftUI

/// Own window instead of a SwiftUI Settings scene: an accessory app has no menu to open it from,
/// and the notch's gear button needs to open it from an NSPanel.
enum SettingsWindow {
    private static var window: NSWindow?

    static func show(tab: Int? = nil) {
        if window == nil {
            let hub = Hub.shared
            let tabs = NSTabViewController()
            tabs.tabStyle = .toolbar
            func add(_ title: String, _ symbol: String, _ view: some View) {
                let controller = NSHostingController(rootView: view.frame(width: 520, height: 470))
                controller.title = title // the window shows the selected pane's name, like System Settings
                let item = NSTabViewItem(viewController: controller)
                item.label = title
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
                tabs.addTabViewItem(item)
            }
            add("Generale", "gearshape", GeneralTab())
            add("Notch", "rectangle.topthird.inset.filled", NotchTab())
            add("Pannello", "square.grid.2x2", ModulesTab())
            add("Attività", "waveform", ActivitiesTab(hub: hub))
            add("Limiti AI", "gauge.with.dots.needle.50percent", AITab(hub: hub))
            add("Info", "info.circle", InfoTab(hub: hub))
            let w = NSWindow(contentViewController: tabs)
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.toolbarStyle = .preference
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        if let tab, let tabs = window?.contentViewController as? NSTabViewController, tabs.tabViewItems.indices.contains(tab) {
            tabs.selectedTabViewItemIndex = tab
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct GeneralTab: View {
    @AppStorage(Pref.showMenuBarIcon) private var showMenuBarIcon = true
    @AppStorage(Pref.screenMode) private var screenMode = "notch"
    @AppStorage(Pref.virtualNotch) private var virtualNotch = true
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Apri al login", isOn: Binding(
                    get: { loginStatus == .enabled || loginStatus == .requiresApproval },
                    set: { on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch { loginError = error.localizedDescription }
                        loginStatus = SMAppService.mainApp.status
                    }))
                if loginStatus == .requiresApproval {
                    Button("Approva in Impostazioni di Sistema → Elementi login") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
                Toggle("Icona nella barra dei menu", isOn: $showMenuBarIcon)
                if !showMenuBarIcon {
                    Text("Le impostazioni restano raggiungibili dall'ingranaggio nella notch o riaprendo l'app.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Schermo") {
                Picker("Mostra su", selection: $screenMode) {
                    Text("Schermo con la notch").tag("notch")
                    Text("Schermo attivo").tag("main")
                }
                Toggle("Notch virtuale sugli schermi senza notch", isOn: $virtualNotch)
            }
            Section {
                Button("Esci da nothc7y") { NSApp.terminate(nil) }
            }
        }
        .formStyle(.grouped)
        .onAppear { loginStatus = SMAppService.mainApp.status }
    }
}

private struct NotchTab: View {
    @AppStorage(Pref.hoverToExpand) private var hoverToExpand = true
    @AppStorage(Pref.hoverDelay) private var hoverDelay = 0.12
    @AppStorage(Pref.collapseDelay) private var collapseDelay = 0.35
    @AppStorage(Pref.clickToExpand) private var clickToExpand = true
    @AppStorage(Pref.haptics) private var haptics = true
    @AppStorage(Pref.swipeTracks) private var swipeTracks = true
    @AppStorage(Pref.hotKey) private var hotKey = "ctrlOptCmdN"
    @AppStorage(Pref.expandedWidth) private var expandedWidth = 600.0
    @AppStorage(Pref.cornerRadius) private var cornerRadius = 26.0
    @AppStorage(Pref.notchHeightAdjust) private var notchHeightAdjust = 1.0
    @AppStorage(Pref.artworkTint) private var artworkTint = true
    @AppStorage(Pref.accentHex) private var accentHex = "#FF9F0A"

    var body: some View {
        Form {
            Section("Apertura") {
                Toggle("Apri passando col mouse", isOn: $hoverToExpand)
                if hoverToExpand {
                    LabeledSlider(title: "Ritardo apertura", value: $hoverDelay, range: 0...1, format: { String(format: "%.2f s", $0) })
                }
                Toggle("Apri con un clic", isOn: $clickToExpand)
                LabeledSlider(title: "Ritardo chiusura", value: $collapseDelay, range: 0...1.5, format: { String(format: "%.2f s", $0) })
                Picker("Scorciatoia da tastiera", selection: $hotKey) {
                    ForEach(HotKey.presets, id: \.id) { Text($0.title).tag($0.id) }
                }
                Toggle("Cambia brano scorrendo con due dita (sinistra: successivo, destra: precedente)", isOn: $swipeTracks)
                Toggle("Feedback aptico sul trackpad", isOn: $haptics)
            }
            Section("Aspetto") {
                LabeledSlider(title: "Larghezza pannello", value: $expandedWidth, range: 480...780, step: 10, format: { "\(Int($0)) pt" })
                LabeledSlider(title: "Raggio angoli", value: $cornerRadius, range: 12...40, step: 1, format: { "\(Int($0)) pt" })
                LabeledSlider(title: "Altezza notch (correzione)", value: $notchHeightAdjust, range: -2...4, step: 0.5,
                              format: { String(format: "%+.1f pt", $0) })
                Toggle("Colore dalla copertina in riproduzione", isOn: $artworkTint)
                Toggle("Colore d'accento di sistema", isOn: Binding(get: { accentHex == "system" },
                                                                   set: { accentHex = $0 ? "system" : "#FF9F0A" }))
                if accentHex != "system" {
                    ColorPicker("Colore d'accento", selection: Binding(get: { Color(hex: accentHex) }, set: { accentHex = $0.hex }), supportsOpacity: false)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ModulesTab: View {
    @AppStorage(Pref.showUsage) private var showUsage = true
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
    @AppStorage(Pref.statsOrder) private var statsOrder = "cpu,ram,network,heat"
    @AppStorage(Pref.showCalendar) private var showCalendar = true

    private static let sectionNames = ["usage": "Limiti AI", "media": "In riproduzione", "controls": "Controlli", "shelf": "Mensola file",
                                       "calendar": "Prossimo evento", "stats": "Statistiche sistema"]
    private static let statNames = ["cpu": "CPU", "ram": "RAM", "network": "Rete", "heat": "Calore"]

    var body: some View {
        Form {
            Section("Ordine nel pannello") {
                let order = Pref.order(sectionOrder)
                ForEach(Array(order.enumerated()), id: \.element) { index, id in
                    HStack {
                        Text(Self.sectionNames[id] ?? id)
                        Spacer()
                        MoveButtons(name: Self.sectionNames[id] ?? id, order: order, index: index, stored: $sectionOrder)
                    }
                }
            }
            Section("Limiti AI") {
                Toggle("Mostra i limiti", isOn: $showUsage)
                Text("Quali AI mostrare si sceglie nella scheda Limiti AI.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("In riproduzione") {
                Toggle("Mostra il player", isOn: $showNowPlaying)
                Toggle("Testo sincronizzato (da lrclib.net: invia titolo e artista)", isOn: $showLyrics)
                    .disabled(!showNowPlaying)
            }
            Section("Prossimo evento") {
                Toggle("Mostra il prossimo evento del Calendario, con il link della call", isOn: $showCalendar)
            }
            Section("Statistiche sistema") {
                Toggle("Mostra le statistiche", isOn: $showStats)
                let order = Pref.order(statsOrder, of: Pref.stats)
                ForEach(Array(order.enumerated()), id: \.element) { index, id in
                    HStack {
                        PrefToggle(title: Self.statNames[id] ?? id, key: Pref.statKeys[id] ?? id)
                        MoveButtons(name: Self.statNames[id] ?? id, order: order, index: index, stored: $statsOrder)
                    }
                }
                .disabled(!showStats)
            }
            Section("Controlli") {
                Toggle("Mostra gli slider", isOn: $showSliders)
                Group {
                    Toggle("Volume", isOn: $sliderVolume)
                    Toggle("Luminosità schermo", isOn: $sliderBrightness)
                    Toggle("Luminosità tastiera", isOn: $sliderKeyboard)
                }
                .disabled(!showSliders)
                Toggle("Batteria", isOn: $showBattery)
                Toggle("Batteria di mouse, tastiera e trackpad Bluetooth", isOn: $showDevices)
            }
        }
        .formStyle(.grouped)
    }
}

/// Up and down arrows that reorder a comma-separated list kept in the preferences.
private struct MoveButtons: View {
    let name: String
    let order: [String]
    let index: Int
    @Binding var stored: String

    var body: some View {
        HStack {
            Button { move(by: -1) } label: { Image(systemName: "chevron.up") }
                .disabled(index == 0)
                .accessibilityLabel("Sposta su \(name)")
            Button { move(by: 1) } label: { Image(systemName: "chevron.down") }
                .disabled(index == order.count - 1)
                .accessibilityLabel("Sposta giù \(name)")
        }
        .buttonStyle(.borderless)
    }

    private func move(by offset: Int) {
        var o = order
        o.swapAt(index, index + offset)
        stored = o.joined(separator: ",")
    }
}

/// A toggle for a preference whose key is only known at run time (on by default).
private struct PrefToggle: View {
    let title: String
    @AppStorage private var isOn: Bool

    init(title: String, key: String) {
        self.title = title
        _isOn = AppStorage(wrappedValue: true, key)
    }

    var body: some View { Toggle(title, isOn: $isOn) }
}

private struct ActivitiesTab: View {
    let hub: Hub
    @AppStorage(Pref.liveNowPlaying) private var liveNowPlaying = true
    @AppStorage(Pref.liveCharging) private var liveCharging = true
    @AppStorage(Pref.hudVolume) private var hudVolume = true
    @AppStorage(Pref.hudBrightness) private var hudBrightness = true
    @AppStorage(Pref.hudKeyboard) private var hudKeyboard = true
    @AppStorage(Pref.hudDuration) private var hudDuration = 1.6
    @AppStorage(Pref.replaceSystemHUD) private var replaceSystemHUD = true
    @AppStorage(Pref.hideLiveInFullscreen) private var hideLiveInFullscreen = true
    @AppStorage(Pref.liveTrackChange) private var liveTrackChange = true
    @AppStorage(Pref.idleUsage) private var idleUsage = false
    @AppStorage(Pref.idleCharging) private var idleCharging = false
    @AppStorage(Pref.maxActivities) private var maxActivities = 3
    @AppStorage(Pref.liveOutputChange) private var liveOutputChange = true
    @AppStorage(Pref.usageAlerts) private var usageAlerts = true
    @AppStorage(Pref.usageAlertLow) private var alertLow = 0.8
    @AppStorage(Pref.usageAlertHigh) private var alertHigh = 0.95
    @AppStorage(Pref.liveLowBattery) private var liveLowBattery = true
    @AppStorage(Pref.liveNotices) private var liveNotices = true
    @AppStorage(Pref.liveClaudeWorking) private var liveClaudeWorking = true
    @AppStorage(Pref.liveFiles) private var liveFiles = true
    @AppStorage(Pref.filesToShelf) private var filesToShelf = true
    @AppStorage(Pref.liveCalendar) private var liveCalendar = true
    @AppStorage(Pref.liveDeviceLow) private var liveDeviceLow = true
    @AppStorage(Pref.liveStatsAlerts) private var liveStatsAlerts = true
    @AppStorage(Pref.soundAttention) private var soundAttention = "Glass"
    @AppStorage(Pref.soundLimit) private var soundLimit = "Sosumi"
    private static let sounds = ((try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds")) ?? [])
        .map { ($0 as NSString).deletingPathExtension }.sorted()

    var body: some View {
        Form {
            Section("Notch chiusa") {
                Picker("Cose mostrate insieme", selection: $maxActivities) {
                    ForEach(1...3, id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Se c'è più di una cosa da mostrare, la notch si divide: la prima resta nella notch, la seconda va in una bolla a destra, la terza a sinistra.")
                Toggle("Copertina e onde mentre suona qualcosa", isOn: $liveNowPlaying)
                Toggle("Titolo del brano quando cambia", isOn: $liveTrackChange)
                Toggle("Limite AI più alto ai lati della notch, quando non suona niente", isOn: $idleUsage)
                Toggle("Avviso quando metti in carica e a carica completa", isOn: $liveCharging)
                Toggle("Uscita audio quando cambia (AirPods, casse…)", isOn: $liveOutputChange)
                Toggle("Tempo a fine carica ai lati della notch, per tutta la carica", isOn: $idleCharging)
                Toggle("Avviso batteria scarica (20% e 10%)", isOn: $liveLowBattery)
                Toggle("Avvisi da Claude Code e dagli script (nothc7y-notify)", isOn: $liveNotices)
                Toggle("Claude al lavoro: spinner e tempo mentre Claude Code risponde", isOn: $liveClaudeWorking)
                Toggle("Avviso a fine download e per gli screenshot", isOn: $liveFiles)
                if liveFiles { Toggle("Metti i file sulla mensola", isOn: $filesToShelf) }
                Toggle("Avviso 5 minuti prima di un evento", isOn: $liveCalendar)
                Toggle("Avviso mouse, tastiera o trackpad sotto il 20%", isOn: $liveDeviceLow)
                Toggle("Avviso CPU al massimo per 2 minuti o Mac molto caldo", isOn: $liveStatsAlerts)
                Toggle("Avviso quando un limite AI supera \(Int(alertLow * 100))% e \(Int(alertHigh * 100))%, e quando torna libero", isOn: $usageAlerts)
                if usageAlerts {
                    LabeledSlider(title: "Primo avviso", value: $alertLow, range: 0.5...0.9, step: 0.05, format: { "\(Int(($0 * 100).rounded()))%" })
                    LabeledSlider(title: "Secondo avviso", value: $alertHigh, range: 0.8...1, step: 0.01, format: { "\(Int(($0 * 100).rounded()))%" })
                }
                Toggle("Nascondi la copertina con app a tutto schermo", isOn: $hideLiveInFullscreen)
            }
            Section("Suoni") {
                soundPicker("Quando un'AI chiede attenzione o ha finito", selection: $soundAttention)
                soundPicker("Avvisi dei limiti AI", selection: $soundLimit)
            }
            Section("HUD nella notch") {
                Toggle("Volume", isOn: $hudVolume)
                Toggle("Luminosità schermo", isOn: $hudBrightness)
                Toggle("Luminosità tastiera", isOn: $hudKeyboard)
                LabeledSlider(title: "Durata", value: $hudDuration, range: 0.6...4, format: { String(format: "%.1f s", $0) })
            }
            Section {
                Toggle("Sostituisci l'HUD di macOS", isOn: $replaceSystemHUD)
                    .onChange(of: replaceSystemHUD) { hub.applyKeyTapPref() }
                if replaceSystemHUD {
                    if hub.tapActive {
                        Label("Attivo: i tasti volume e luminosità passano dalla notch", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Text("Serve l'accesso Accessibilità per intercettare i tasti. Senza, la notch mostra comunque i cambi ma compare anche l'HUD di sistema.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Concedi accesso Accessibilità…") {
                            hub.keys.requestAccess()
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func soundPicker(_ title: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("Nessuno").tag("")
            ForEach(Self.sounds, id: \.self) { Text($0).tag($0) }
        }
        .onChange(of: selection.wrappedValue) { _, name in NSSound(named: NSSound.Name(name))?.play() } // preview
    }
}

private struct AITab: View {
    let hub: Hub
    @AppStorage(Pref.usageRefreshMinutes) private var refreshMinutes = 5.0
    @AppStorage(Pref.agyPath) private var agyPath = ""
    @AppStorage(Pref.showUsage) private var showUsage = true
    @AppStorage(Pref.usageShowRemaining) private var showRemaining = false

    var body: some View {
        Form {
            Section("AI attive") {
                ForEach(Provider.allCases) { p in
                    ProviderRow(provider: p, usage: hub.usage)
                }
                if !showUsage {
                    Text("I limiti sono nascosti: riattivali nella scheda Pannello.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("Percentuale", selection: $showRemaining) {
                    Text("Usata").tag(false)
                    Text("Rimanente").tag(true)
                }
            }
            Section("Aggiornamento") {
                LabeledSlider(title: "Ogni", value: $refreshMinutes, range: 1...30, step: 1, format: { "\(Int($0)) min" })
                Text("All'apertura della notch i dati vengono aggiornati se hanno più di 3 minuti.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Aggiorna ora") { hub.usage.refresh() }
            }
            Section("Fonti") {
                Text("Claude: token di Claude Code nel Portachiavi. ChatGPT: ~/.codex/auth.json. AGY: `agy usage`. I token restano sul Mac e vanno solo al loro servizio; nothc7y non li rinnova mai.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("Percorso agy", text: $agyPath, prompt: Text(UsageService.agyPath() ?? "~/.local/bin/agy"))
            }
        }
        .formStyle(.grouped)
    }
}

/// One AI: whether it is shown, what it last answered, and the way to sign in when that is what is missing.
private struct ProviderRow: View {
    let provider: Provider
    let usage: UsageService
    @AppStorage private var isOn: Bool

    init(provider: Provider, usage: UsageService) {
        self.provider = provider
        self.usage = usage
        _isOn = AppStorage(wrappedValue: true, provider.prefKey)
    }

    var body: some View {
        HStack {
            Toggle(isOn: $isOn) {
                Text(title)
                if isOn { Text(status) }
            }
            .onChange(of: isOn) { if isOn { usage.refresh(maxAge: 180) } }
            if isOn, case .failed(_, needsLogin: true) = usage.states[provider] {
                Button("Accedi…") { usage.signIn(provider) }
            }
        }
    }

    private var title: String {
        switch provider {
        case .claude: "Claude"
        case .antigravity: "AGY (Antigravity)"
        case .chatgpt: "ChatGPT (Codex)"
        }
    }

    private var status: String {
        if usage.signingIn.contains(provider) { return "Completa l'accesso nel browser" }
        return switch usage.states[provider] {
        case .ok(let s): s.windows.map { "\($0.label) \(Int(($0.used * 100).rounded()))%" }.joined(separator: " · ")
        case .failed(let message, _): message
        case .loading, nil: "—"
        }
    }
}

private struct InfoTab: View {
    let hub: Hub
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Versione", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                LabeledContent("Schermo", value: hub.hasHardwareNotch ? "notch \(Int(hub.notchSize.width))×\(Int(hub.notchSize.height)) pt" : "notch virtuale")
            }
            Section("Stato") {
                status("Accessibilità (tasti)", ok: hub.keys.trusted, detail: hub.tapActive ? "tasti intercettati" : "non attiva")
                status("In riproduzione", ok: hub.media.track != nil, detail: hub.media.track == nil ? "niente in riproduzione" : (hub.media.appName.isEmpty ? "attivo" : hub.media.appName))
                status("Luminosità schermo", ok: hub.controls.hasBrightness, detail: hub.controls.hasBrightness ? "disponibile" : "nessuno schermo integrato")
                status("Luminosità tastiera", ok: hub.controls.hasKeyboard, detail: hub.controls.hasKeyboard ? "disponibile" : "non presente")
                status("Uscita audio", ok: hub.controls.hasVolume, detail: hub.controls.outputName.isEmpty ? "—" : hub.controls.outputName)
            }
            Section {
                Button("Ripristina le impostazioni predefinite…") { confirmReset = true }
                    .confirmationDialog("Ripristinare tutte le impostazioni di nothc7y?", isPresented: $confirmReset) {
                        Button("Ripristina", role: .destructive) {
                            Pref.defaults.keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
                        }
                    }
            }
        }
        .formStyle(.grouped)
    }

    private func status(_ title: String, ok: Bool, detail: String) -> some View {
        LabeledContent(title) {
            Label(detail, systemImage: ok ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(ok ? .green : .secondary)
        }
    }
}

private struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    let format: (Double) -> String

    var body: some View {
        LabeledContent(title) {
            HStack {
                if let step { Slider(value: $value, in: range, step: step) } else { Slider(value: $value, in: range) }
                Text(format(value)).monospacedDigit().frame(width: 56, alignment: .trailing).foregroundStyle(.secondary)
            }
        }
    }
}

import Foundation

/// UserDefaults keys. Views read them with @AppStorage, services with UserDefaults.standard;
/// `defaults` is registered at launch so both sides agree on the starting values.
nonisolated enum Pref {
    // General
    static let showMenuBarIcon = "showMenuBarIcon"
    static let screenMode = "screenMode"              // "notch" (built-in, else main) | "main"
    static let virtualNotch = "virtualNotch"          // draw a notch on screens without one
    // Interaction
    static let hoverToExpand = "hoverToExpand"
    static let hoverDelay = "hoverDelay"
    static let collapseDelay = "collapseDelay"
    static let clickToExpand = "clickToExpand"
    static let haptics = "haptics"
    static let swipeTracks = "swipeTracks"            // two-finger swipe on the notch: next / previous song
    // Appearance
    static let expandedWidth = "expandedWidth"
    static let cornerRadius = "cornerRadius"
    static let artworkTint = "artworkTint"
    static let accentHex = "accentHex"
    // Expanded modules
    static let showUsage = "showUsage"
    static let usageClaude = "usageClaude"
    static let usageAntigravity = "usageAntigravity"
    static let usageChatGPT = "usageChatGPT"
    static let usageShowRemaining = "usageShowRemaining"
    static let usageRefreshMinutes = "usageRefreshMinutes"
    static let agyPath = "agyPath"
    static let showNowPlaying = "showNowPlaying"
    static let showSliders = "showSliders"
    static let sliderVolume = "sliderVolume"
    static let sliderBrightness = "sliderBrightness"
    static let sliderKeyboard = "sliderKeyboard"
    static let showBattery = "showBattery"
    // Live activities (closed notch)
    static let liveNowPlaying = "liveNowPlaying"
    static let liveCharging = "liveCharging"
    static let hudVolume = "hudVolume"
    static let hudBrightness = "hudBrightness"
    static let hudKeyboard = "hudKeyboard"
    static let hudDuration = "hudDuration"
    static let replaceSystemHUD = "replaceSystemHUD"
    static let hideLiveInFullscreen = "hideLiveInFullscreen"
    static let liveTrackChange = "liveTrackChange"
    static let usageAlerts = "usageAlerts"
    static let liveLowBattery = "liveLowBattery"
    static let liveNotices = "liveNotices"
    static let liveClaudeWorking = "liveClaudeWorking"   // spinner beside the notch while Claude Code works
    static let liveFiles = "liveFiles"                   // finished downloads and screenshots
    static let filesToShelf = "filesToShelf"
    static let showDevices = "showDevices"               // Bluetooth mouse/keyboard/trackpad levels in the panel
    static let liveDeviceLow = "liveDeviceLow"
    static let showStats = "showStats"                   // CPU, RAM, network, heat row
    static let statCPU = "statCPU"
    static let statRAM = "statRAM"
    static let statNetwork = "statNetwork"
    static let statHeat = "statHeat"
    static let statsOrder = "statsOrder"                 // comma list of cpu, ram, network, heat
    static let liveStatsAlerts = "liveStatsAlerts"
    static let showLyrics = "showLyrics"                 // synced lyrics from lrclib.net
    static let showCalendar = "showCalendar"             // next event row
    static let liveCalendar = "liveCalendar"             // notice 5 min before
    /// System sound names ("" = none) for an AI asking for attention and for a usage-limit alert.
    static let soundAttention = "soundAttention"
    static let soundLimit = "soundLimit"
    /// Points added to the notch height macOS reports, to match the real camera housing.
    static let notchHeightAdjust = "notchHeightAdjust"
    /// Paths of the files parked on the notch (data, no default).
    static let shelfItems = "shelfItems"
    static let hotKey = "hotKey"
    static let idleUsage = "idleUsage"
    /// How many things the closed notch shows at once (1–3): the first in the notch, then a bubble right, then left.
    static let maxActivities = "maxActivities"
    static let idleCharging = "idleCharging"
    static let liveOutputChange = "liveOutputChange"
    static let usageAlertLow = "usageAlertLow"
    static let usageAlertHigh = "usageAlertHigh"
    static let sectionOrder = "sectionOrder"      // comma list of usage, media, controls

    @MainActor static let defaults: [String: Any] = [
        showMenuBarIcon: true,
        screenMode: "notch",
        virtualNotch: true,
        hoverToExpand: true,
        hoverDelay: 0.12,
        collapseDelay: 0.35,
        clickToExpand: true,
        haptics: true,
        swipeTracks: true,
        expandedWidth: 600.0,
        cornerRadius: 26.0,
        artworkTint: true,
        accentHex: "#FF9F0A",
        showUsage: true,
        usageClaude: true,
        usageAntigravity: true,
        usageChatGPT: true,
        usageShowRemaining: false,
        usageRefreshMinutes: 5.0,
        agyPath: "",
        showNowPlaying: true,
        showSliders: true,
        sliderVolume: true,
        sliderBrightness: true,
        sliderKeyboard: true,
        showBattery: true,
        liveNowPlaying: true,
        liveCharging: true,
        hudVolume: true,
        hudBrightness: true,
        hudKeyboard: true,
        hudDuration: 1.6,
        replaceSystemHUD: true,
        hideLiveInFullscreen: true,
        liveTrackChange: true,
        usageAlerts: true,
        liveLowBattery: true,
        liveNotices: true,
        liveClaudeWorking: true,
        liveFiles: true,
        filesToShelf: true,
        showDevices: true,
        liveDeviceLow: true,
        showStats: true,
        statCPU: true,
        statRAM: true,
        statNetwork: true,
        statHeat: true,
        statsOrder: "cpu,ram,network,heat",
        liveStatsAlerts: true,
        showLyrics: true,
        showCalendar: true,
        liveCalendar: true,
        soundAttention: "Glass",
        soundLimit: "Sosumi",
        // macOS reports 32 pt, the real housing (and the menu bar) is 33 pt on the 13" Air.
        notchHeightAdjust: 1.0,
        hotKey: "ctrlOptCmdN",
        idleUsage: false,
        maxActivities: 3,
        idleCharging: false,
        liveOutputChange: true,
        usageAlertLow: 0.8,
        usageAlertHigh: 0.95,
        sectionOrder: "usage,media,controls",
    ]

    static let sections = ["usage", "media", "controls", "shelf", "calendar", "stats"]

    /// The tiles of the statistics row, by id, with the key that switches each one on.
    static let statKeys = ["cpu": statCPU, "ram": statRAM, "network": statNetwork, "heat": statHeat]

    /// Stored order, repaired: unknown ids dropped, missing ones appended.
    static func order(_ raw: String, of known: [String] = sections) -> [String] {
        let listed = raw.split(separator: ",").map(String.init).filter(known.contains)
        var seen = Set<String>()
        let unique = listed.filter { seen.insert($0).inserted }
        return unique + known.filter { !unique.contains($0) }
    }

    static let stats = ["cpu", "ram", "network", "heat"]

    /// The statistics row has something to show: it is on and at least one tile is.
    static var statsVisible: Bool { bool(showStats) && statKeys.values.contains(where: bool) }

    static func bool(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
    static func double(_ key: String) -> Double { UserDefaults.standard.double(forKey: key) }
}

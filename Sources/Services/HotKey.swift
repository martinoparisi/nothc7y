import Carbon.HIToolbox

/// One global shortcut through Carbon's RegisterEventHotKey: no Accessibility needed, and the key
/// combination is swallowed only while registered.
final class HotKey {
    static let presets: [(id: String, title: String)] = [
        ("none", "Nessuna"),
        ("ctrlOptCmdN", "⌃⌥⌘N"),
        ("optCmdN", "⌥⌘N"),
        ("ctrlOptN", "⌃⌥N"),
        ("ctrlOptCmdSpace", "⌃⌥⌘Spazio"),
    ]

    var action: () -> Void = {}
    private(set) var current = "none"
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func register(_ preset: String) {
        guard preset != current else { return }
        current = preset
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        guard let (code, modifiers) = Self.combo(preset) else { return }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
                guard let userData else { return noErr }
                MainActor.assumeIsolated { Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue().action() }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        RegisterEventHotKey(code, modifiers, EventHotKeyID(signature: OSType(0x6E633779), id: 1), GetApplicationEventTarget(), 0, &ref) // 'nc7y'
    }

    private static func combo(_ preset: String) -> (UInt32, UInt32)? {
        let ctrl = UInt32(controlKey), opt = UInt32(optionKey), cmd = UInt32(cmdKey)
        switch preset {
        case "ctrlOptCmdN": return (UInt32(kVK_ANSI_N), ctrl | opt | cmd)
        case "optCmdN": return (UInt32(kVK_ANSI_N), opt | cmd)
        case "ctrlOptN": return (UInt32(kVK_ANSI_N), ctrl | opt)
        case "ctrlOptCmdSpace": return (UInt32(kVK_Space), ctrl | opt | cmd)
        default: return nil
        }
    }
}

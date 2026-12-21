import AppKit
import Carbon.HIToolbox

/// The three ways to take a screenshot. The raw value is the UserDefaults key
/// suffix and the hot key id, so it must not change.
enum CaptureMode: String, CaseIterable, Codable {
    case area, window, display

    var title: String {
        switch self {
        case .area: "Capture Area"
        case .window: "Capture Window"
        case .display: "Capture Display"
        }
    }

    var hotKeyID: UInt32 {
        switch self {
        case .area: 1
        case .window: 2
        case .display: 3
        }
    }
}

/// Settings live in UserDefaults under these keys; the SwiftUI settings view
/// reads the same keys with @AppStorage.
enum Prefs {
    static let d = UserDefaults.standard
    static let shortcutsChanged = Notification.Name("GlintShortcutsChanged")

    static var desktopPath: String {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.path
            ?? NSHomeDirectory() + "/Desktop"
    }

    static func registerDefaults() {
        d.register(defaults: [
            "background": true,
            "blur": 0.6,
            "padding": 0.5,
            "aiNaming": true,
            "copyAfterCapture": false,
            "sound": true,
            "saveFolder": desktopPath,
        ])
    }

    static var background: Bool { d.bool(forKey: "background") }
    static var blur: Double { d.double(forKey: "blur") }
    static var padding: Double { d.double(forKey: "padding") }
    static var aiNaming: Bool { d.bool(forKey: "aiNaming") }
    static var copyAfterCapture: Bool { d.bool(forKey: "copyAfterCapture") }
    static var sound: Bool { d.bool(forKey: "sound") }
    static var saveFolder: URL {
        let path = d.string(forKey: "saveFolder") ?? desktopPath
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    // ⌃⇧3/4/5 by default: macOS keeps ⌘⇧3/4/5 for its own screenshots, and
    // these are free in nearly every app.
    static func defaultShortcut(_ mode: CaptureMode) -> Shortcut {
        let mods = NSEvent.ModifierFlags([.control, .shift]).rawValue
        switch mode {
        case .display: return Shortcut(keyCode: UInt32(kVK_ANSI_3), modifiers: mods)
        case .area: return Shortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: mods)
        case .window: return Shortcut(keyCode: UInt32(kVK_ANSI_5), modifiers: mods)
        }
    }

    static func shortcut(_ mode: CaptureMode) -> Shortcut? {
        let key = "shortcut." + mode.rawValue
        guard let data = d.data(forKey: key) else { return defaultShortcut(mode) }
        // An empty value means the person cleared the shortcut.
        if data.isEmpty { return nil }
        return try? JSONDecoder().decode(Shortcut.self, from: data)
    }

    static func setShortcut(_ s: Shortcut?, for mode: CaptureMode) {
        let key = "shortcut." + mode.rawValue
        if let s, let data = try? JSONEncoder().encode(s) {
            d.set(data, forKey: key)
        } else {
            d.set(Data(), forKey: key)
        }
        NotificationCenter.default.post(name: shortcutsChanged, object: nil)
    }
}

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt

    var flags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifiers).intersection([.command, .option, .control, .shift])
    }

    var carbonModifiers: UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }

    var display: String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s + Shortcut.keyName(keyCode)
    }

    /// For NSMenuItem.keyEquivalent, which wants the unshifted character.
    var menuKey: String {
        let name = Shortcut.keyName(keyCode)
        return name.count == 1 ? name.lowercased() : ""
    }

    private static let special: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
        kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19",
    ]

    /// The key's label on the current keyboard layout.
    static func keyName(_ code: UInt32) -> String {
        if let s = special[Int(code)] { return s }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                                  UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                  &dead, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return "?" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }
}

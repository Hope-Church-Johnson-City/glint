import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @AppStorage("background") private var background = true
    @AppStorage("blur") private var blur = 0.6
    @AppStorage("padding") private var padding = 0.5
    @AppStorage("aiNaming") private var aiNaming = true
    @AppStorage("copyAfterCapture") private var copyAfterCapture = false
    @AppStorage("sound") private var sound = true
    @AppStorage("saveFolder") private var saveFolder = Prefs.desktopPath
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                ShortcutRow(mode: .area)
                ShortcutRow(mode: .window)
                ShortcutRow(mode: .display)
            } header: {
                Text("Shortcuts")
            } footer: {
                Text("While choosing, Space switches between area and window, and Esc cancels. To use ⌘⇧3 and ⌘⇧4, turn off the macOS screenshot shortcuts in System Settings › Keyboard › Keyboard Shortcuts first.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Background") {
                Toggle("Blurred wallpaper behind screenshots", isOn: $background)
                LabeledContent("Blur") {
                    Slider(value: $blur, in: 0...1).disabled(!background)
                }
                LabeledContent("Padding") {
                    Slider(value: $padding, in: 0...1).disabled(!background)
                }
            }

            Section("Saving") {
                LabeledContent("Save to") {
                    HStack {
                        Text((saveFolder as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Choose…", action: chooseFolder)
                    }
                }
                Toggle(isOn: $aiNaming) {
                    Text("Name files with on-device AI")
                    Text(Namer.availabilityNote)
                }
                Toggle("Copy to clipboard after capture", isOn: $copyAfterCapture)
            }

            Section("General") {
                Toggle("Play capture sound", isOn: $sound)
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in setLaunchAtLogin(on) }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: saveFolder)
        if panel.runModal() == .OK, let url = panel.url { saveFolder = url.path }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

/// Click, then press the new shortcut. Esc cancels; Delete clears it.
struct ShortcutRow: View {
    let mode: CaptureMode
    @State private var shortcut: Shortcut?
    @State private var recording = false
    @State private var monitor: Any?
    @State private var failed = false

    var body: some View {
        LabeledContent(mode.title) {
            HStack(spacing: 8) {
                if failed {
                    Text("In use by another app").font(.caption).foregroundStyle(.red)
                }
                Button(recording ? "Type shortcut…" : (shortcut?.display ?? "None")) {
                    recording ? stop() : start()
                }
                .frame(minWidth: 110)
                if shortcut != Prefs.defaultShortcut(mode) {
                    Button("Reset") { set(Prefs.defaultShortcut(mode)) }
                        .buttonStyle(.link)
                }
            }
        }
        .onAppear {
            shortcut = Prefs.shortcut(mode)
            failed = AppDelegate.failedShortcuts.contains(mode)
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        HotKeys.shared.unregisterAll()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            switch Int(event.keyCode) {
            case 53 where flags.isEmpty: // Esc
                stop()
            case 51 where flags.isEmpty, 117 where flags.isEmpty: // Delete
                set(nil)
            default:
                // A shortcut needs ⌘, ⌥ or ⌃ so it doesn't swallow normal typing
                // (function keys can stand alone).
                let isFunctionKey = (96...122).contains(Int(event.keyCode))
                guard !flags.intersection([.command, .option, .control]).isEmpty || isFunctionKey else {
                    NSSound.beep()
                    return nil
                }
                set(Shortcut(keyCode: UInt32(event.keyCode), modifiers: flags.rawValue))
            }
            return nil
        }
    }

    private func set(_ s: Shortcut?) {
        shortcut = s
        Prefs.setShortcut(s, for: mode)
        stop()
        failed = AppDelegate.failedShortcuts.contains(mode)
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording {
            recording = false
            NotificationCenter.default.post(name: Prefs.shortcutsChanged, object: nil)
        }
    }
}

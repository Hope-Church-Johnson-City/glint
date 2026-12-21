import AppKit
import ScreenCaptureKit
import SwiftUI

@main
struct GlintMain {
    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static var failedShortcuts: Set<CaptureMode> = []

    private var statusItem: NSStatusItem!
    private let capture = CaptureController()
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.registerDefaults()
        Shot.clearTemporaryFiles()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Glint")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        registerHotKeys()
        NotificationCenter.default.addObserver(forName: Prefs.shortcutsChanged, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.registerHotKeys() }
        }

        if !runTestArguments(), !CGPreflightScreenCaptureAccess() {
            // Adds Glint to the Screen Recording list and shows the system prompt.
            CGRequestScreenCaptureAccess()
        }
    }

    func registerHotKeys() {
        HotKeys.shared.unregisterAll()
        Self.failedShortcuts = []
        for mode in CaptureMode.allCases {
            guard let s = Prefs.shortcut(mode) else { continue }
            let ok = HotKeys.shared.register(id: mode.hotKeyID, shortcut: s) { [weak self] in
                self?.capture.start(mode)
            }
            if !ok { Self.failedShortcuts.insert(mode) }
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for mode in CaptureMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(captureFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            if let s = Prefs.shortcut(mode), !s.menuKey.isEmpty {
                item.keyEquivalent = s.menuKey
                item.keyEquivalentModifierMask = s.flags
            }
            menu.addItem(item)
        }
        menu.addItem(.separator())

        let bg = NSMenuItem(title: "Wallpaper Background", action: #selector(toggleBackground), keyEquivalent: "")
        bg.target = self
        bg.state = Prefs.background ? .on : .off
        menu.addItem(bg)

        let folder = NSMenuItem(title: "Open \(Prefs.saveFolder.lastPathComponent)", action: #selector(openSaveFolder), keyEquivalent: "")
        folder.target = self
        menu.addItem(folder)

        if !CGPreflightScreenCaptureAccess() {
            menu.addItem(.separator())
            let perm = NSMenuItem(title: "Allow Screen Recording…", action: #selector(openPrivacy), keyEquivalent: "")
            perm.target = self
            menu.addItem(perm)
        }

        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(NSMenuItem(title: "Quit Glint", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func captureFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = CaptureMode(rawValue: raw) else { return }
        // Let the menu finish closing so it isn't in the picture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.capture.start(mode) }
    }

    @objc private func toggleBackground() {
        Prefs.d.set(!Prefs.background, forKey: "background")
    }

    @objc private func openSaveFolder() {
        NSWorkspace.shared.open(Prefs.saveFolder)
    }

    @objc private func openPrivacy() {
        CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView())
            let window = NSWindow(contentViewController: host)
            window.title = "Glint Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Test hooks
    //
    //   Glint --test-display <dir>          capture the display under the mouse
    //   Glint --test-window <dir>           capture the frontmost window
    //   Glint --test-area x,y,w,h <dir>     capture a rect (points) of the display under the mouse
    //   Glint --test-overlay area|window    show the chooser
    //   Glint --test-settings               open Settings
    //
    // The capture tests show the preview card as usual and also write the
    // styled image to <dir> under the model's name.

    private func runTestArguments() -> Bool {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(where: { $0.hasPrefix("--test-") }) else { return false }
        let flag = args[i]
        let rest = Array(args.dropFirst(i + 1))
        if flag == "--test-settings" { showSettings(); return true }
        if flag == "--test-overlay" {
            capture.start(rest.first == "window" ? .window : .area)
            return true
        }
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let screen = NSScreen.underMouse
                let front = NSWorkspace.shared.frontmostApplication
                var context = CaptureContext(appName: front?.localizedName,
                                             windowTitle: front.flatMap { CaptureController.frontWindowTitle(pid: $0.processIdentifier) })
                var image: CGImage
                var isWindow = false
                var dir = rest.last.map { URL(fileURLWithPath: $0) }
                switch flag {
                case "--test-window":
                    guard let w = CaptureController.windowCandidates(content).first else { print("no windows"); return }
                    image = try await CaptureController.captureWindow(w.window)
                    context = CaptureContext(appName: w.appName, windowTitle: w.title)
                    isWindow = true
                case "--test-area":
                    let n = (rest.first ?? "").split(separator: ",").compactMap { Double($0) }
                    guard n.count == 4 else { print("bad rect"); return }
                    let full = try await CaptureController.captureDisplay(screen, content: content)
                    guard let c = CaptureController.crop(full, to: CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), in: screen)
                    else { print("bad crop"); return }
                    image = c
                    if rest.count < 2 { dir = nil }
                default:
                    image = try await CaptureController.captureDisplay(screen, content: content)
                }
                capture.deliver(image, isWindow: isWindow, screen: screen, context: context)
                guard let dir else { return }
                // deliver() styles on another thread; wait for its card.
                var tries = 0
                while PreviewStack.shared.cards.isEmpty, tries < 100 {
                    try await Task.sleep(for: .milliseconds(100))
                    tries += 1
                }
                guard let shot = PreviewStack.shared.cards.first?.shot else { print("no card"); return }
                let t0 = Date()
                let url = try await shot.save(to: dir)
                print("saved \(url.path) in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
            } catch {
                print("test failed: \(error)")
            }
        }
        return true
    }
}

import AppKit
import ScreenCaptureKit

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    static var underMouse: NSScreen {
        let p = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(p, $0.frame, false) } ?? main ?? screens[0]
    }
}

/// Global coordinates: Cocoa's origin is the primary screen's bottom-left,
/// CoreGraphics' (window lists, ScreenCaptureKit) is its top-left.
enum Coords {
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func cocoa(fromCG r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    static var cgMouse: CGPoint {
        let p = NSEvent.mouseLocation
        return CGPoint(x: p.x, y: primaryHeight - p.y)
    }
}

struct WindowCandidate {
    let window: SCWindow
    let cgFrame: CGRect
    let appName: String?
    let title: String?
}

struct CaptureContext {
    var appName: String?
    var windowTitle: String?
}

/// One screenshot from the moment the shortcut is pressed to the preview card.
@MainActor
final class CaptureController {
    private var overlay: SelectionOverlay?
    private var busy = false

    func start(_ mode: CaptureMode) {
        guard !busy else { return }
        busy = true
        let front = NSWorkspace.shared.frontmostApplication
        let context = CaptureContext(appName: front?.localizedName,
                                     windowTitle: front.flatMap { Self.frontWindowTitle(pid: $0.processIdentifier) })
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                switch mode {
                case .display:
                    let screen = NSScreen.underMouse
                    let image = try await Self.captureDisplay(screen, content: content)
                    busy = false
                    deliver(image, isWindow: false, screen: screen, context: context)
                case .area, .window:
                    // Freeze every display first, so the picture doesn't move
                    // while the person is choosing (menus, video, tooltips).
                    var frozen: [SelectionOverlay.Frozen] = []
                    for screen in NSScreen.screens {
                        let image = try await Self.captureDisplay(screen, content: content)
                        frozen.append(.init(screen: screen, image: image))
                    }
                    let candidates = Self.windowCandidates(content)
                    overlay = SelectionOverlay(mode: mode, frozen: frozen, candidates: candidates) { [weak self] outcome in
                        self?.finishSelection(outcome, context: context, returnTo: front)
                    }
                }
            } catch {
                busy = false
                Self.showCaptureError(error)
            }
        }
    }

    private func finishSelection(_ outcome: SelectionOverlay.Outcome, context: CaptureContext,
                                 returnTo front: NSRunningApplication?) {
        overlay = nil
        // The overlay made Glint active to get key presses; hand focus back.
        if let front, front.bundleIdentifier != Bundle.main.bundleIdentifier { front.activate() }
        switch outcome {
        case .cancelled:
            busy = false
        case let .area(frozen, rect):
            busy = false
            guard let image = Self.crop(frozen.image, to: rect, in: frozen.screen) else { return }
            deliver(image, isWindow: false, screen: frozen.screen, context: context)
        case let .window(candidate, screen):
            Task {
                defer { busy = false }
                do {
                    let image = try await Self.captureWindow(candidate.window)
                    let ctx = CaptureContext(appName: candidate.appName ?? context.appName, windowTitle: candidate.title)
                    deliver(image, isWindow: true, screen: screen, context: ctx)
                } catch {
                    Self.showCaptureError(error)
                }
            }
        }
    }

    /// Area selection in the overlay's points → pixels of the frozen image.
    static func crop(_ image: CGImage, to rect: CGRect, in screen: NSScreen) -> CGImage? {
        let s = CGFloat(image.width) / screen.frame.width
        let px = CGRect(x: rect.minX * s, y: (screen.frame.height - rect.maxY) * s,
                        width: rect.width * s, height: rect.height * s).integral
        return image.cropping(to: px)
    }

    func deliver(_ raw: CGImage, isWindow: Bool, screen: NSScreen, context: CaptureContext) {
        if Prefs.sound { Self.shutter?.stop(); Self.shutter?.play() }
        let scale = screen.backingScaleFactor
        let background = Prefs.background
        Task {
            var composed = raw
            if background {
                let wallpaper = await Styler.liveWallpaper(for: screen)
                composed = await Task.detached(priority: .userInitiated) {
                    Styler.compose(raw, wallpaper: wallpaper, scale: scale, screen: screen, isWindow: isWindow)
                }.value
            }
            let shot = Shot(raw: raw, image: composed, scale: scale, context: context)
            if Prefs.copyAfterCapture { shot.copyToClipboard() }
            shot.startNaming()
            PreviewStack.shared.add(shot)
        }
    }

    private static let shutter = NSSound(contentsOfFile:
        "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif",
        byReference: true)

    // MARK: ScreenCaptureKit

    static func captureDisplay(_ screen: NSScreen, content: SCShareableContent) async throws -> CGImage {
        guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
            throw CaptureError.noDisplay
        }
        // Leave out Glint's own windows: earlier previews and the overlay.
        let mine = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(filter.contentRect.width * scale)
        config.height = Int(filter.contentRect.height * scale)
        config.showsCursor = false
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    static func captureWindow(_ window: SCWindow) async throws -> CGImage {
        // A single-window filter captures the whole window even where other
        // windows cover it, with transparent rounded corners.
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(filter.contentRect.width * scale)
        config.height = Int(filter.contentRect.height * scale)
        config.showsCursor = false
        config.captureResolution = .best
        config.ignoreShadowsSingleWindow = true
        config.shouldBeOpaque = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Normal app windows, front to back. The window list gives the order;
    /// ScreenCaptureKit gives the capturable window.
    static func windowCandidates(_ content: SCShareableContent) -> [WindowCandidate] {
        let byID = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
        let me = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return [] }
        var result: [WindowCandidate] = []
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let number = info[kCGWindowNumber as String] as? UInt32,
                  let window = byID[number],
                  (info[kCGWindowOwnerPID as String] as? pid_t) != me,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width > 40, bounds.height > 40 else { continue }
            result.append(WindowCandidate(window: window, cgFrame: bounds,
                                          appName: info[kCGWindowOwnerName as String] as? String,
                                          title: window.title))
        }
        return result
    }

    static func frontWindowTitle(pid: pid_t) -> String? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        let w = list.first {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }
        let title = w?[kCGWindowName as String] as? String
        return (title?.isEmpty ?? true) ? nil : title
    }

    enum CaptureError: LocalizedError {
        case noDisplay
        var errorDescription: String? { "That display isn't available to capture." }
    }

    static func showCaptureError(_ error: Error) {
        let alert = NSAlert()
        if !CGPreflightScreenCaptureAccess() {
            alert.messageText = "Glint needs Screen Recording permission"
            alert.informativeText = "Turn on Glint in System Settings › Privacy & Security › Screen & System Audio Recording, then quit and reopen Glint."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        } else {
            alert.messageText = "Couldn't take the screenshot"
            alert.informativeText = error.localizedDescription
            NSApp.activate()
            alert.runModal()
        }
    }
}

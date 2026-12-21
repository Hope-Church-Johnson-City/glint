import AppKit

/// The full-screen chooser for area and window captures: one window per
/// display, each showing that display frozen at the moment the shortcut was
/// pressed. Space switches between area and window; Esc cancels.
@MainActor
final class SelectionOverlay {
    struct Frozen {
        let screen: NSScreen
        let image: CGImage
    }

    enum Outcome {
        case area(Frozen, CGRect) // rect in the screen's own points, origin bottom-left
        case window(WindowCandidate, NSScreen)
        case cancelled
    }

    private(set) var mode: CaptureMode
    let candidates: [WindowCandidate]
    private(set) var hovered: WindowCandidate?
    private var windows: [OverlayWindow] = []
    private let completion: (Outcome) -> Void
    private var done = false

    init(mode: CaptureMode, frozen: [Frozen], candidates: [WindowCandidate], completion: @escaping (Outcome) -> Void) {
        self.mode = mode
        self.candidates = candidates
        self.completion = completion
        for f in frozen {
            let win = OverlayWindow(contentRect: f.screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            win.setFrame(f.screen.frame, display: false)
            win.level = .screenSaver
            win.isOpaque = true
            win.hasShadow = false
            win.acceptsMouseMovedEvents = true
            win.isReleasedWhenClosed = false
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let view = OverlayView(frame: CGRect(origin: .zero, size: f.screen.frame.size), frozen: f, overlay: self)
            win.contentView = view
            windows.append(win)
        }
        NSApp.activate()
        for w in windows { w.orderFrontRegardless() }
        let key = windows.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? windows.first
        key?.makeKey()
        if let view = key?.contentView { key?.makeFirstResponder(view) }
        NSCursor.crosshair.set()
        mouseMoved()
    }

    func toggleMode() {
        mode = (mode == .area) ? .window : .area
        mouseMoved()
    }

    func mouseMoved() {
        hovered = (mode == .window) ? candidates.first { $0.cgFrame.contains(Coords.cgMouse) } : nil
        for w in windows { w.contentView?.needsDisplay = true }
    }

    func finish(_ outcome: Outcome) {
        guard !done else { return }
        done = true
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
        completion(outcome)
    }
}

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class OverlayView: NSView {
    private let frozen: SelectionOverlay.Frozen
    private unowned let overlay: SelectionOverlay
    private var dragStart: NSPoint?
    private var selection: NSRect?
    private var tracking: NSTrackingArea?

    init(frame: NSRect, frozen: SelectionOverlay.Frozen, overlay: SelectionOverlay) {
        self.frozen = frozen
        self.overlay = overlay
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    /// The mouse in this view's coordinates, or nil when it's on another display.
    private var localMouse: NSPoint? {
        let p = NSEvent.mouseLocation
        guard NSMouseInRect(p, frozen.screen.frame, false) else { return nil }
        return NSPoint(x: p.x - frozen.screen.frame.minX, y: p.y - frozen.screen.frame.minY)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        ctx.draw(frozen.image, in: bounds)
        let dim = NSColor.black.withAlphaComponent(0.32)

        switch overlay.mode {
        case .area, .display:
            if let r = selection {
                dimAll(except: r, color: dim)
                NSColor.white.setStroke()
                let border = NSBezierPath(rect: r.insetBy(dx: -0.5, dy: -0.5))
                border.lineWidth = 1
                border.stroke()
                let s = frozen.screen.backingScaleFactor
                drawTag("\(Int(r.width * s)) × \(Int(r.height * s))", below: r)
            } else if let m = localMouse {
                NSColor.white.withAlphaComponent(0.6).setStroke()
                let guides = NSBezierPath()
                guides.move(to: NSPoint(x: 0, y: m.y.rounded() + 0.5))
                guides.line(to: NSPoint(x: bounds.maxX, y: m.y.rounded() + 0.5))
                guides.move(to: NSPoint(x: m.x.rounded() + 0.5, y: 0))
                guides.line(to: NSPoint(x: m.x.rounded() + 0.5, y: bounds.maxY))
                guides.lineWidth = 1
                guides.setLineDash([4, 4], count: 2, phase: 0)
                guides.stroke()
            }
            if localMouse != nil, selection == nil {
                drawHint("Drag to capture   ·   Space: window   ·   Esc: cancel")
            }
        case .window:
            if let h = overlay.hovered {
                let global = Coords.cocoa(fromCG: h.cgFrame)
                let r = global.offsetBy(dx: -frozen.screen.frame.minX, dy: -frozen.screen.frame.minY)
                dimAll(except: r, color: dim)
                NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
                r.fill(using: .sourceOver)
                NSColor.controlAccentColor.setStroke()
                let border = NSBezierPath(rect: r.insetBy(dx: 1.5, dy: 1.5))
                border.lineWidth = 3
                border.stroke()
            } else {
                dim.setFill()
                bounds.fill(using: .sourceOver)
            }
            if localMouse != nil {
                drawHint("Click a window   ·   Space: area   ·   Esc: cancel")
            }
        }
    }

    private func dimAll(except hole: NSRect, color: NSColor) {
        let path = NSBezierPath(rect: bounds)
        path.append(NSBezierPath(rect: hole))
        path.windingRule = .evenOdd
        color.setFill()
        path.fill()
    }

    private func pill(_ text: String, size: CGFloat) -> (NSAttributedString, NSSize) {
        let s = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .medium),
            .foregroundColor: NSColor.white,
        ])
        return (s, s.size())
    }

    private func drawTag(_ text: String, below r: NSRect) {
        let (s, size) = pill(text, size: 11)
        var origin = NSPoint(x: r.minX, y: r.minY - size.height - 10)
        if origin.y < 4 { origin.y = r.minY + 6 }
        origin.x = min(max(origin.x, 4), bounds.maxX - size.width - 14)
        let bg = NSRect(x: origin.x, y: origin.y, width: size.width + 12, height: size.height + 4)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: bg, xRadius: 4, yRadius: 4).fill()
        s.draw(at: NSPoint(x: bg.minX + 6, y: bg.minY + 2))
    }

    private func drawHint(_ text: String) {
        let (s, size) = pill(text, size: 13)
        let bg = NSRect(x: bounds.midX - size.width / 2 - 14, y: 48, width: size.width + 28, height: size.height + 12)
        NSColor.black.withAlphaComponent(0.62).setFill()
        NSBezierPath(roundedRect: bg, xRadius: bg.height / 2, yRadius: bg.height / 2).fill()
        s.draw(at: NSPoint(x: bg.minX + 14, y: bg.minY + 6))
    }

    // MARK: Events

    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
        overlay.mouseMoved()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        if overlay.mode == .window {
            if let h = overlay.hovered { overlay.finish(.window(h, frozen.screen)) }
            return
        }
        dragStart = convert(event.locationInWindow, from: nil)
        selection = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard overlay.mode != .window, let start = dragStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        let r = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
        selection = r.intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil }
        guard overlay.mode != .window else { return }
        if let r = selection?.integral, r.width >= 4, r.height >= 4 {
            overlay.finish(.area(frozen, r))
        } else {
            selection = nil
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) { overlay.finish(.cancelled) }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: overlay.finish(.cancelled) // Esc
        case 49: // Space
            selection = nil
            dragStart = nil
            overlay.toggleMode()
        default: super.keyDown(with: event)
        }
    }
}

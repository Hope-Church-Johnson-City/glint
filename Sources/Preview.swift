import AppKit

/// The stack of screenshot cards in the lower-left corner. It sits on the
/// display with the mouse and moves when the mouse moves to another display,
/// until each card is saved, copied, dragged out or closed.
@MainActor
final class PreviewStack {
    static let shared = PreviewStack()
    static let margin: CGFloat = 18
    static let gap: CGFloat = 12

    private(set) var cards: [PreviewCard] = [] // newest first, at the bottom
    private var screenID: CGDirectDisplayID?
    private var timer: Timer?
    var dragging = false

    func add(_ shot: Shot) {
        let screen = NSScreen.underMouse
        if cards.isEmpty { screenID = screen.displayID }
        let card = PreviewCard(shot: shot, stack: self)
        cards.insert(card, at: 0)
        let target = currentScreen
        var start = frames(on: target)[0]
        start.origin.x = target.visibleFrame.minX - start.width
        card.panel.setFrame(start, display: false)
        card.panel.alphaValue = 0
        card.panel.orderFrontRegardless()
        layout(animated: true)
        startFollowing()
    }

    func remove(_ card: PreviewCard) {
        guard let i = cards.firstIndex(where: { $0 === card }) else { return }
        cards.remove(at: i)
        var out = card.panel.frame
        out.origin.x -= out.width * 0.6
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            card.panel.animator().setFrame(out, display: true)
            card.panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated { card.panel.orderOut(nil) }
        })
        layout(animated: true)
        if cards.isEmpty { stopFollowing() }
    }

    private var currentScreen: NSScreen {
        NSScreen.screens.first { $0.displayID == screenID } ?? NSScreen.underMouse
    }

    private func frames(on screen: NSScreen) -> [NSRect] {
        let vf = screen.visibleFrame
        var y = vf.minY + Self.margin
        return cards.map { c in
            let f = NSRect(x: vf.minX + Self.margin - PreviewCard.inset, y: y - PreviewCard.inset,
                           width: c.panelSize.width, height: c.panelSize.height)
            y += c.cardSize.height + Self.gap
            return f
        }
    }

    private func layout(animated: Bool) {
        let target = frames(on: currentScreen)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = animated ? 0.3 : 0
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            for (card, frame) in zip(cards, target) {
                card.panel.animator().setFrame(frame, display: true)
                card.panel.animator().alphaValue = 1
            }
        }
    }

    // A light poll rather than a global mouse monitor: it needs no
    // permission and costs nothing noticeable at 5 Hz.
    private func startFollowing() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated { PreviewStack.shared.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopFollowing() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard !cards.isEmpty, !dragging else { return }
        let screen = NSScreen.underMouse
        if screen.displayID != screenID || !NSScreen.screens.contains(where: { $0.displayID == screenID }) {
            screenID = screen.displayID
            layout(animated: true)
        }
    }
}

final class PreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PreviewCard {
    /// Room around the card for its shadow.
    static let inset: CGFloat = 18

    let shot: Shot
    unowned let stack: PreviewStack
    let panel: PreviewPanel
    let cardSize: NSSize
    var panelSize: NSSize { NSSize(width: cardSize.width + Self.inset * 2, height: cardSize.height + Self.inset * 2) }

    init(shot: Shot, stack: PreviewStack) {
        self.shot = shot
        self.stack = stack
        let aspect = CGFloat(shot.image.width) / CGFloat(shot.image.height)
        var w: CGFloat = 236, h = w / aspect
        if h > 172 { h = 172; w = h * aspect }
        cardSize = NSSize(width: min(max(w, 140).rounded(), 236), height: min(max(h, 104).rounded(), 172))

        panel = PreviewPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = PreviewCardView(frame: NSRect(origin: .zero, size: panelSize), card: self)
        panel.contentView = view
        shot.onNameChange = { [weak view] in view?.updateName() }
    }

    // MARK: Actions

    private var busy = false

    func save() {
        guard !busy else { return }
        busy = true
        let view = panel.contentView as? PreviewCardView
        if shot.naming { view?.setStatus("Naming…") }
        Task {
            do {
                let url = try await shot.save(to: Prefs.saveFolder)
                view?.setStatus("Saved \(url.deletingPathExtension().lastPathComponent)")
                try? await Task.sleep(for: .milliseconds(650))
                stack.remove(self)
            } catch {
                busy = false
                view?.updateName()
                let alert = NSAlert(error: error)
                NSApp.activate()
                alert.runModal()
            }
        }
    }

    func saveAs() {
        guard !busy else { return }
        busy = true
        Task {
            let name = await shot.resolvedName()
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = name + ".png"
            panel.directoryURL = Prefs.saveFolder
            NSApp.activate()
            if panel.runModal() == .OK, let url = panel.url {
                do {
                    try shot.write(to: url)
                    stack.remove(self)
                } catch {
                    NSAlert(error: error).runModal()
                }
            }
            busy = false
        }
    }

    func copy(styled: Bool = true) {
        shot.copyToClipboard(styled: styled)
        (panel.contentView as? PreviewCardView)?.setStatus("Copied")
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            stack.remove(self)
        }
    }

    func open() {
        guard let url = try? shot.temporaryFile() else { return }
        NSWorkspace.shared.open(url)
        stack.remove(self)
    }

    func close() { stack.remove(self) }
}

/// A borderless button drawn as a translucent pill.
final class HUDButton: NSButton {
    private let normal: CGFloat

    init(title: String, symbol: String? = nil, size: CGFloat = 12, background: CGFloat = 0.22,
         target: AnyObject?, action: Selector) {
        normal = background
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.backgroundColor = NSColor.white.withAlphaComponent(background).cgColor
        self.target = target
        self.action = action
        if let symbol {
            let config = NSImage.SymbolConfiguration(pointSize: size, weight: .bold)
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(config)
            contentTintColor = .white
            imagePosition = .imageOnly
            toolTip = title
        } else {
            attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: .semibold),
                .foregroundColor: NSColor.white,
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func mouseDown(with event: NSEvent) {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(normal + 0.2).cgColor
        super.mouseDown(with: event)
        layer?.backgroundColor = NSColor.white.withAlphaComponent(normal).cgColor
    }
}

final class PreviewCardView: NSView, NSDraggingSource {
    private unowned let card: PreviewCard
    private let shadowHost = NSView()
    private let imageHost = NSView()
    private let hover = NSView()
    private let chip = NSView()
    private let chipLabel = NSTextField(labelWithString: "")
    private var copyButton: HUDButton!
    private var saveButton: HUDButton!
    private var closeButton: HUDButton!
    private var downPoint: NSPoint?
    private var status: String?

    init(frame: NSRect, card: PreviewCard) {
        self.card = card
        super.init(frame: frame)
        wantsLayer = true
        let cardRect = bounds.insetBy(dx: PreviewCard.inset, dy: PreviewCard.inset)

        shadowHost.frame = cardRect
        shadowHost.wantsLayer = true
        if let l = shadowHost.layer {
            l.shadowColor = NSColor.black.cgColor
            l.shadowOpacity = 0.4
            l.shadowRadius = 10
            l.shadowOffset = CGSize(width: 0, height: -3)
            l.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: cardRect.size), cornerWidth: 12,
                                  cornerHeight: 12, transform: nil)
        }
        addSubview(shadowHost)

        imageHost.frame = cardRect
        imageHost.wantsLayer = true
        if let l = imageHost.layer {
            l.contents = card.shot.image
            l.contentsGravity = .resizeAspectFill
            l.cornerRadius = 12
            l.masksToBounds = true
            l.borderWidth = 0.5
            l.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
            l.backgroundColor = NSColor.black.cgColor
        }
        addSubview(imageHost)

        hover.frame = imageHost.bounds
        hover.wantsLayer = true
        hover.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.42).cgColor
        hover.alphaValue = 0
        imageHost.addSubview(hover)

        copyButton = HUDButton(title: "Copy", target: self, action: #selector(copyClicked))
        saveButton = HUDButton(title: "Save", target: self, action: #selector(saveClicked))
        closeButton = HUDButton(title: "Close", symbol: "xmark", size: 9, background: 0.28,
                                target: self, action: #selector(closeClicked))
        let bw: CGFloat = 92, bh: CGFloat = 28
        let mid = NSPoint(x: hover.bounds.midX, y: hover.bounds.midY + 6)
        copyButton.frame = NSRect(x: mid.x - bw / 2, y: mid.y + 3, width: bw, height: bh)
        saveButton.frame = NSRect(x: mid.x - bw / 2, y: mid.y - bh - 3, width: bw, height: bh)
        closeButton.frame = NSRect(x: 7, y: hover.bounds.maxY - 27, width: 20, height: 20)
        for b in [copyButton!, saveButton!, closeButton!] { hover.addSubview(b) }

        chip.wantsLayer = true
        chip.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        chip.layer?.cornerRadius = 7
        chipLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        chipLabel.textColor = .white
        chipLabel.lineBreakMode = .byTruncatingTail
        chip.addSubview(chipLabel)
        imageHost.addSubview(chip)
        updateName()

        addTrackingArea(NSTrackingArea(rect: cardRect, options: [.mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func updateName() {
        if status != nil { return }
        let text: String
        if card.shot.aiName != nil {
            text = card.shot.currentName
        } else if card.shot.naming {
            text = "Naming…"
        } else {
            text = card.shot.currentName
        }
        layoutChip(text)
    }

    func setStatus(_ text: String) {
        status = text
        layoutChip(text)
    }

    private func layoutChip(_ text: String) {
        chipLabel.stringValue = text
        chipLabel.sizeToFit()
        let maxW = imageHost.bounds.width - 16
        let w = min(chipLabel.frame.width + 14, maxW)
        chip.frame = NSRect(x: 8, y: 8, width: w, height: 18)
        chipLabel.frame = NSRect(x: 7, y: 2, width: w - 14, height: 14)
    }

    override func mouseEntered(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            hover.animator().alphaValue = 1
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            hover.animator().alphaValue = 0
        }
    }

    @objc private func copyClicked() { card.copy() }
    @objc private func saveClicked() { card.save() }
    @objc private func closeClicked() { card.close() }

    // MARK: Dragging out, double-click, right-click

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            card.open()
            return
        }
        downPoint = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint else { return }
        let p = event.locationInWindow
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        downPoint = nil
        guard let url = try? card.shot.temporaryFile() else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let preview = NSImage(cgImage: card.shot.image, size: imageHost.frame.size)
        item.setDraggingFrame(imageHost.frame, contents: preview)
        card.stack.dragging = true
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) { downPoint = nil }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        card.stack.dragging = false
        if operation != [] { card.close() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        add("Save to \(Prefs.saveFolder.lastPathComponent)", #selector(saveClicked))
        add("Save As…", #selector(saveAsClicked))
        add("Copy", #selector(copyClicked))
        add("Copy Without Background", #selector(copyRawClicked))
        add("Open in Preview", #selector(openClicked))
        menu.addItem(.separator())
        add("Close", #selector(closeClicked))
        return menu
    }

    @objc private func saveAsClicked() { card.saveAs() }
    @objc private func copyRawClicked() { card.copy(styled: false) }
    @objc private func openClicked() { card.open() }
}

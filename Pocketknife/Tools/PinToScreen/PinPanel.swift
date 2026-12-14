import AppKit
import UniformTypeIdentifiers
import PocketknifeKit

/// A borderless, always-on-top window showing one pinned capture.
final class PinPanel: NSPanel {
    let image: CGImage
    private let originalSize: NSSize
    private let onClose: (PinPanel) -> Void
    private var didClose = false

    init(image: CGImage, frame: NSRect, onClose: @escaping (PinPanel) -> Void) {
        self.image = image
        self.originalSize = frame.size
        self.onClose = onClose
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)

        isFloatingPanel = true
        level = .floating
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        contentView = PinContentView(panel: self, image: NSImage(cgImage: image, size: frame.size))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var canBecomeKey: Bool { true }

    override func close() {
        guard !didClose else { return }
        didClose = true
        super.close()
        onClose(self)
    }

    /// Resizes around the center, keeping the aspect ratio, between 20% and 400%.
    func zoom(by factor: CGFloat) {
        guard factor.isFinite, factor > 0 else { return }
        let current = frame
        let minWidth = max(40, originalSize.width * 0.2)
        let maxWidth = originalSize.width * 4
        let width = min(max(current.width * factor, minWidth), maxWidth)
        let height = width * originalSize.height / originalSize.width
        setFrame(NSRect(x: current.midX - width / 2, y: current.midY - height / 2, width: width, height: height), display: true)
    }

    func resetSize() {
        let current = frame
        setFrame(
            NSRect(x: current.midX - originalSize.width / 2, y: current.midY - originalSize.height / 2,
                   width: originalSize.width, height: originalSize.height),
            display: true
        )
    }

    func copyImage() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([NSImage(cgImage: image, size: originalSize)])
    }

    func saveImage() {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        savePanel.nameFieldStringValue = "Pin \(formatter.string(from: Date())).png"
        NSApp.activate()
        if savePanel.runModal() == .OK, let url = savePanel.url {
            try? png.write(to: url)
        }
    }
}

private final class PinContentView: NSView {
    private weak var panel: PinPanel?
    private let imageView: NSImageView
    private let closeButton: NSButton

    init(panel: PinPanel, image: NSImage) {
        self.panel = panel
        imageView = NSImageView(image: image)
        closeButton = NSButton(
            image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close pin") ?? NSImage(),
            target: nil,
            action: nil
        )
        super.init(frame: NSRect(origin: .zero, size: image.size))

        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.3).cgColor

        imageView.imageScaling = .scaleAxesIndependently
        imageView.frame = bounds
        imageView.autoresizingMask = [.width, .height]
        addSubview(imageView)

        closeButton.isBordered = false
        closeButton.contentTintColor = .white
        closeButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        closeButton.wantsLayer = true
        closeButton.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        closeButton.layer?.cornerRadius = 11
        closeButton.frame = NSRect(x: 6, y: bounds.height - 28, width: 22, height: 22)
        closeButton.autoresizingMask = [.maxXMargin, .minYMargin]
        closeButton.target = self
        closeButton.action = #selector(closePin)
        closeButton.isHidden = true
        closeButton.toolTip = "Close pin"
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeButton.isHidden = true }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            panel?.close()
        } else {
            window?.performDrag(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.05
        panel?.zoom(by: 1 + step)
    }

    override func magnify(with event: NSEvent) {
        panel?.zoom(by: 1 + event.magnification)
    }

    override func keyDown(with event: NSEvent) {
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.keyCode == 53 {
            panel?.close()
        } else if event.modifierFlags.contains(.command), key == "c" {
            copyImage()
        } else if event.modifierFlags.contains(.command), key == "s" {
            panel?.saveImage()
        } else if event.modifierFlags.contains(.command), key == "0" {
            panel?.resetSize()
        } else {
            super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(item("Copy Image", #selector(copyImage), key: "c"))
        menu.addItem(item("Save as PNG…", #selector(saveImage), key: "s"))
        menu.addItem(.separator())

        let opacity = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu()
        for percent in [100, 75, 50, 25] {
            let entry = item("\(percent)%", #selector(setOpacity(_:)))
            entry.tag = percent
            entry.state = Int(((panel?.alphaValue ?? 1) * 100).rounded()) == percent ? .on : .off
            opacityMenu.addItem(entry)
        }
        opacity.submenu = opacityMenu
        menu.addItem(opacity)
        menu.addItem(item("Reset Size", #selector(resetSize), key: "0"))
        menu.addItem(.separator())
        menu.addItem(item("Close Pin", #selector(closePin)))
        menu.addItem(item("Close All Pins", #selector(closeAllPins)))
        return menu
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func copyImage() {
        panel?.copyImage()
        Toast.shared.show("Copied pinned image", symbol: "doc.on.doc")
    }

    @objc private func saveImage() { panel?.saveImage() }
    @objc private func resetSize() { panel?.resetSize() }
    @objc private func closePin() { panel?.close() }
    @objc private func closeAllPins() { PinManager.shared.closeAll() }

    @objc private func setOpacity(_ sender: NSMenuItem) {
        panel?.alphaValue = CGFloat(sender.tag) / 100
    }
}

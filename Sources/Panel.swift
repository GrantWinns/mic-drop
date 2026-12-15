import AppKit
import SwiftUI

/// The panel under the menu bar icon. Its top edge is fixed just below the menu bar. When the content gets
/// taller or shorter, only the bottom edge moves, so the panel can never run off the top of the screen.
final class MenuPanel: NSPanel {
    var onClose: (() -> Void)?

    private let host: NSHostingController<AnyView>
    private var size = CGSize(width: 320, height: 220)   // what the content needs; SwiftUI reports it
    private var outsideClicks: Any?
    private var top = CGPoint.zero        // center of the top edge
    private var area = NSRect.zero        // the part of the screen the panel must stay in

    init<Content: View>(_ content: Content) {
        host = NSHostingController(rootView: AnyView(EmptyView()))
        host.sizingOptions = []
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let back = NSVisualEffectView()
        back.material = .popover
        back.state = .active
        back.maskImage = MenuPanel.roundedMask(radius: 14)
        contentView = back
        host.view.translatesAutoresizingMaskIntoConstraints = false
        back.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: back.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: back.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: back.bottomAnchor),
        ])
        let measured = content.onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] new in
            guard let self, new.height > 1, new != self.size else { return }
            self.size = new
            // Not now: SwiftUI is in the middle of its layout. A resize here leaves the content at its old position.
            DispatchQueue.main.async { if self.isVisible { self.place() } }
        }
        // Content hangs from the top edge, also in the moment before the panel has its new height.
        host.rootView = AnyView(measured.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top))
    }

    override var canBecomeKey: Bool { true }      // the shortcut recorder needs the keyboard

    /// Opens below `icon` (screen coordinates) on `screen`.
    func open(below icon: NSRect, on screen: NSScreen) {
        area = screen.visibleFrame.insetBy(dx: 8, dy: 0)
        top = CGPoint(x: icon.midX, y: min(screen.visibleFrame.maxY, icon.minY) - 5)
        host.view.layoutSubtreeIfNeeded()
        place()
        makeKeyAndOrderFront(nil)
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.dismiss() }
    }

    func dismiss() {
        guard isVisible else { return }
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        orderOut(nil)
        onClose?()
    }

    override func resignKey() {
        super.resignKey()
        dismiss()
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }   // Esc

    private func place() {
        let x = max(area.minX, min(top.x - size.width / 2, area.maxX - size.width))
        setFrame(NSRect(x: x.rounded(), y: top.y - size.height, width: size.width, height: size.height), display: true)
        contentView?.layoutSubtreeIfNeeded()
        invalidateShadow()
    }

    private static func roundedMask(radius r: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: 2 * r + 1, height: 2 * r + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        image.resizingMode = .stretch
        return image
    }
}

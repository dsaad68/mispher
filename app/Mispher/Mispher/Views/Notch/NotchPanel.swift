import AppKit

/// Transparent panel that overlays the notch area. The window ignores mouse events and reposts
/// clicks that miss its content so they pass through to the app underneath; global event monitors
/// (see ``NotchWindowController``) detect clicks on the notch. Ported 1:1 from copilot-island.
final class NotchPanel: NSPanel {
    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true

        isOpaque = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        backgroundColor = .clear
        hasShadow = false

        isMovable = false

        collectionBehavior = [.fullScreenAuxiliary, .stationary, .canJoinAllSpaces, .ignoresCycle]

        level = .mainMenu + 3

        allowsToolTipsWhenApplicationIsInactive = true

        ignoresMouseEvents = true

        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        // Repost mouse-DOWNs only. A mouse-up always routes to the window that took the down
        // (AppKit's tracking), so a drag from the content into the miss area must complete
        // there - and reposting an up would flip `ignoresMouseEvents` while the notch stays
        // open, leaving it deaf to every later click. A miss-area down already sets
        // `ignoresMouseEvents`, so its matching up bypasses this window at the server level.
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            let locationInWindow = event.locationInWindow

            if let contentView, contentView.hitTest(locationInWindow) == nil {
                let screenLocation = convertPoint(toScreen: locationInWindow)
                ignoresMouseEvents = true

                DispatchQueue.main.async { [weak self] in
                    self?.repostMouseEvent(event, at: screenLocation)
                }
                return
            }
        }

        super.sendEvent(event)
    }

    private func repostMouseEvent(_ event: NSEvent, at screenLocation: NSPoint) {
        // CGEvent global coordinates are top-left-origin relative to the PRIMARY display
        // (screens[0]) - `NSScreen.main` is the key window's screen, which can be a different,
        // differently-sized monitor, landing the repost on a random spot in the app underneath.
        guard let primary = NSScreen.screens.first else { return }
        let cgPoint = CGPoint(x: screenLocation.x, y: primary.frame.maxY - screenLocation.y)

        let mouseType: CGEventType
        switch event.type {
        case .leftMouseDown: mouseType = .leftMouseDown
        case .rightMouseDown: mouseType = .rightMouseDown
        default: return
        }

        let mouseButton: CGMouseButton = event.type == .rightMouseDown ? .right : .left

        if let cgEvent = CGEvent(
            mouseEventSource: nil,
            mouseType: mouseType,
            mouseCursorPosition: cgPoint,
            mouseButton: mouseButton
        ) {
            cgEvent.post(tap: .cghidEventTap)
        }
    }
}

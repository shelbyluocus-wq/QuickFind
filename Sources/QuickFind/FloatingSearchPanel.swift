import AppKit
import SwiftUI

private final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    var activeTopHeight: CGFloat = 110

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Coordinates in NSView have y=0 at bottom, y=bounds.height at top.
        // Only intercept mouse events within the top `activeTopHeight` band so empty
        // transparent space below the collapsed bar clicks through cleanly.
        let distanceFromTop = bounds.height - point.y
        guard distanceFromTop >= 0 && distanceFromTop <= activeTopHeight else {
            return nil
        }
        return super.hitTest(point)
    }
}

@MainActor
public final class FloatingSearchPanel: NSPanel, NSWindowDelegate {
    public static let fixedWidth: CGFloat = 816
    public static let fixedHeight: CGFloat = 560

    private var previousApp: NSRunningApplication?
    private var onPanelHidden: (() -> Void)?
    private var isDismissing: Bool = false
    private var hitHeightUpdater: ((CGFloat) -> Void)?

    public init<Content: View>(
        rootView: Content,
        onHidden: @escaping () -> Void
    ) {
        self.onPanelHidden = onHidden
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.fixedWidth, height: Self.fixedHeight),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.isFloatingPanel = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.isMovableByWindowBackground = false
        self.hidesOnDeactivate = false
        self.delegate = self

        let hosting = PassThroughHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = NSRect(x: 0, y: 0, width: Self.fixedWidth, height: Self.fixedHeight)
        self.contentView = hosting
        self.hitHeightUpdater = { [weak hosting] h in
            hosting?.activeTopHeight = h
        }
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public func updateInteractiveHeight(_ height: CGFloat) {
        hitHeightUpdater?(height)
    }

    public func present() {
        isDismissing = false
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = front
        }

        positionOnActiveScreen()
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    public func dismiss(restorePreviousApp: Bool, animated: Bool = false, beforeOrderOut: (() -> Void)? = nil) {
        guard isVisible, !isDismissing else { return }
        isDismissing = true

        if animated {
            beforeOrderOut?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
                guard let self else { return }
                self.finishOrderOut(restorePreviousApp: restorePreviousApp)
            }
        } else {
            finishOrderOut(restorePreviousApp: restorePreviousApp)
        }
    }

    private func finishOrderOut(restorePreviousApp: Bool) {
        orderOut(nil)
        isDismissing = false
        onPanelHidden?()
        if restorePreviousApp, let app = previousApp, !app.isTerminated {
            app.activate(options: [])
        }
    }

    public func windowDidResignKey(_ notification: Notification) {
        if isVisible && !isDismissing {
            orderOut(nil)
            onPanelHidden?()
        }
    }

    private func positionOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }

        let x = round(visible.midX - Self.fixedWidth / 2)
        // Upper-fifth Spotlight anchor (fixed full canvas so typing NEVER resizes or wobbles the window)
        let topAnchor = visible.maxY - min(155, visible.height * 0.17)
        let y = round(max(visible.minY + 12, topAnchor - Self.fixedHeight))
        setFrame(NSRect(x: x, y: y, width: Self.fixedWidth, height: Self.fixedHeight), display: true)
    }
}

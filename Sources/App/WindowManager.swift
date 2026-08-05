import AppKit
import SwiftUI

@MainActor
public final class WindowManager: NSObject {
    public static let shared = WindowManager()

    public var window: NSPanel?

    public func setupNotchWindow() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 36),
            styleMask: [.borderless, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )

        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.acceptsMouseMovedEvents = true

        let hostingView = NSHostingView(rootView: DynamicIslandView())
        panel.contentView = hostingView

        self.window = panel
        repositionWindow(isExpanded: false)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        panel.orderFrontRegardless()
    }

    /// Bring the lightweight island surface back to the front without
    /// changing its expanded/collapsed state. The menu-bar item uses this as
    /// a reliable entry point when the notch surface is hard to locate.
    public func showNotchWindow() {
        window?.orderFrontRegardless()
    }

    @objc private func screenParametersChanged() {
        repositionWindow(isExpanded: SessionStateStore.shared.isExpanded)
    }

    public func targetScreen() -> NSScreen {
        let mode = SessionStateStore.shared.displayTargetMode

        switch mode {
        case .activeMouse:
            let mouseLocation = NSEvent.mouseLocation
            if let screenUnderMouse = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
                return screenUnderMouse
            }
            return NSScreen.main ?? NSScreen.screens.first!

        case .builtIn:
            if let builtIn = NSScreen.screens.first(where: { screen in
                if #available(macOS 12.0, *) {
                    return screen.safeAreaInsets.top > 20
                }
                return false
            }) {
                return builtIn
            }
            return NSScreen.screens.first ?? NSScreen.main!

        case .primaryScreen:
            return NSScreen.screens.first ?? NSScreen.main!
        }
    }

    public func repositionWindow(isExpanded: Bool) {
        guard let window = window else { return }
        let screen = targetScreen()

        let screenFrame = screen.frame
        let width: CGFloat = isExpanded ? 310 : 220
        let height: CGFloat = isExpanded ? 190 : 36

        let xPos = screenFrame.midX - (width / 2.0)
        // `screenFrame.maxY - height` puts a borderless panel directly inside
        // the physical top edge. On a MacBook with a camera notch, that can
        // place the whole island behind the notch/menu-bar mask. Keep the
        // island below the notch's safe-area inset so its text remains visible
        // while preserving the centered dynamic-island shape.
        let notchInset = max(screen.safeAreaInsets.top, 0)
        let topClearance: CGFloat = notchInset > 0 ? notchInset + 6 : 0
        let yPos = screenFrame.maxY - topClearance - height

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window.animator().setFrame(NSRect(x: xPos, y: yPos, width: width, height: height), display: true)
        }
    }
}

import AppKit
import SwiftUI

@MainActor
public final class WorkbenchWindowManager: NSObject, NSWindowDelegate {
    public static let shared = WorkbenchWindowManager()

    private var window: NSWindow?

    private override init() {
        super.init()
    }

    public func open(section: WorkbenchSection = .agent) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            NotificationCenter.default.post(
                name: .codexIslandWorkbenchSelectSection,
                object: section
            )
            return
        }

        let contentView = WorkbenchView(initialSection: section)
            .frame(minWidth: 900, minHeight: 620)
        let hostingView = NSHostingView(rootView: contentView)
        let workbenchWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        workbenchWindow.title = "CodexIsland 工作台"
        workbenchWindow.subtitle = "管家 Agent、任务和 Codex 会话导航"
        workbenchWindow.contentView = hostingView
        workbenchWindow.minSize = NSSize(width: 900, height: 620)
        workbenchWindow.isReleasedWhenClosed = false
        workbenchWindow.delegate = self
        workbenchWindow.setFrameAutosaveName("CodexIsland.Workbench")
        workbenchWindow.center()

        window = workbenchWindow
        workbenchWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func close() {
        window?.performClose(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

public extension Notification.Name {
    static let codexIslandWorkbenchSelectSection = Notification.Name(
        "CodexIsland.workbench.selectSection"
    )
}

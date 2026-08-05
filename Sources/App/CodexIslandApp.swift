import AppKit
import SwiftUI

@main
struct CodexIslandApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            Text("Codex Island 设置")
        }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    private var lockFD: Int32 = -1
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 设置为后台 Agent / Status Item 应用，避免出现 终端/命令行 窗口
        NSApp.setActivationPolicy(.accessory)

        // 0. 单实例文件锁检查：防止多次启动重复的 CodexIsland 进程
        if !acquireSingleInstanceLock() {
            print("[CodexIsland] 已有 CodexIsland 实例正在运行中，自动退出本重复进程。")
            exit(0)
        }

        // 菜单栏托盘是灵动岛之外的稳定快速入口。
        setupStatusItem()

        // 1. 自动注入 ~/.codex/hooks.json 钩子脚本 (静默运行)
        ensureCodexHooksRegistered()

        // 2. 统计服务：走 47 节点的真实 CPA 接口，轮询频率设为 5 分钟 (300 秒) 1 次
        CPAClient.shared.startPolling(interval: 300.0)

        // 3. 授权确认：Hook 监听 (http://127.0.0.1:4711/event)
        LocalIPCServer.shared.start()

        // 4. 任务列表：直接与 codex app-server 官方 JSON-RPC 接口交互获取任务列表
        CodexAppServerClient.shared.start()

        // 5. 本机任务库：只读投影，工作台和灵动岛共享最新摘要
        TaskStoreReader.shared.startAutoRefresh()

        // 6. 挂载贴合 Mac 刘海的灵动岛浮窗
        WindowManager.shared.setupNotchWindow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusItem = nil
        LocalIPCServer.shared.stop()
        CodexAppServerClient.shared.stop()
        TaskStoreReader.shared.stopAutoRefresh()
        CPAClient.shared.stopPolling()

        if lockFD >= 0 {
            flock(lockFD, LOCK_UN)
            close(lockFD)
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(
                systemSymbolName: "sparkles",
                accessibilityDescription: "CodexIsland"
            )
            button.image?.isTemplate = true
            button.toolTip = "CodexIsland：打开管家工作台"
        }

        let menu = NSMenu()
        menu.addItem(menuItem("打开工作台", icon: "rectangle.and.pencil.and.ellipsis", action: #selector(openWorkbench)))
        menu.addItem(menuItem("管家 Agent 对话", icon: "bubble.left.and.bubble.right.fill", action: #selector(openAgent)))
        menu.addItem(menuItem("任务看板", icon: "rectangle.3.group.fill", action: #selector(openTaskBoard)))
        menu.addItem(menuItem("Codex 会话", icon: "terminal.fill", action: #selector(openSessions)))
        menu.addItem(.separator())
        menu.addItem(menuItem("显示灵动岛", icon: "island", action: #selector(showNotch)))
        menu.addItem(menuItem("刷新任务数据", icon: "arrow.clockwise", action: #selector(refreshData)))
        menu.addItem(.separator())
        menu.addItem(menuItem("退出 CodexIsland", icon: "power", action: #selector(quitApp)))
        item.menu = menu
        statusItem = item
    }

    private func menuItem(_ title: String, icon: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
        return item
    }

    @objc private func openWorkbench() {
        Task { @MainActor in
            WorkbenchWindowManager.shared.open(section: .agent)
        }
    }

    @objc private func openAgent() {
        Task { @MainActor in
            WorkbenchWindowManager.shared.open(section: .agent)
        }
    }

    @objc private func openTaskBoard() {
        Task { @MainActor in
            WorkbenchWindowManager.shared.open(section: .tasks)
        }
    }

    @objc private func openSessions() {
        Task { @MainActor in
            WorkbenchWindowManager.shared.open(section: .sessions)
        }
    }

    @objc private func showNotch() {
        Task { @MainActor in
            WindowManager.shared.showNotchWindow()
        }
    }

    @objc private func refreshData() {
        Task { @MainActor in
            TaskStoreReader.shared.refresh()
            CodexAppServerClient.shared.fetchThreads()
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func acquireSingleInstanceLock() -> Bool {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/codex-island")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lockPath = dir.appendingPathComponent("codex-island.lock").path

        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        if fd < 0 {
            return true
        }

        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }

        self.lockFD = fd
        return true
    }

    private func ensureCodexHooksRegistered() {
        let scriptPath = "/Users/leng/Desktop/codepro/opencraft/CodexIsland/Scripts/install-hooks.sh"
        if FileManager.default.fileExists(atPath: scriptPath) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = [scriptPath]
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            try? p.run()
        }
    }
}

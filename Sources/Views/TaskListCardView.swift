import SwiftUI
import AppKit
import Combine

public struct TaskListCardView: View {
    @ObservedObject var store: SessionStateStore
    @State private var currentDate = Date()
    let timer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("进行中任务 (点击跳转)", systemImage: "list.bullet.rectangle.portrait.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.blue)

                Spacer()

                Text("\(store.activeTasks.count)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.white.opacity(0.8))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.blue.opacity(0.3))
                    .cornerRadius(4)
            }

            if store.activeTasks.isEmpty {
                HStack {
                    Spacer()
                    Text("当前无进行中的任务")
                        .font(.system(size: 10))
                        .foregroundColor(.gray)
                    Spacer()
                }
                .padding(.vertical, 4)
            } else {
                VStack(spacing: 6) {
                    ForEach(store.activeTasks) { task in
                        Button(action: {
                            jumpToSession(task)
                        }) {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(statusColor(for: task.status))
                                    .frame(width: 6, height: 6)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        if task.isPlanMode {
                                            Text("PLAN")
                                                .font(.system(size: 8, weight: .bold, design: .monospaced))
                                                .foregroundColor(.yellow)
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1)
                                                .background(Color.yellow.opacity(0.2))
                                                .cornerRadius(3)
                                        }

                                        Text(task.taskName)
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(.white)

                                        Spacer()
                                        
                                        // 耗时计时器
                                        Text("⏱ \(formattedElapsedTime(from: task.timestamp))")
                                            .font(.system(size: 8, weight: .semibold, design: .monospaced))
                                            .foregroundColor(.cyan.opacity(0.9))

                                        Image(systemName: "arrow.up.right.square")
                                            .font(.system(size: 9))
                                            .foregroundColor(.blue.opacity(0.8))
                                    }

                                    HStack {
                                        Text("📁 \(task.workspaceName)")
                                            .font(.system(size: 8, weight: .medium))
                                            .foregroundColor(.gray)

                                        Text("•")
                                            .font(.system(size: 8))
                                            .foregroundColor(.gray.opacity(0.5))

                                        Text(task.currentStep)
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundColor(.white.opacity(0.8))
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .padding(6)
                            .background(Color.white.opacity(0.06))
                            .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(10)
        .background(Color(white: 0.12))
        .cornerRadius(10)
        .onReceive(timer) { input in
            currentDate = input
        }
    }

    private func formattedElapsedTime(from startDate: Date) -> String {
        let seconds = max(0, Int(currentDate.timeIntervalSince(startDate)))
        if seconds < 60 {
            return "\(seconds)s"
        } else {
            let mins = seconds / 60
            let secs = seconds % 60
            return String(format: "%02d:%02d", mins, secs)
        }
    }

    private func jumpToSession(_ task: TaskProgressState) {
        print("[CodexIsland] 点击任务, 触发 Jump-Back 会话定位: \(task.sessionId)")
        // 1. 尝试使用 codex://threads/<id> 深度链接跳转到 Codex 桌面客户端
        if let url = URL(string: "codex://threads/\(task.sessionId)"), NSWorkspace.shared.open(url) {
            print("[CodexIsland] 已成功使用 codex://threads/ URL Scheme 跳转")
            return
        }

        // 2. 尝试激活终端/IDE (Ghostty, iTerm2, Terminal, VS Code, Trae, Codex 等)
        let appIdentifiers = [
            "com.openai.codex",
            "com.mitchellh.ghostty",
            "com.googlecode.iterm2",
            "com.apple.Terminal",
            "com.microsoft.VSCode",
            "com.trae.app"
        ]

        for bundleId in appIdentifiers {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
                app.activate()
                print("[CodexIsland] 已定位并激活终端/IDE 进程: \(bundleId)")
                return
            }
        }
    }

    private func statusColor(for status: String) -> Color {
        switch status.lowercased() {
        case "thinking", "processing": return .blue
        case "executing": return .green
        case "completed", "stop": return .purple
        case "error": return .red
        default: return .cyan
        }
    }
}

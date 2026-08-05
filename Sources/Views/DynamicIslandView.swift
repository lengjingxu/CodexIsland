import AppKit
import SwiftUI

/// The island is intentionally a small status surface. Complex task data and
/// all Agent conversation live in WorkbenchWindowManager's independent window.
public struct DynamicIslandView: View {
    @ObservedObject var store = SessionStateStore.shared
    @ObservedObject var taskStore = TaskStoreReader.shared

    public init() {}

    public var body: some View {
        VStack(spacing: 6) {
            CompactNotchView(store: store)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                        store.isExpanded.toggle()
                        WindowManager.shared.repositionWindow(isExpanded: store.isExpanded)
                    }
                }

            if store.isExpanded {
                IslandQuickPanelView(store: store, taskStore: taskStore)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .padding(4)
        .frame(width: store.isExpanded ? 310 : 220)
        .background(.black.opacity(0.94))
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: 10,
                bottomLeadingRadius: store.isExpanded ? 18 : 12,
                bottomTrailingRadius: store.isExpanded ? 18 : 12,
                topTrailingRadius: 10
            )
        )
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: 10,
                bottomLeadingRadius: store.isExpanded ? 18 : 12,
                bottomTrailingRadius: store.isExpanded ? 18 : 12,
                topTrailingRadius: 10
            )
            .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.6), radius: 10, x: 0, y: 4)
    }
}

private struct IslandQuickPanelView: View {
    @ObservedObject var store: SessionStateStore
    @ObservedObject var taskStore: TaskStoreReader

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.horizontal.circle.fill")
                    .foregroundStyle(.blue)
                Text("灵动岛快速入口")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text("轻量摘要")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let approval = store.pendingApproval {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("有一项操作等待确认")
                            .font(.caption.weight(.medium))
                        Text(approval.toolName)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
            } else if let task = store.activeTasks.first {
                HStack(spacing: 7) {
                    Circle()
                        .fill(Color.blue)
                        .frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.taskName)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Text(task.currentStep)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    WorkbenchStatusBadge(status: task.status)
                        .scaleEffect(0.85)
                }
            } else {
                HStack(spacing: 7) {
                    Circle()
                        .fill(taskStoreStateColor)
                        .frame(width: 7, height: 7)
                    Text(taskStoreStateTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(taskStore.activeSessions.count) 个运行会话")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    WorkbenchWindowManager.shared.open(section: .agent)
                } label: {
                    Label("打开工作台", systemImage: "rectangle.and.pencil.and.ellipsis")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if let session = taskStore.activeSessions.first {
                    Button {
                        open(session: session)
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("在原生 Codex 中打开当前任务会话")
                }
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var taskStoreStateTitle: String {
        switch taskStore.state {
        case .ready: return "任务库已连接"
        case .loading: return "任务库读取中"
        case .unavailable: return "任务库暂不可用"
        case .idle: return "等待任务库"
        }
    }

    private var taskStoreStateColor: Color {
        switch taskStore.state {
        case .ready: return .green
        case .loading: return .orange
        case .unavailable: return .red
        case .idle: return .secondary
        }
    }

    private func open(session: StoredTaskSession) {
        let value = session.deepLink.isEmpty
            ? "codex://threads/\(session.codexThreadId)"
            : session.deepLink
        guard let url = URL(string: value), url.scheme == "codex" else { return }
        _ = NSWorkspace.shared.open(url)
    }
}

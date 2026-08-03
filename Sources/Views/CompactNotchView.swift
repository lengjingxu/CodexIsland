import SwiftUI
import Combine

public struct CompactNotchView: View {
    @ObservedObject var store: SessionStateStore
    @State private var currentDate = Date()
    let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    public init(store: SessionStateStore) {
        self.store = store
    }

    public var body: some View {
        HStack(spacing: 6) {
            // 状态指示图标
            if store.pendingApproval != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundColor(.yellow)
            } else if let firstTask = store.activeTasks.first {
                Circle()
                    .fill(statusColor(for: firstTask.status))
                    .frame(width: 7, height: 7)
                    .scaleEffect(firstTask.status == "executing" ? 1.2 : 1.0)
                    .animation(.easeInOut(duration: 0.8).repeatForever(), value: firstTask.status)
            } else {
                Circle()
                    .fill(store.isCPAOnline ? Color.green : Color.orange)
                    .frame(width: 6, height: 6)
            }

            // 最小化中区：有任务显示任务进度与 PLAN 标志，否则显示配额进度条 + 剩余 % + 日期/时间
            if let approval = store.pendingApproval {
                Text("待授权: \(approval.toolName)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.yellow)
                    .lineLimit(1)
            } else if let activeTask = store.activeTasks.first {
                HStack(spacing: 4) {
                    if activeTask.isPlanMode {
                        Text("PLAN")
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundColor(.yellow)
                            .padding(.horizontal, 3)
                            .background(Color.yellow.opacity(0.2))
                            .cornerRadius(2)
                    }

                    Text(activeTask.currentStep)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    ProgressView()
                        .progressViewStyle(.circular)
                        .scaleEffect(0.5)
                        .frame(width: 12, height: 12)
                }
            } else {
                HStack(spacing: 6) {
                    // 极简微型进度条
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.15))
                            .frame(width: 40, height: 4)

                        Capsule()
                            .fill(LinearGradient(colors: [.green, .cyan], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(2, 40 * CGFloat(Double(store.remainingPercent) / 100.0)), height: 4)
                    }

                    Text("\(store.remainingPercent)%")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.green)

                    Text("•")
                        .font(.system(size: 8))
                        .foregroundColor(.gray)

                    Text(formattedDate(currentDate))
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.85))
                }
            }

            Spacer(minLength: 2)

            // 展开/收起箭头
            Image(systemName: store.isExpanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.white.opacity(0.4))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .onReceive(timer) { input in
            currentDate = input
        }
    }

    private func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd HH:mm"
        return formatter.string(from: date)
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

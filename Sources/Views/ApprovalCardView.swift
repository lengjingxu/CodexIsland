import SwiftUI

public struct ApprovalCardView: View {
    let approval: PendingApproval
    @ObservedObject var store: SessionStateStore

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("工具安全执行授权", systemImage: "shield.trianglebadge.exclamationmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.yellow)

                Spacer()

                Text(riskChinese(approval.riskLevel))
                    .font(.system(size: 8, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(riskColor(approval.riskLevel).opacity(0.2))
                    .foregroundColor(riskColor(approval.riskLevel))
                    .cornerRadius(4)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("调用工具:")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Text(approval.toolName)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                }

                Text(approval.toolArgsSummary)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.white.opacity(0.9))
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(6)
            }

            HStack(spacing: 12) {
                Button(action: {
                    print("[CodexIsland] 用户点击 拒绝授权 (Deny)")
                    store.resolveApproval(approved: false)
                }) {
                    HStack {
                        Image(systemName: "xmark.circle.fill")
                        Text("拒绝 (N)")
                    }
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.85))
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("n", modifiers: [])

                Button(action: {
                    print("[CodexIsland] 用户点击 确认授权 (Approve)")
                    store.resolveApproval(approved: true)
                }) {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                        Text("允许 (Y)")
                    }
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Color.green.opacity(0.85))
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("y", modifiers: [])
            }
        }
        .padding(10)
        .background(Color(white: 0.12))
        .cornerRadius(10)
    }

    private func riskColor(_ risk: String) -> Color {
        switch risk.lowercased() {
        case "high": return .red
        case "medium": return .orange
        default: return .yellow
        }
    }

    private func riskChinese(_ risk: String) -> String {
        switch risk.lowercased() {
        case "high": return "高风险"
        case "medium": return "中风险"
        default: return "普通风险"
        }
    }
}

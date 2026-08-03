import SwiftUI

public struct DynamicIslandView: View {
    @ObservedObject var store = SessionStateStore.shared

    public init() {}

    public var body: some View {
        VStack(spacing: 6) {
            // 顶栏灵动岛胶囊 (常显，贴合 Mac 刘海)
            CompactNotchView(store: store)
                .onTapGesture {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                        store.isExpanded.toggle()
                        WindowManager.shared.repositionWindow(isExpanded: store.isExpanded)
                    }
                }

            // 展开面板
            if store.isExpanded {
                VStack(spacing: 8) {
                    // 1. 确认授权卡片 (优先级最高)
                    if let approval = store.pendingApproval {
                        ApprovalCardView(approval: approval, store: store)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    // 2. 进行中任务列表卡片 (支持一键跳转)
                    TaskListCardView(store: store)
                        .transition(.move(edge: .top).combined(with: .opacity))

                    // 3. CPA 用量与配额卡片
                    CPAQuotaView(store: store)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            }
        }
        .padding(4)
        .frame(width: store.isExpanded ? 340 : 220)
        .background(Color.black)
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
        .shadow(color: Color.black.opacity(0.6), radius: 10, x: 0, y: 4)
    }
}

import SwiftUI

public struct CPAQuotaView: View {
    @ObservedObject var store: SessionStateStore
    @State private var isRefreshing: Bool = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 页眉
            HStack {
                Label("CPA 用量", systemImage: "gauge.open.with.lines.needle.33percent")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.cyan)

                Spacer()

                HStack(spacing: 6) {
                    Button(action: {
                        triggerManualRefresh()
                    }) {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 8, weight: .bold))
                                .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                                .animation(isRefreshing ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default, value: isRefreshing)

                            Text(store.isCPAOnline ? "CPA 已连" : "未连接")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundColor(store.isCPAOnline ? .green : .red)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background((store.isCPAOnline ? Color.green : Color.red).opacity(0.2))
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        withAnimation {
                            store.showSettings.toggle()
                        }
                    }) {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.gray)
                    }
                    .buttonStyle(.plain)
                }
            }

            // 如果开启设置面板，展示设置卡片
            if store.showSettings {
                CPASettingsView(store: store)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                // 配额进度与重置倒计时
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(store.activeAccountEmail.components(separatedBy: "@").first ?? store.activeAccountEmail)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.gray)
                        Spacer()
                        Text("剩余 \(store.remainingPercent)%")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(.green)
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.white.opacity(0.1))
                                .frame(height: 5)

                            RoundedRectangle(cornerRadius: 3)
                                .fill(LinearGradient(gradient: Gradient(colors: [.green, .cyan]), startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(0, min(geo.size.width, geo.size.width * CGFloat(Double(store.remainingPercent) / 100.0))), height: 5)
                        }
                    }
                    .frame(height: 5)

                    HStack {
                        Text("重置倒计时")
                            .font(.system(size: 9))
                            .foregroundColor(.gray)
                        Spacer()
                        Text(store.nextResetCountdownText)
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(.yellow)
                    }
                }

                Divider()
                    .background(Color.white.opacity(0.15))

                // CPA 用户 Key 列表
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("用户 Key (\(store.userUsages.count))")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white.opacity(0.7))
                        Spacer()
                    }

                    if store.userUsages.isEmpty {
                        Text("暂无用户 Key")
                            .font(.system(size: 9))
                            .foregroundColor(.gray)
                    } else {
                        ForEach(store.userUsages.prefix(4)) { user in
                            HStack {
                                Image(systemName: "key.fill")
                                    .font(.system(size: 8))
                                    .foregroundColor(.cyan)

                                Text(user.apiKey)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.9))

                                Spacer()

                                Text("正常")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundColor(.green)
                            }
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(Color(white: 0.12))
        .cornerRadius(10)
    }

    private func triggerManualRefresh() {
        isRefreshing = true
        CPAClient.shared.fetchData()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            isRefreshing = false
        }
    }
}

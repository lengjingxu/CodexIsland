import SwiftUI
import AppKit

public struct CPASettingsView: View {
    @ObservedObject var store = SessionStateStore.shared

    @State private var cpaUrl: String = ""
    @State private var managementKey: String = ""
    @State private var selectedIntervalMinutes: Int = 5
    @State private var selectedDisplayMode: DisplayTargetMode = .builtIn
    @State private var isSaving: Bool = false
    @State private var message: String? = nil
    @State private var isSuccess: Bool = false

    let intervalOptions = [1, 3, 5, 10, 15, 30]

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("CPA & 显示设置", systemImage: "gearshape.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.cyan)

                Spacer()

                Button(action: {
                    withAnimation {
                        store.showSettings = false
                    }
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(.gray)
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("灵动岛显示屏幕")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.gray)

                Picker("", selection: $selectedDisplayMode) {
                    ForEach(DisplayTargetMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .onChange(of: selectedDisplayMode) { _, newMode in
                    store.displayTargetMode = newMode
                    WindowManager.shared.repositionWindow(isExpanded: store.isExpanded)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("CPA 服务地址 (Base URL)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.gray)

                TextField("http://your-cpa-server.com", text: $cpaUrl)
                    .font(.system(size: 10, design: .monospaced))
                    .textFieldStyle(.plain)
                    .padding(6)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(5)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("管理密钥 (Management Key)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.gray)

                SecureField("输入 Bearer Key", text: $managementKey)
                    .font(.system(size: 10, design: .monospaced))
                    .textFieldStyle(.plain)
                    .padding(6)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(5)
            }

            HStack {
                Text("后台轮询频率:")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.gray)

                Spacer()

                Picker("", selection: $selectedIntervalMinutes) {
                    ForEach(intervalOptions, id: \.self) { min in
                        Text("\(min) 分钟").tag(min)
                    }
                }
                .labelsHidden()
                .frame(width: 85)
            }

            if let msg = message {
                Text(msg)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(isSuccess ? .green : .red)
            }

            HStack(spacing: 8) {
                Button(action: {
                    saveAndTestConfig()
                }) {
                    HStack {
                        if isSaving {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .scaleEffect(0.5)
                                .frame(width: 12, height: 12)
                        }
                        Text("保存配置并测试连通")
                    }
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Color.cyan.opacity(0.8))
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)

                Button(action: {
                    print("[CodexIsland] 用户触发退出应用")
                    NSApp.terminate(nil)
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "power")
                        Text("退出应用")
                    }
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.red)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.15))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.red.opacity(0.4), lineWidth: 1)
                    )
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(Color(white: 0.14))
        .cornerRadius(10)
        .onAppear {
            self.cpaUrl = CPAClient.shared.currentBaseURL
            self.managementKey = CPAClient.shared.currentManagementKey
            self.selectedIntervalMinutes = Int(CPAClient.shared.currentPollingInterval / 60.0)
            self.selectedDisplayMode = store.displayTargetMode
        }
    }

    private func saveAndTestConfig() {
        isSaving = true
        message = nil

        let intervalSecs = Double(selectedIntervalMinutes * 60)
        CPAClient.shared.updateConfig(url: cpaUrl, key: managementKey, interval: intervalSecs)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            isSaving = false
            if store.isCPAOnline {
                isSuccess = true
                message = "✅ 连接成功！已拉取最新 CPA 真实额度"
            } else {
                isSuccess = false
                message = "❌ 无法连接到 CPA 服务，请核对地址与 Key"
            }
        }
    }
}

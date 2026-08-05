import SwiftUI

public struct AgentChatView: View {
    @ObservedObject var store: AgentChatStore
    @StateObject private var voiceCoordinator: VoiceSessionCoordinator
    @State private var draft = ""
    @State private var voicePressBegan = false

    @MainActor
    public init(store: AgentChatStore) {
        self.store = store
        _voiceCoordinator = StateObject(wrappedValue: VoiceSessionCoordinator(
            input: DashScopeRealtimeASRClient(),
            output: DashScopeTTSClient()
        ))
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            messageList
            Divider()
            composer
        }
        .onAppear {
            store.start()
            voiceCoordinator.start()
        }
        .onDisappear {
            voiceCoordinator.stop()
            store.stop()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.title2)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 3) {
                Text("Codex 管家 Agent")
                    .font(.title2.weight(.semibold))
                HStack(spacing: 5) {
                    Circle()
                        .fill(connectionColor)
                        .frame(width: 7, height: 7)
                    Text(store.connectionState)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let managerSessionId = CodexIslandConfiguration.current.managerSessionId,
                       !managerSessionId.isEmpty {
                        Text("· managerSessionId 已绑定")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            Spacer()
            if store.isLoadingHistory {
                ProgressView()
                    .controlSize(.small)
            }
            Button {
                Task { await store.connectAndRestore() }
            } label: {
                Label("恢复会话", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if store.messages.isEmpty {
                        ContentUnavailableView(
                            "开始和管家 Agent 对话",
                            systemImage: "sparkles",
                            description: Text("提出需求、询问任务进度，或让管家检索历史任务。任务内代码对话仍在原生 Codex 中进行。")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                    } else {
                        ForEach(store.messages) { message in
                            AgentMessageBubble(message: message)
                                .id(message.id)
                        }
                    }

                    if let activityText = store.activityText {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(activityText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                    }

                    if let errorMessage = store.errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(24)
            }
            .onChange(of: store.messages.count) { _, _ in
                if let lastMessage = store.messages.last {
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo(lastMessage.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let voiceText = voicePreviewText {
                Label(voiceText, systemImage: "waveform")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if let voiceError = voiceCoordinator.errorMessage,
               voiceCoordinator.state == .error {
                Label(voiceError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack(alignment: .bottom, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    ChatComposerTextView(
                        text: $draft,
                        minHeight: 42,
                        maxHeight: 110,
                        onSend: sendDraft
                    )
                    .frame(minHeight: 42, maxHeight: 110)
                    .padding(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )

                    if draft.isEmpty {
                        Text("输入需求、追问或确认…（Return 发送，Shift+Return 换行）")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 14)
                            .padding(.leading, 12)
                            .allowsHitTesting(false)
                    }
                }

                VStack(spacing: 8) {
                    if store.isSending {
                        Button {
                            Task { await store.cancel() }
                        } label: {
                            Label("停止", systemImage: "stop.fill")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button {
                            sendDraft()
                        } label: {
                            Label("发送", systemImage: "arrow.up.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    voiceHoldButton
                }
            }
        }
        .padding(18)
        .background(.bar)
    }

    private var connectionColor: Color {
        switch store.connectionState {
        case "已连接": return .green
        case "连接中": return .orange
        case "连接失败": return .red
        default: return .secondary
        }
    }

    private func sendDraft() {
        let text = draft
        draft = ""
        Task { await store.send(text) }
    }

    private var voicePreviewText: String? {
        if !voiceCoordinator.partialTranscript.isEmpty {
            return "正在识别：\(voiceCoordinator.partialTranscript)"
        }
        if !voiceCoordinator.finalTranscript.isEmpty,
           voiceCoordinator.state == .sending || voiceCoordinator.state == .agentSpeaking {
            return "已识别：\(voiceCoordinator.finalTranscript)"
        }
        switch voiceCoordinator.state {
        case .listening: return "正在听，请继续说…"
        case .transcribing: return "正在通过 DashScope 实时 ASR 完成转写…"
        case .sending: return "语音需求已发送给管家 Agent…"
        case .agentSpeaking: return "管家 Agent 正在语音回复，按住按钮可打断"
        default: return nil
        }
    }

    private var voiceHoldButton: some View {
        Label(
            voicePressBegan ? "松开结束" : "按住说话",
            systemImage: voicePressBegan ? "waveform.circle.fill" : "mic.fill"
        )
        .font(.caption)
        .frame(minWidth: 92)
        .padding(.vertical, 6)
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .background(voicePressBegan ? Color.accentColor.opacity(0.18) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(voicePressBegan ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: 1)
        )
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !voicePressBegan else { return }
                    voicePressBegan = true
                    Task { await voiceCoordinator.armPushToTalk() }
                }
                .onEnded { _ in
                    guard voicePressBegan else { return }
                    voicePressBegan = false
                    Task { await voiceCoordinator.releasePushToTalk() }
                }
        )
        .help("Agent 对话：按住说话，松开后提交；不会进入任务内 Codex 会话")
    }
}

private struct AgentMessageBubble: View {
    let message: AgentMessage

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if message.role == .user { Spacer(minLength: 80) }
            Image(systemName: message.role == .user ? "person.circle.fill" : "sparkles")
                .foregroundStyle(message.role == .user ? Color.secondary : Color.blue)
                .padding(.top, 3)
            VStack(alignment: .leading, spacing: 5) {
                Text(message.role == .user ? "你" : "管家 Agent")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(message.text.isEmpty && message.isStreaming ? "…" : message.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if message.isStreaming {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(12)
            .background(message.role == .user ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            if message.role != .user { Spacer(minLength: 80) }
        }
    }
}

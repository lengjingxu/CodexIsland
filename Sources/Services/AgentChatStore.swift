import Combine
import Foundation

@MainActor
public final class AgentChatStore: ObservableObject {
    public static let shared = AgentChatStore()

    @Published public private(set) var messages: [AgentMessage] = []
    @Published public private(set) var connectionState: String = "未连接"
    @Published public private(set) var activityText: String?
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var isSending = false
    @Published public private(set) var isLoadingHistory = false
    @Published public private(set) var currentTurnId: String?

    private let transport: AgentChatTransport
    private var eventTask: Task<Void, Never>?
    private var hasStarted = false
    private var streamingMessageID: String?
    private var lastEventKey: String?
    private var managerConversationId: String?
    private var managerDatabaseURL: URL?

    public init(transport: AgentChatTransport? = nil) {
        self.transport = transport ?? CodexAppServerClient.shared
    }

    deinit {
        eventTask?.cancel()
    }

    public func start() {
        guard !hasStarted else { return }
        hasStarted = true
        observeEvents()
        Task { @MainActor [weak self] in
            await self?.connectAndRestore()
        }
    }

    public func stop() {
        eventTask?.cancel()
        eventTask = nil
        hasStarted = false
    }

    public func connectAndRestore() async {
        connectionState = "连接中"
        errorMessage = nil
        do {
            let managerSessionId = try await resolveManagerSessionId()
            try await transport.connect(managerSessionId: managerSessionId)
            if transport is CodexAppServerClient {
                let databaseURL = CodexIslandConfiguration.current.taskDatabaseURL
                managerConversationId = try TaskBoardSyncStore.ensureConversation(
                    managerSessionId: managerSessionId,
                    databaseURL: databaseURL
                )
                managerDatabaseURL = databaseURL
            }
            connectionState = "已连接"
            await restoreHistory()
        } catch {
            connectionState = "连接失败"
            errorMessage = error.localizedDescription
        }
    }

    private func resolveManagerSessionId() async throws -> String {
        let configuration = CodexIslandConfiguration.current
        if let managerSessionId = configuration.managerSessionId?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !managerSessionId.isEmpty {
            return managerSessionId
        }

        // Only the production app-server transport can create the fixed manager
        // project/thread. Other transports must still receive an explicit ID.
        guard let client = transport as? CodexAppServerClient else {
            throw CodexAppServerError.configuration(
                "请设置 CODEXISLAND_MANAGER_SESSION_ID。CodexIsland 不会自动切换到其他会话。"
            )
        }

        let resolution = try await client.ensureManagerSession()
        return resolution.sessionId
    }

    public func restoreHistory() async {
        guard !isLoadingHistory else { return }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        do {
            let history = try await transport.loadHistory()
            messages = history
            persistMessages(history)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func send(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return }

        let userMessage = AgentMessage(role: .user, text: trimmed)
        messages.append(userMessage)
        persistMessage(userMessage)
        isSending = true
        errorMessage = nil
        activityText = "正在发送给管家 Agent…"
        streamingMessageID = nil
        lastEventKey = nil

        do {
            try await transport.sendMessage(trimmed)
            activityText = "管家 Agent 正在处理…"
        } catch {
            // The request outcome is intentionally not retried automatically.
            // The user can decide whether to send the same requirement again.
            isSending = false
            activityText = nil
            errorMessage = error.localizedDescription
        }
    }

    public func cancel() async {
        await transport.cancelCurrentTurn()
        isSending = false
        activityText = "本轮已请求停止"
        if let streamingMessageID,
           let index = messages.firstIndex(where: { $0.id == streamingMessageID }) {
            messages[index].isStreaming = false
        }
        currentTurnId = nil
        self.streamingMessageID = nil
    }

    private func observeEvents() {
        let stream = transport.events()
        eventTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard !Task.isCancelled else { return }
                self?.handle(event)
            }
        }
    }

    private func handle(_ event: AgentChatEvent) {
        let eventKey = [
            event.kind.rawValue,
            event.turnId ?? "",
            event.itemId ?? "",
            event.text ?? ""
        ].joined(separator: "|")
        if eventKey == lastEventKey, event.kind == .messageDelta {
            return
        }
        lastEventKey = eventKey

        if let turnId = event.turnId {
            currentTurnId = turnId
        }

        switch event.kind {
        case .thinkingStarted:
            isSending = true
            activityText = "管家 Agent 正在思考…"
        case .messageStarted:
            isSending = true
            activityText = "管家 Agent 正在回复…"
            beginStreamingMessage()
        case .messageDelta:
            isSending = true
            activityText = "管家 Agent 正在回复…"
            appendDelta(event.text ?? "")
        case .messageCompleted:
            completeStreamingMessage()
            isSending = false
            activityText = nil
            currentTurnId = nil
        case .toolStarted:
            isSending = true
            activityText = "管家正在调用工具…"
        case .toolCompleted:
            activityText = "工具调用完成，正在汇总…"
        case .taskCreated:
            activityText = "已创建任务，正在刷新任务看板…"
        case .taskUpdated:
            activityText = "任务已更新，正在刷新任务看板…"
        case .approvalRequired:
            activityText = "等待你确认一项操作"
        case .sessionStateChanged:
            if let status = event.status, !status.isEmpty {
                activityText = "会话状态：\(status)"
            }
        case .error:
            isSending = false
            activityText = nil
            errorMessage = event.text ?? "管家会话发生未知错误"
            completeStreamingMessage()
        }
    }

    private func beginStreamingMessage() {
        if let streamingMessageID,
           messages.contains(where: { $0.id == streamingMessageID }) {
            return
        }
        let message = AgentMessage(role: .assistant, text: "", isStreaming: true)
        messages.append(message)
        streamingMessageID = message.id
    }

    private func appendDelta(_ delta: String) {
        guard !delta.isEmpty else { return }
        if streamingMessageID == nil {
            beginStreamingMessage()
        }
        guard let id = streamingMessageID,
              let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].text.append(delta)
    }

    private func completeStreamingMessage() {
        guard let id = streamingMessageID,
              let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].isStreaming = false
        persistMessage(messages[index])
        streamingMessageID = nil
    }

    private func persistMessages(_ values: [AgentMessage]) {
        values.forEach(persistMessage)
    }

    private func persistMessage(_ message: AgentMessage) {
        guard let managerConversationId, let managerDatabaseURL else { return }
        do {
            try TaskBoardSyncStore.appendAgentMessage(
                conversationId: managerConversationId,
                message: message,
                databaseURL: managerDatabaseURL
            )
        } catch {
            CodexIslandFileLog.write("agent message index failed: \(error.localizedDescription)")
        }
    }
}

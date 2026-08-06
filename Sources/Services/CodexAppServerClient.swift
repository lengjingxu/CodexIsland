import Foundation
import Combine

@MainActor
public final class CodexAppServerClient: ObservableObject, AgentChatTransport {
    public static let shared = CodexAppServerClient()

    @Published public private(set) var connectionState = "stopped"
    @Published public private(set) var threadSummaries: [CodexThreadSummary] = []
    @Published public private(set) var lastError: String?

    private var connection: CodexAppServerConnection?
    private var sessionReader: CodexSessionReader?
    private var refreshTimer: Timer?
    private var configuration = CodexIslandConfiguration.current
    private var managerResolution: CodexManagerSessionResolution?
    private var managerResumed = false
    private var currentAgentTurnId: String?
    private var eventContinuations: [UUID: AsyncStream<AgentChatEvent>.Continuation] = [:]

    private init() {}

    public func start() {
        guard connection == nil else {
            CodexIslandFileLog.write("client.start skipped, connection already set state=\(connectionState)")
            return
        }
        configuration = CodexIslandConfiguration.current
        connectionState = "connecting"
        lastError = nil
        CodexIslandFileLog.write("client.start begin managerSessionId=\(configuration.managerSessionId ?? "nil")")

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.connectToServer()
                CodexIslandFileLog.write("client.start connected managerSessionId=\(self.configuration.managerSessionId ?? "nil")")
            } catch {
                self.connectionState = "error"
                self.lastError = error.localizedDescription
                CodexIslandFileLog.write("client.start failed: \(error.localizedDescription)")
            }
        }
    }

    public func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        connection?.stop()
        connection = nil
        managerResolution = nil
        managerResumed = false
        connectionState = "stopped"
    }

    public func connect(managerSessionId: String) async throws {
        let trimmed = managerSessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CodexAppServerError.configuration("管家 managerSessionId 不能为空。")
        }
        if let boundSessionId = managerResolution?.sessionId, boundSessionId != trimmed {
            throw CodexAppServerError.configuration(
                "CodexIsland 已绑定管家会话 \(boundSessionId)，不会自动切换到 \(trimmed)。"
            )
        }
        configuration = CodexIslandConfiguration.current
        configuration.managerSessionId = trimmed
        try await connectToServer()
    }

    /// Resolve the fixed manager session: validate a configured ID, or create
    /// one dedicated manager project/thread when none is configured.
    public func ensureManagerSession() async throws -> CodexManagerSessionResolution {
        if let managerResolution {
            return managerResolution
        }
        configuration = CodexIslandConfiguration.current
        try await connectToServer()
        if let managerResolution {
            return managerResolution
        }
        let connection = try requireConnection()
        return try await provisionManagerSession(using: connection)
    }

    private func connectToServer() async throws {
        if connection != nil, connectionState == "connected" {
            connectionState = "connected"
            return
        }

        if connection != nil, connectionState == "connecting" {
            for _ in 0..<100 {
                if connectionState == "connected" { return }
                if connectionState == "error" { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            if connectionState == "connected" { return }
            if connectionState == "error" {
                throw CodexAppServerError.connection(lastError ?? "初始化失败")
            }
            connection?.stop()
            connection = nil
            sessionReader = nil
        }

        connectionState = "connecting"
        let appServerConnection = CodexAppServerConnection(configuration: configuration)
        try appServerConnection.start()
        appServerConnection.addNotificationHandler { [weak self] method, params in
            Task { @MainActor in
                self?.handleNotification(method: method, params: params)
            }
        }
        appServerConnection.setServerRequestHandler { [weak self] id, method, params in
            Task { @MainActor in
                self?.handleServerRequest(id: id, method: method, params: params)
            }
        }

        connection = appServerConnection
        sessionReader = CodexSessionReader(connection: appServerConnection)
        do {
            _ = try await appServerConnection.request(
                method: "initialize",
                params: [
                    "clientInfo": [
                        "name": "CodexIsland",
                        "title": "CodexIsland Agent Workbench",
                        "version": "2.0.0"
                    ],
                    "capabilities": [
                        "experimentalApi": true
                    ]
                ]
            )
        } catch {
            appServerConnection.stop()
            connection = nil
            sessionReader = nil
            connectionState = "error"
            lastError = error.localizedDescription
            throw error
        }
        appServerConnection.notify(method: "initialized")

        do {
            _ = try await provisionManagerSession(using: appServerConnection)
        } catch {
            appServerConnection.stop()
            connection = nil
            sessionReader = nil
            managerResolution = nil
            connectionState = "error"
            lastError = error.localizedDescription
            throw error
        }

        connectionState = "connected"
        fetchThreads()
        startRefreshTimer()
        Task { @MainActor [weak self] in
            await self?.bootstrapTaskBoardFromActiveSessions()
        }
    }

    /// First-open and subsequent refresh: ensure the local task board exists and
    /// import any Codex threads that are not yet represented as tasks.
    private func bootstrapTaskBoardFromActiveSessions() async {
        CodexIslandFileLog.write("task board bootstrap begin")
        do {
            let reader = try requireSessionReader()
            let threads = try await reader.listThreads()
            threadSummaries = threads
            let managerSessionId = configuration.managerSessionId
            let managerProjectPath = configuration.managerProjectPath
            CodexIslandFileLog.write("task board saw threads=\(threads.count)")

            let report = try await Task.detached(priority: .utility) {
                try TaskBoardBootstrapper.ensureDatabase()
                return try TaskBoardBootstrapper.importActiveThreads(
                    threads,
                    managerSessionId: managerSessionId,
                    managerProjectPath: managerProjectPath
                )
            }.value

            TaskStoreReader.shared.refresh()
            CodexIslandFileLog.write(
                "task board ready imported=\(report.importedTasks) reclassified=\(report.reclassifiedTasks) " +
                    "skipped=\(report.skippedSessions) db=\(report.databasePath)"
            )
        } catch {
            CodexIslandFileLog.write("task board bootstrap failed: \(error.localizedDescription)")
            lastError = "任务看板初始化失败：\(error.localizedDescription)"
        }
    }

    private func provisionManagerSession(
        using connection: CodexAppServerConnection
    ) async throws -> CodexManagerSessionResolution {
        if let managerResolution {
            return managerResolution
        }

        let resolution = try await CodexManagerSessionProvisioner(
            connection: connection,
            configuration: configuration
        ).resolve()
        configuration.managerSessionId = resolution.sessionId
        if let projectPath = resolution.projectPath {
            configuration.managerProjectPath = projectPath
        }
        managerResolution = resolution
        // Created threads are already live in this app-server process. Resumed
        // configured threads were loaded during validation.
        managerResumed = true

        if resolution.wasCreated, let projectPath = resolution.projectPath {
            CodexIslandConfiguration.persistManagerSession(
                id: resolution.sessionId,
                projectPath: projectPath
            )
            print(
                "[CodexIsland] 已创建默认管家项目：\(projectPath)；" +
                "CODEXISLAND_MANAGER_SESSION_ID=\(resolution.sessionId)"
            )
            CodexIslandFileLog.write(
                "persisted manager session \(resolution.sessionId) project=\(projectPath)"
            )
        }
        return resolution
    }

    public func fetchThreads() {
        guard let sessionReader else { return }
        Task { @MainActor [weak self] in
            do {
                let threads = try await sessionReader.listThreads()
                self?.threadSummaries = threads
                self?.lastError = nil
            } catch {
                self?.lastError = error.localizedDescription
            }
        }
    }

    public func loadManagerHistory() async throws -> [AgentMessage] {
        let managerId = try requireManagerSessionID()
        let reader = try requireSessionReader()
        let messages = try await reader.resume(threadId: managerId)
        managerResumed = true
        return messages
    }

    public func sendAgentMessage(_ text: String) async throws -> String {
        let connection = try requireConnection()
        let managerId = try requireManagerSessionID()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CodexAppServerError.configuration("不能发送空的管家消息。")
        }

        if !managerResumed {
            _ = try await connection.request(
                method: "thread/resume",
                params: [
                    "threadId": managerId,
                    "persistExtendedHistory": true
                ]
            )
            managerResumed = true
        }

        var params: [String: Any] = [
            "threadId": managerId,
            "input": [
                [
                    "type": "text",
                    "text": text,
                    "text_elements": []
                ]
            ]
        ]
        if let projectPath = configuration.managerProjectPath, !projectPath.isEmpty {
            params["cwd"] = projectPath
        }

        let result = try await connection.request(method: "turn/start", params: params)
        let turn = result["turn"] as? [String: Any]
        let turnId = turn?["id"] as? String ?? UUID().uuidString
        currentAgentTurnId = turnId
        return turnId
    }

    public func interruptAgentTurn(turnId: String) async throws {
        let connection = try requireConnection()
        let managerId = try requireManagerSessionID()
        _ = try await connection.request(
            method: "turn/interrupt",
            params: ["threadId": managerId, "turnId": turnId]
        )
        if currentAgentTurnId == turnId {
            currentAgentTurnId = nil
        }
    }

    public func loadHistory() async throws -> [AgentMessage] {
        try await loadManagerHistory()
    }

    public func sendMessage(_ text: String) async throws {
        _ = try await sendAgentMessage(text)
    }

    public func cancelCurrentTurn() async {
        guard let turnId = currentAgentTurnId else { return }
        try? await interruptAgentTurn(turnId: turnId)
    }

    public func events() -> AsyncStream<AgentChatEvent> {
        AsyncStream { continuation in
            let id = UUID()
            eventContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    self?.eventContinuations.removeValue(forKey: id)
                }
            }
        }
    }

    public func disconnect() {
        stop()
    }

    private func requireConnection() throws -> CodexAppServerConnection {
        guard let connection else { throw CodexAppServerError.notRunning }
        return connection
    }

    private func requireSessionReader() throws -> CodexSessionReader {
        guard let sessionReader else { throw CodexAppServerError.notRunning }
        return sessionReader
    }

    private func requireManagerSessionID() throws -> String {
        guard let sessionId = normalized(configuration.managerSessionId) else {
            throw CodexAppServerError.configuration(
                "尚未绑定管家 managerSessionId。请设置 CODEXISLAND_MANAGER_SESSION_ID，" +
                "或重新启动 CodexIsland 让它创建默认管家会话。"
            )
        }
        return sessionId
    }

    private func startRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.fetchThreads()
            }
        }
    }

    private func handleNotification(method: String, params: [String: Any]) {
        let threadId = string(params, keys: ["threadId", "thread_id"])
        let turnId = string(params, keys: ["turnId", "turn_id"])
        let itemId = string(params, keys: ["itemId", "item_id"])

        // AgentChatTransport is exclusively bound to the configured manager
        // conversation. Notifications from task sessions must not appear as
        // manager messages, voice turns, or TalkHead events.
        if let managerSessionId = configuration.managerSessionId,
           let threadId,
           !threadId.isEmpty,
           threadId != managerSessionId {
            return
        }

        let event: CodexAgentEvent?
        switch method {
        case "item/agentMessage/delta":
            event = CodexAgentEvent(
                kind: .messageDelta,
                threadId: threadId,
                turnId: turnId,
                itemId: itemId,
                text: string(params, keys: ["delta", "text"]),
                status: "streaming"
            )
        case "turn/started":
            event = CodexAgentEvent(
                kind: .thinkingStarted,
                threadId: threadId,
                turnId: turnId,
                status: "thinking"
            )
        case "turn/completed":
            event = CodexAgentEvent(
                kind: .messageCompleted,
                threadId: threadId,
                turnId: turnId,
                status: string(params, keys: ["status", "turnStatus"]) ?? "completed"
            )
        case "item/started":
            let itemType = string(params, keys: ["type", "itemType", "item_type"])
            event = CodexAgentEvent(
                kind: itemType == "agentMessage" ? .messageStarted : .toolStarted,
                threadId: threadId,
                turnId: turnId,
                itemId: itemId,
                status: "started",
                payload: stringDictionary(params)
            )
        case "item/completed":
            let itemType = string(params, keys: ["type", "itemType", "item_type"])
            event = CodexAgentEvent(
                kind: itemType == "agentMessage" ? .messageCompleted : .toolCompleted,
                threadId: threadId,
                turnId: turnId,
                itemId: itemId,
                status: "completed",
                payload: stringDictionary(params)
            )
        case "thread/started", "thread/status/changed", "turn/plan/updated":
            event = CodexAgentEvent(
                kind: .sessionStateChanged,
                threadId: threadId,
                turnId: turnId,
                status: string(params, keys: ["status", "type"]),
                payload: stringDictionary(params)
            )
        case "error":
            event = CodexAgentEvent(
                kind: .error,
                threadId: threadId,
                turnId: turnId,
                text: string(params, keys: ["message", "error"]),
                status: "error"
            )
        default:
            event = nil
        }

        if let event {
            emit(event)
            NotificationCenter.default.post(name: .codexAgentEvent, object: event)
        }
    }

    private func handleServerRequest(id: Any, method: String, params: [String: Any]) {
        guard let connection else { return }
        if method.contains("requestApproval") || method.contains("requestUserInput") {
            let requestID = String(describing: id)
            let toolName = string(params, keys: ["toolName", "tool_name", "command"]) ?? method
            let summary = string(params, keys: ["reason", "command", "prompt"]) ?? "Codex 请求继续执行"
            let approval = PendingApproval(
                requestId: requestID,
                sessionId: string(params, keys: ["threadId", "thread_id"]) ?? "manager",
                agent: "Codex 管家",
                toolName: toolName,
                riskLevel: string(params, keys: ["riskLevel", "risk_level"]) ?? "medium",
                toolArgsSummary: summary
            ) { [weak self] approved in
                self?.connection?.respond(
                    to: id,
                    result: ["decision": approved ? "accept" : "decline"]
                )
            }
            let event = CodexAgentEvent(
                kind: .approvalRequired,
                threadId: string(params, keys: ["threadId", "thread_id"]),
                text: method,
                status: "waiting"
            )
            emit(event)
            NotificationCenter.default.post(
                name: .codexAgentEvent,
                object: event
            )
            SessionStateStore.shared.setPendingApproval(approval)
            return
        }
        connection.respond(to: id, error: ["code": -32601, "message": "Unsupported server request: \(method)"])
    }

    private func emit(_ event: AgentChatEvent) {
        eventContinuations.values.forEach { $0.yield(event) }
    }

    private static func parseThreadSummaries(_ result: [String: Any]) -> [CodexThreadSummary] {
        let data = result["data"] as? [[String: Any]] ?? []
        return data.compactMap { item in
            guard let id = string(item, keys: ["id"]) else { return nil }
            let preview = string(item, keys: ["preview", "name"]) ?? "Codex 会话"
            let name = string(item, keys: ["name"])
            let cwd = string(item, keys: ["cwd", "workspace"]) ?? ""
            let status = (item["status"] as? [String: Any])?["type"] as? String ?? "unknown"
            let timestamp = number(item, keys: ["updatedAt", "updated_at"]) ?? Date().timeIntervalSince1970
            let date = Date(timeIntervalSince1970: timestamp > 100_000_000_000 ? timestamp / 1000 : timestamp)
            return CodexThreadSummary(id: id, preview: preview, name: name, cwd: cwd, status: status, updatedAt: date)
        }
    }

    private static func parseAgentMessages(from result: [String: Any]) -> [AgentMessage] {
        let thread = (result["thread"] as? [String: Any]) ?? result
        let turns = thread["turns"] as? [[String: Any]] ?? []
        var messages: [AgentMessage] = []
        for turn in turns {
            let items = turn["items"] as? [[String: Any]] ?? []
            for item in items {
                let type = string(item, keys: ["type"])
                let text = string(item, keys: ["text", "message", "content"]) ?? ""
                guard !text.isEmpty else { continue }
                let role: AgentMessage.Role = type == "userMessage" ? .user : .assistant
                messages.append(AgentMessage(role: role, text: text))
            }
        }
        return messages
    }

    private func string(_ value: [String: Any], keys: [String]) -> String? {
        Self.string(value, keys: keys)
    }

    private static func string(_ value: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let string = value[key] as? String { return string }
            if let number = value[key] as? NSNumber { return number.stringValue }
        }
        return nil
    }

    private static func number(_ value: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            if let number = value[key] as? NSNumber { return number.doubleValue }
        }
        return nil
    }

    private func stringDictionary(_ value: [String: Any]) -> [String: String] {
        value.reduce(into: [String: String]()) { result, pair in
            if let string = pair.value as? String { result[pair.key] = string }
            else if let number = pair.value as? NSNumber { result[pair.key] = number.stringValue }
        }
    }

    private func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

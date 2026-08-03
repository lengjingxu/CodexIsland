import Foundation
import Network
import AppKit

public final class LocalIPCServer {
    public static let shared = LocalIPCServer()

    private var listener: NWListener?
    private let port: NWEndpoint.Port = 4711

    private init() {}

    public func start() {
        do {
            listener = try NWListener(using: .tcp, on: port)
            listener?.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            listener?.start(queue: .main)
            print("LocalIPCServer 监听于 http://127.0.0.1:4711")
        } catch {
            print("启动 LocalIPCServer 失败:", error)
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let data = data, !data.isEmpty, error == nil else { return }
            self?.processHTTPData(data, connection: connection)
        }
    }

    private func processHTTPData(_ data: Data, connection: NWConnection) {
        guard let requestString = String(data: data, encoding: .utf8) else {
            sendHTTPResponse(connection: connection, statusCode: 400, json: ["error": "无效的字符编码"])
            return
        }

        let lines = requestString.components(separatedBy: "\r\n")
        guard let firstLine = lines.first else {
            sendHTTPResponse(connection: connection, statusCode: 400, json: ["error": "无效的 HTTP 请求"])
            return
        }

        let methodAndPath = firstLine.components(separatedBy: " ")
        let method = methodAndPath.count > 0 ? methodAndPath[0] : "GET"
        let path = methodAndPath.count > 1 ? methodAndPath[1] : "/"

        let parts = requestString.components(separatedBy: "\r\n\r\n")
        let bodyData = parts.count >= 2 ? parts.last?.data(using: .utf8) : nil
        let json = (bodyData != nil ? try? JSONSerialization.jsonObject(with: bodyData!) as? [String: Any] : nil) ?? [:]

        // GET /v1/tasks - 获取当前 Codex 活跃任务列表
        if method == "GET" && (path == "/v1/tasks" || path == "/tasks") {
            Task { @MainActor in
                let tasks = SessionStateStore.shared.activeTasks.map { task -> [String: Any] in
                    return [
                        "id": task.sessionId,
                        "agent": task.agent,
                        "title": task.taskName,
                        "current_step": task.currentStep,
                        "status": task.status,
                        "workspace": task.workspaceName,
                        "is_plan_mode": task.isPlanMode,
                        "timestamp": task.timestamp.timeIntervalSince1970
                    ]
                }
                self.sendHTTPResponse(connection: connection, statusCode: 200, json: ["tasks": tasks])
            }
            return
        }

        // DELETE /v1/tasks/:id - 移除/完成特定任务
        if method == "DELETE" && path.hasPrefix("/v1/tasks/") {
            let taskId = String(path.dropFirst("/v1/tasks/".count))
            Task { @MainActor in
                SessionStateStore.shared.removeTask(sessionId: taskId)
                self.sendHTTPResponse(connection: connection, statusCode: 200, json: ["status": "ok", "removed": taskId])
            }
            return
        }

        // POST /v1/tasks 或 POST /event - 处理来自 Codex App Server 或 Hook 的任务上报/授权请求
        if method == "POST" && (path == "/event" || path == "/v1/tasks" || path == "/tasks") {
            let eventType = json["event_type"] as? String ?? json["type"] as? String ?? "progress"
            let sessionId = json["session_id"] as? String ?? json["id"] as? String ?? "sess-codex"
            let agent = json["agent"] as? String ?? "Codex App"
            let workspace = json["workspace"] as? String ?? json["cwd"] as? String ?? "opencraft"
            let folderName = URL(fileURLWithPath: workspace).lastPathComponent

            if eventType == "pretooluse" || eventType == "permissionrequest" {
                // 播放 macOS 极简系统提示音提醒
                NSSound(named: "Glass")?.play()

                let toolName = json["tool_name"] as? String ?? "exec_command"
                let riskLevel = json["risk_level"] as? String ?? "medium"
                let toolArgs = json["tool_args"] as? [String: Any] ?? [:]
                let summary = toolArgs["cmd"] as? String ?? toolArgs["path"] as? String ?? toolName

                let reqId = UUID().uuidString

                Task { @MainActor in
                    let approval = PendingApproval(
                        requestId: reqId,
                        sessionId: sessionId,
                        agent: agent,
                        toolName: toolName,
                        riskLevel: riskLevel,
                        toolArgsSummary: summary
                    ) { approved in
                        let res: [String: Any] = approved
                            ? ["action": "allow", "reason": "已从灵动岛确认授权"]
                            : ["action": "deny", "reason": "已从灵动岛拒绝授权"]
                        self.sendHTTPResponse(connection: connection, statusCode: 200, json: res)
                    }

                    SessionStateStore.shared.setPendingApproval(approval)
                    WindowManager.shared.repositionWindow(isExpanded: true)
                }
            } else {
                let step = json["current_step"] as? String ?? json["step"] as? String ?? "正在处理中"
                let status = json["status"] as? String ?? "thinking"
                let taskName = json["task_name"] as? String ?? json["title"] as? String ?? "Codex 任务"
                let isPlanMode = step.lowercased().contains("plan") || taskName.lowercased().contains("plan")

                Task { @MainActor in
                    let taskState = TaskProgressState(
                        sessionId: sessionId,
                        agent: agent,
                        taskName: taskName,
                        currentStep: step,
                        status: status,
                        previewMessage: step,
                        workspaceName: folderName,
                        isPlanMode: isPlanMode,
                        timestamp: Date()
                    )
                    SessionStateStore.shared.updateTaskProgress(taskState)
                }

                sendHTTPResponse(connection: connection, statusCode: 200, json: ["status": "ok"])
            }
            return
        }

        sendHTTPResponse(connection: connection, statusCode: 404, json: ["error": "未找到请求的接口"])
    }

    private func sendHTTPResponse(connection: NWConnection, statusCode: Int, json: [String: Any]) {
        let jsonData = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        let headers = [
            "HTTP/1.1 \(statusCode) OK",
            "Content-Type: application/json",
            "Content-Length: \(jsonData.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")

        var responseData = headers.data(using: .utf8) ?? Data()
        responseData.append(jsonData)

        connection.send(content: responseData, completion: .contentProcessed({ _ in
            connection.cancel()
        }))
    }
}

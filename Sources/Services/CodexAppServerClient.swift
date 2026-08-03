import Foundation

public final class CodexAppServerClient {
    public static let shared = CodexAppServerClient()

    private var process: Process?
    private var inputPipe: Pipe?
    private var outputPipe: Pipe?
    private var timer: Timer?
    private var reqIdCounter: Int = 100

    private init() {}

    public func start() {
        if process?.isRunning == true {
            print("[CodexAppServerClient] codex app-server 已在运行中 (PID: \(process?.processIdentifier ?? 0))")
            return
        }

        stop()
        startAppServerProcess()

        timer?.invalidate()
        fetchThreads()
        timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.fetchThreads()
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil

        outputPipe?.fileHandleForReading.readabilityHandler = nil
        inputPipe = nil
        outputPipe = nil

        if let p = process, p.isRunning {
            p.terminate()
            p.waitUntilExit()
        }
        process = nil
    }

    private func startAppServerProcess() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/Users/leng/.hermes/node/bin/codex")
        p.arguments = ["app-server"]

        let inPipe = Pipe()
        let outPipe = Pipe()

        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = Pipe()

        self.inputPipe = inPipe
        self.outputPipe = outPipe
        self.process = p

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let str = String(data: data, encoding: .utf8) else { return }
            self?.handleJSONRPCResponses(str)
        }

        p.terminationHandler = { [weak self] proc in
            print("[CodexAppServerClient] app-server 进程终止 (Exit code: \(proc.terminationStatus))")
            self?.process = nil
        }

        do {
            try p.run()
            print("[CodexAppServerClient] 已启动 single app-server 进程 (PID: \(p.processIdentifier))")
            sendInitialize()
        } catch {
            print("启动 codex app-server 进程失败:", error)
        }
    }

    private func sendInitialize() {
        sendRequest(method: "initialize", params: [
            "clientInfo": [
                "name": "CodexIsland",
                "title": "Codex Island Dynamic Notch",
                "version": "1.0.0"
            ]
        ], id: 1)
    }

    public func fetchThreads() {
        guard process?.isRunning == true else { return }
        reqIdCounter += 1
        sendRequest(method: "thread/list", params: ["archived": false], id: reqIdCounter)
    }

    private func sendRequest(method: String, params: [String: Any], id: Int) {
        guard let inPipe = inputPipe else { return }
        let dict: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params
        ]
        if let jsonData = try? JSONSerialization.data(withJSONObject: dict),
           var jsonStr = String(data: jsonData, encoding: .utf8) {
            jsonStr += "\n"
            if let data = jsonStr.data(using: .utf8) {
                try? inPipe.fileHandleForWriting.write(contentsOf: data)
            }
        }
    }

    private func handleJSONRPCResponses(_ raw: String) {
        let lines = raw.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            if let result = json["result"] as? [String: Any],
               let threadsData = result["data"] as? [[String: Any]] {
                parseAndPublishThreads(threadsData)
            }
        }
    }

    private func parseAndPublishThreads(_ threadsData: [[String: Any]]) {
        var tasks: [TaskProgressState] = []
        let now = Date()

        for item in threadsData {
            let id = item["id"] as? String ?? UUID().uuidString
            let title = item["name"] as? String ?? item["preview"] as? String ?? "Codex 任务"
            let cwdPath = item["cwd"] as? String ?? item["workspace"] as? String ?? ""
            let folderName = cwdPath.isEmpty ? "opencraft" : (URL(fileURLWithPath: cwdPath).lastPathComponent)

            let updatedAtTs = item["updatedAt"] as? Double ?? (now.timeIntervalSince1970)
            let updatedDate = Date(timeIntervalSince1970: updatedAtTs / (updatedAtTs > 1e11 ? 1000.0 : 1.0))

            if now.timeIntervalSince(updatedDate) < 1800 {
                let statusDict = item["status"] as? [String: Any] ?? [:]
                let statusType = statusDict["type"] as? String ?? "executing"
                let isPlan = title.lowercased().contains("plan") || statusType.lowercased().contains("plan")

                let task = TaskProgressState(
                    sessionId: id,
                    agent: "codex app-server",
                    taskName: title.components(separatedBy: "\n").first ?? title,
                    currentStep: isPlan ? "规划中 (PLAN)" : "运行中 (\(statusType))",
                    status: statusType == "notLoaded" ? "executing" : statusType,
                    previewMessage: title,
                    workspaceName: folderName,
                    isPlanMode: isPlan,
                    timestamp: updatedDate
                )
                tasks.append(task)
            }
        }

        Task { @MainActor in
            for t in tasks {
                SessionStateStore.shared.updateTaskProgress(t)
            }
        }
    }
}

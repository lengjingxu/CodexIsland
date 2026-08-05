import Foundation


enum CodexIslandFileLog {
    static func write(_ message: String) {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CodexIsland", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("runtime.log")
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}

public final class CodexAppServerConnection: NSObject, @unchecked Sendable {
    public typealias NotificationHandler = (_ method: String, _ params: [String: Any]) -> Void
    public typealias ServerRequestHandler = (_ id: Any, _ method: String, _ params: [String: Any]) -> Void

    private let configuration: CodexIslandConfiguration
    private let queue = DispatchQueue(label: "com.opencraft.codexisland.app-server", qos: .userInitiated)
    private var process: Process?
    private var inputPipe: Pipe?
    private var outputPipe: Pipe?
    private var errorPipe: Pipe?
    private var decoder = CodexNDJSONDecoder()
    private var nextRequestId = 1
    private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var pendingTimeouts: [Int: DispatchWorkItem] = [:]
    private var notificationHandlers: [NotificationHandler] = []
    private var serverRequestHandler: ServerRequestHandler?
    private var isStopping = false

    public init(configuration: CodexIslandConfiguration = .current) {
        self.configuration = configuration
    }

    public var isRunning: Bool {
        process?.isRunning == true
    }

    public func start() throws {
        guard !isRunning else { return }
        guard let executableURL = configuration.resolvedExecutableURL else {
            CodexIslandFileLog.write("app-server executable not found")
            throw CodexAppServerError.executableNotFound
        }
        CodexIslandFileLog.write("starting app-server executable=\(executableURL.path)")

        let process = Process()
        process.executableURL = executableURL
        process.arguments = ["app-server", "--listen", "stdio://"]
        let input = Pipe()
        let output = Pipe()
        let error = Pipe()
        decoder = CodexNDJSONDecoder()
        nextRequestId = 1
        process.standardInput = input
        process.standardOutput = output
        process.standardError = error

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.queue.async { [weak self] in
                self?.consume(data: data)
            }
        }
        // Drain stderr so large app-server logs cannot fill the pipe and block RPC.
        error.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }
        process.terminationHandler = { [weak self] process in
            self?.queue.async { [weak self] in
                self?.finishPending(with: CodexAppServerError.connection("进程已退出，code=\(process.terminationStatus)"))
            }
        }

        do {
            try process.run()
            CodexIslandFileLog.write("app-server process started pid=\(process.processIdentifier)")
        } catch {
            CodexIslandFileLog.write("app-server process failed to start: \(error)")
            throw error
        }
        self.process = process
        self.inputPipe = input
        self.outputPipe = output
        self.errorPipe = error
    }

    public func stop() {
        queue.sync {
            isStopping = true
            outputPipe?.fileHandleForReading.readabilityHandler = nil
            errorPipe?.fileHandleForReading.readabilityHandler = nil
            inputPipe = nil
            outputPipe = nil
            errorPipe = nil
            if let process, process.isRunning {
                process.terminate()
            }
            process = nil
            finishPending(with: CodexAppServerError.connection("连接已关闭"))
            isStopping = false
        }
    }

    public func addNotificationHandler(_ handler: @escaping NotificationHandler) {
        queue.async {
            self.notificationHandlers.append(handler)
        }
    }

    public func setServerRequestHandler(_ handler: ServerRequestHandler?) {
        queue.async {
            self.serverRequestHandler = handler
        }
    }

    public func request(
        method: String,
        params: [String: Any],
        timeout interval: TimeInterval = 30
    ) async throws -> [String: Any] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: CodexAppServerError.connection("连接对象已释放"))
                    return
                }
                guard self.process?.isRunning == true, !self.isStopping else {
                    continuation.resume(throwing: CodexAppServerError.notRunning)
                    return
                }

                let requestId = self.nextRequestId
                self.nextRequestId += 1
                self.pending[requestId] = continuation
                let timeoutWorkItem = DispatchWorkItem { [weak self] in
                    guard let self,
                          let pendingContinuation = self.pending.removeValue(forKey: requestId) else {
                        return
                    }
                    self.pendingTimeouts.removeValue(forKey: requestId)
                    pendingContinuation.resume(throwing: CodexAppServerError.requestTimedOut(method))
                }
                self.pendingTimeouts[requestId] = timeoutWorkItem
                self.queue.asyncAfter(deadline: .now() + interval, execute: timeoutWorkItem)
                do {
                    try self.write(json: [
                        "jsonrpc": "2.0",
                        "id": requestId,
                        "method": method,
                        "params": params
                    ])
                } catch {
                    self.pending.removeValue(forKey: requestId)
                    self.pendingTimeouts.removeValue(forKey: requestId)?.cancel()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func notify(method: String, params: [String: Any] = [:]) {
        queue.async { [weak self] in
            guard let self else { return }
            try? self.write(json: [
                "jsonrpc": "2.0",
                "method": method,
                "params": params
            ])
        }
    }

    public func respond(to requestId: Any, result: [String: Any]) {
        queue.async { [weak self] in
            guard let self else { return }
            try? self.write(json: ["jsonrpc": "2.0", "id": requestId, "result": result])
        }
    }

    public func respond(to requestId: Any, error: [String: Any]) {
        queue.async { [weak self] in
            guard let self else { return }
            try? self.write(json: ["jsonrpc": "2.0", "id": requestId, "error": error])
        }
    }

    private func write(json: [String: Any]) throws {
        guard let inputPipe else { throw CodexAppServerError.notRunning }
        let data = try JSONSerialization.data(withJSONObject: json)
        var line = data
        line.append(0x0A)
        try inputPipe.fileHandleForWriting.write(contentsOf: line)
    }

    private func consume(data: Data) {
        decoder.append(data).forEach(handle)
    }

    private func handle(_ message: [String: Any]) {

        let responseID: Int?
        if let id = message["id"] as? Int {
            responseID = id
        } else if let number = message["id"] as? NSNumber {
            responseID = number.intValue
        } else {
            responseID = nil
        }

        if let id = responseID, pending[id] != nil {
            guard let continuation = pending.removeValue(forKey: id) else { return }
            pendingTimeouts.removeValue(forKey: id)?.cancel()
            if let error = message["error"] as? [String: Any] {
                let code = error["code"] as? Int ?? -1
                let text = error["message"] as? String ?? "未知错误"
                continuation.resume(throwing: CodexAppServerError.rpc(code: code, message: text))
            } else if let result = message["result"] as? [String: Any] {
                continuation.resume(returning: result)
            } else {
                continuation.resume(throwing: CodexAppServerError.invalidResponse)
            }
            return
        }

        if let method = message["method"] as? String {
            let params = message["params"] as? [String: Any] ?? [:]
            let id = message["id"]
            if let id {
                serverRequestHandler?(id, method, params)
            } else {
                let handlers = notificationHandlers
                DispatchQueue.main.async {
                    handlers.forEach { $0(method, params) }
                }
            }
        }
    }

    private func finishPending(with error: Error) {
        let continuations = pending.values
        pending.removeAll()
        pendingTimeouts.values.forEach { $0.cancel() }
        pendingTimeouts.removeAll()
        continuations.forEach { $0.resume(throwing: error) }
    }
}

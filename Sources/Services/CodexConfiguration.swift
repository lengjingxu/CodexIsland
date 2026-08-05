import Foundation

public struct CodexIslandConfiguration: Codable, Equatable {
    public static let managerSessionDefaultsKey = "codex.managerSessionId"
    public static let managerProjectDefaultsKey = "codex.managerProjectPath"

    public var codexExecutablePath: String?
    public var managerSessionId: String?
    public var managerProjectPath: String?
    public var taskDatabasePath: String?

    public init(
        codexExecutablePath: String? = nil,
        managerSessionId: String? = nil,
        managerProjectPath: String? = nil,
        taskDatabasePath: String? = nil
    ) {
        self.codexExecutablePath = codexExecutablePath
        self.managerSessionId = managerSessionId
        self.managerProjectPath = managerProjectPath
        self.taskDatabasePath = taskDatabasePath
    }

    public static var current: CodexIslandConfiguration {
        var configuration = CodexIslandConfiguration()
        let defaults = UserDefaults.standard

        configuration.codexExecutablePath = nonEmptyEnvironmentValue("CODEX_EXECUTABLE")
            ?? defaults.string(forKey: "codex.executablePath")
        configuration.managerSessionId = nonEmptyEnvironmentValue("CODEXISLAND_MANAGER_SESSION_ID")
            ?? defaults.string(forKey: managerSessionDefaultsKey)
        configuration.managerProjectPath = nonEmptyEnvironmentValue("CODEXISLAND_MANAGER_PROJECT")
            ?? defaults.string(forKey: managerProjectDefaultsKey)
        configuration.taskDatabasePath = nonEmptyEnvironmentValue("CODEXISLAND_TASK_DB")
            ?? defaults.string(forKey: "codex.taskDatabasePath")
        return configuration
    }

    /// The manager project is a real Codex project in the sense that it is a
    /// dedicated working directory passed to `thread/start`. It is kept out
    /// of the user's code repositories by default.
    public static var defaultManagerProjectURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CodexIsland/ManagerProject")
    }

    public var resolvedManagerProjectURL: URL {
        if let managerProjectPath, !managerProjectPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: NSString(string: managerProjectPath).expandingTildeInPath)
        }
        return Self.defaultManagerProjectURL
    }

    public static func persistManagerSession(id: String, projectPath: String) {
        let defaults = UserDefaults.standard
        defaults.set(id, forKey: managerSessionDefaultsKey)
        defaults.set(projectPath, forKey: managerProjectDefaultsKey)
        defaults.synchronize()
    }

    private static func nonEmptyEnvironmentValue(_ key: String) -> String? {
        guard let value = ProcessInfo.processInfo.environment[key] else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public var resolvedExecutableURL: URL? {
        if let configured = codexExecutablePath, !configured.isEmpty {
            let url = URL(fileURLWithPath: NSString(string: configured).expandingTildeInPath)
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return url
            }
        }

        let candidates = [
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "/usr/bin/codex"
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return URL(fileURLWithPath: candidate)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        process.arguments = ["codex"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            if let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !path.isEmpty,
               FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        } catch {
            return nil
        }
        return nil
    }

    public var taskDatabaseURL: URL {
        if let configured = taskDatabasePath, !configured.isEmpty {
            return URL(fileURLWithPath: NSString(string: configured).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CodexIsland/tasks.sqlite3")
    }
}

public enum CodexAppServerError: LocalizedError {
    case executableNotFound
    case notRunning
    case invalidResponse
    case requestTimedOut(String)
    case rpc(code: Int, message: String)
    case configuration(String)
    case connection(String)

    public var errorDescription: String? {
        switch self {
        case .executableNotFound:
            return "找不到 codex 可执行文件，请在设置中配置路径。"
        case .notRunning:
            return "Codex App Server 当前未运行。"
        case .invalidResponse:
            return "Codex App Server 返回了无法解析的响应。"
        case let .requestTimedOut(method):
            return "Codex App Server 请求超时: \(method)"
        case let .rpc(code, message):
            return "Codex App Server RPC 错误 (\(code)): \(message)"
        case let .configuration(message):
            return message
        case let .connection(message):
            return "Codex App Server 连接失败: \(message)"
        }
    }
}

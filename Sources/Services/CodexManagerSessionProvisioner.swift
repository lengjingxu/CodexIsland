import Foundation

public struct CodexManagerSessionResolution: Equatable, Sendable {
    public enum Source: String, Sendable {
        case configured
        case created
    }

    public let sessionId: String
    public let projectPath: String?
    public let source: Source

    public var wasCreated: Bool {
        source == .created
    }

    public init(sessionId: String, projectPath: String?, source: Source) {
        self.sessionId = sessionId
        self.projectPath = projectPath
        self.source = source
    }
}

/// Creates the one Codex project/thread reserved for the CodexIsland manager.
///
/// A configured `CODEXISLAND_MANAGER_SESSION_ID` is always authoritative. When
/// it is present, this type only validates and resumes that exact thread; it
/// never searches for a replacement. When it is absent, it creates one thread
/// in the dedicated manager project and returns the new ID for persistence.
public final class CodexManagerSessionProvisioner {
    private let connection: CodexAppServerConnection
    private let configuration: CodexIslandConfiguration

    public init(
        connection: CodexAppServerConnection,
        configuration: CodexIslandConfiguration
    ) {
        self.connection = connection
        self.configuration = configuration
    }

    public func resolve() async throws -> CodexManagerSessionResolution {
        if let configuredSessionId = normalized(configuration.managerSessionId) {
            return try await validateConfiguredSession(configuredSessionId)
        }

        let projectURL = try CodexManagerProjectBootstrap.prepare(
            at: configuration.resolvedManagerProjectURL
        )
        let result = try await connection.request(
            method: "thread/start",
            params: [
                "cwd": projectURL.path,
                "serviceName": "codexisland_manager"
            ]
        )

        guard let thread = result["thread"] as? [String: Any],
              let sessionId = normalized(Self.string(thread, keys: ["id"])) else {
            throw CodexAppServerError.invalidResponse
        }

        return CodexManagerSessionResolution(
            sessionId: sessionId,
            projectPath: projectURL.path,
            source: .created
        )
    }

    private func validateConfiguredSession(
        _ sessionId: String
    ) async throws -> CodexManagerSessionResolution {
        let result = try await connection.request(
            method: "thread/read",
            params: [
                "threadId": sessionId,
                "includeTurns": false
            ]
        )

        guard let thread = result["thread"] as? [String: Any],
              let returnedId = normalized(Self.string(thread, keys: ["id"])),
              returnedId == sessionId else {
            throw CodexAppServerError.configuration(
                "配置的 CODEXISLAND_MANAGER_SESSION_ID 不存在或不是有效的 Codex 会话：\(sessionId)"
            )
        }

        let configuredProjectPath = normalized(configuration.managerProjectPath)
        let threadProjectPath = normalized(Self.string(thread, keys: ["cwd", "workspace"]))
        return CodexManagerSessionResolution(
            sessionId: sessionId,
            projectPath: configuredProjectPath ?? threadProjectPath,
            source: .configured
        )
    }

    private func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func string(_ value: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let string = value[key] as? String { return string }
            if let number = value[key] as? NSNumber { return number.stringValue }
        }
        return nil
    }
}

/// Prepares the default manager project without overwriting user edits.
public enum CodexManagerProjectBootstrap {
    public static let instructionsFileName = "AGENTS.md"

    @discardableResult
    public static func prepare(at projectURL: URL) throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: projectURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let instructionsURL = projectURL.appendingPathComponent(instructionsFileName)
        if !fileManager.fileExists(atPath: instructionsURL.path) {
            try Data(instructions().utf8).write(to: instructionsURL, options: [.atomic])
            try fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: instructionsURL.path
            )
        }

        return projectURL
    }

    private static func instructions() -> String {
        """
        # CodexIsland 管家 Agent 专用项目

        本目录只承载 CodexIsland 的长期管家 Agent 会话，不是任何用户项目的代码工作区。

        ## 固定边界

        - 通过 CodexIsland 与用户对话；不要把任务内 Codex 会话当作管家会话。
        - 一个长期 Task 可以关联多个 TaskSession；Task ID 与 Codex Thread ID 必须分开。
        - 任务内代码修改、测试、审查、部署和验证由对应的原生 Codex 会话执行。
        - 不要自动切换到其他管家会话；当前 thread ID 由 CODEXISLAND_MANAGER_SESSION_ID
          或 CodexIsland 的本机配置固定管理。

        ## 管家职责

        收集需求、识别项目、搜索历史任务、创建和更新任务、关联 Codex 会话、记录证据、
        监控状态并用事实汇报结果。缺少验收证据时必须保持 verifying、partial、blocked
        或 unknown，不得直接报告 completed。

        ## 凭据规则

        不读取、复制或写入 API Key、Token、密码和其他完整凭据。不要把敏感凭据写入任务库、
        Codex 会话、日志或本目录。
        """
    }
}

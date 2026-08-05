import Foundation

public struct CodexThreadSummary: Identifiable, Codable, Equatable {
    public let id: String
    public let preview: String
    public let name: String?
    public let cwd: String
    public let status: String
    public let updatedAt: Date
    public let deepLink: URL?

    public init(
        id: String,
        preview: String,
        name: String? = nil,
        cwd: String = "",
        status: String = "unknown",
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.preview = preview
        self.name = name
        self.cwd = cwd
        self.status = status
        self.updatedAt = updatedAt
        self.deepLink = URL(string: "codex://threads/\(id)")
    }

    public var displayName: String {
        let value = (name ?? preview).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "Codex 会话" : value.components(separatedBy: "\n").first ?? value
    }

    public var workspaceName: String {
        guard !cwd.isEmpty else { return "未知项目" }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }
}

public struct AgentMessage: Identifiable, Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
        case system
        case tool
    }

    public let id: String
    public let role: Role
    public var text: String
    public var isStreaming: Bool
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        role: Role,
        text: String,
        isStreaming: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.isStreaming = isStreaming
        self.createdAt = createdAt
    }
}

public struct CodexAgentEvent: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case messageStarted
        case messageDelta
        case messageCompleted
        case thinkingStarted
        case toolStarted
        case toolCompleted
        case taskCreated
        case taskUpdated
        case approvalRequired
        case sessionStateChanged
        case error
    }

    public let kind: Kind
    public let threadId: String?
    public let turnId: String?
    public let itemId: String?
    public let text: String?
    public let status: String?
    public let payload: [String: String]

    public init(
        kind: Kind,
        threadId: String? = nil,
        turnId: String? = nil,
        itemId: String? = nil,
        text: String? = nil,
        status: String? = nil,
        payload: [String: String] = [:]
    ) {
        self.kind = kind
        self.threadId = threadId
        self.turnId = turnId
        self.itemId = itemId
        self.text = text
        self.status = status
        self.payload = payload
    }

    public static func == (lhs: CodexAgentEvent, rhs: CodexAgentEvent) -> Bool {
        lhs.kind == rhs.kind &&
        lhs.threadId == rhs.threadId &&
        lhs.turnId == rhs.turnId &&
        lhs.itemId == rhs.itemId &&
        lhs.text == rhs.text &&
        lhs.status == rhs.status
    }
}

/// The stable event name exposed to the workbench and future TalkHead UI.
/// Keep the protocol independent from the Codex App Server wire format.
public typealias AgentChatEvent = CodexAgentEvent

@MainActor
public protocol AgentChatTransport: AnyObject {
    func connect(managerSessionId: String) async throws
    func loadHistory() async throws -> [AgentMessage]
    func sendMessage(_ text: String) async throws
    func cancelCurrentTurn() async
    func events() -> AsyncStream<AgentChatEvent>
    func disconnect()
}

public extension Notification.Name {
    static let codexAgentEvent = Notification.Name("CodexIsland.codexAgentEvent")
}

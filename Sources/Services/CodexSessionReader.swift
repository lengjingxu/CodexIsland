import Foundation

/// Read-only projection of Codex threads. This type deliberately has no
/// message-sending API so task sessions cannot accidentally become agent chat.
public final class CodexSessionReader {
    private let connection: CodexAppServerConnection

    public init(connection: CodexAppServerConnection) {
        self.connection = connection
    }

    public func listThreads(includeArchived: Bool = false) async throws -> [CodexThreadSummary] {
        var params: [String: Any] = [:]
        if includeArchived {
            params["archived"] = true
        }
        let result = try await connection.request(
            method: "thread/list",
            params: params
        )
        return Self.parseThreadSummaries(result)
    }

    public func resume(threadId: String) async throws -> [AgentMessage] {
        let result = try await connection.request(
            method: "thread/resume",
            params: [
                "threadId": threadId,
                "persistExtendedHistory": true
            ]
        )
        return Self.parseAgentMessages(from: result)
    }

    private static func parseThreadSummaries(_ result: [String: Any]) -> [CodexThreadSummary] {
        let data = result["data"] as? [[String: Any]] ?? []
        return data.compactMap { item in
            guard let id = string(item, keys: ["id"]) else { return nil }
            let preview = string(item, keys: ["preview", "name"]) ?? "Codex 会话"
            let name = string(item, keys: ["name"])
            let cwd = string(item, keys: ["cwd", "workspace"]) ?? ""
            let status = (item["status"] as? [String: Any])?["type"] as? String
                ?? string(item, keys: ["status"])
                ?? "unknown"
            let timestamp = number(item, keys: ["updatedAt", "updated_at"])
                ?? Date().timeIntervalSince1970
            let date = Date(timeIntervalSince1970: timestamp > 100_000_000_000
                ? timestamp / 1000
                : timestamp)
            return CodexThreadSummary(
                id: id,
                preview: preview,
                name: name,
                cwd: cwd,
                status: status,
                updatedAt: date
            )
        }
    }

    private static func parseAgentMessages(from result: [String: Any]) -> [AgentMessage] {
        let thread = (result["thread"] as? [String: Any]) ?? result
        let turns = thread["turns"] as? [[String: Any]] ?? []
        var messages: [AgentMessage] = []

        for (turnIndex, turn) in turns.enumerated() {
            let items = turn["items"] as? [[String: Any]] ?? []
            let turnKey = string(turn, keys: ["id", "turnId", "turn_id"]) ?? "turn-\(turnIndex)"
            for (itemIndex, item) in items.enumerated() {
                let type = string(item, keys: ["type"])
                let text = string(item, keys: ["text", "message", "content"]) ?? ""
                guard !text.isEmpty else { continue }
                let role: AgentMessage.Role = type == "userMessage" ? .user : .assistant
                let itemKey = string(item, keys: ["id", "itemId", "item_id"]) ?? "item-\(itemIndex)"
                let typeText = type ?? ""
                let stableSeed = "\(turnKey):\(itemKey):\(typeText):\(text)"
                let stableID = "codex_\(stableToken(stableSeed))"
                messages.append(AgentMessage(id: stableID, role: role, text: text))
            }
        }
        return messages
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

    private static func stableToken(_ value: String) -> String {
        var hash: UInt64 = 5381
        for byte in value.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return String(hash, radix: 16)
    }
}

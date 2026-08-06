import Foundation
import SQLite3

/// Reasons that can cause the fixed manager conversation to re-read the task
/// board. The trigger is metadata only; the events in the outbox are the facts
/// the manager must inspect.
public enum TaskBoardAnalysisTrigger: String, Codable, Sendable {
    case initialStartup = "initial_startup"
    case sessionChanged = "session_changed"
    case taskCreated = "task_created"
    case evidenceAdded = "evidence_added"
    case managerReconnect = "manager_reconnect"
    case manual
}

public struct TaskBoardSyncEvent: Equatable, Sendable {
    public let id: String
    public let taskId: String?
    public let sessionId: String?
    public let type: String
    public let source: String
    public let payload: String
    public let occurredAt: String

    public init(
        id: String,
        taskId: String?,
        sessionId: String?,
        type: String,
        source: String,
        payload: String,
        occurredAt: String
    ) {
        self.id = id
        self.taskId = taskId
        self.sessionId = sessionId
        self.type = type
        self.source = source
        self.payload = payload
        self.occurredAt = occurredAt
    }
}

public struct TaskBoardAnalysisBatch: Equatable, Sendable {
    public let runId: String
    public let conversationId: String
    public let trigger: TaskBoardAnalysisTrigger
    public let taskIds: [String]
    public let eventIds: [String]
    public let eventCursor: String?
    public let events: [TaskBoardSyncEvent]

    public init(
        runId: String,
        conversationId: String,
        trigger: TaskBoardAnalysisTrigger,
        taskIds: [String],
        eventIds: [String],
        eventCursor: String?,
        events: [TaskBoardSyncEvent]
    ) {
        self.runId = runId
        self.conversationId = conversationId
        self.trigger = trigger
        self.taskIds = taskIds
        self.eventIds = eventIds
        self.eventCursor = eventCursor
        self.events = events
    }
}

/// The small write-side coordination layer between Codex polling, the local
/// task database, and the fixed manager Agent. The UI remains read-only; all
/// task facts still come from the Agent tools or the App Server projection.
public enum TaskBoardSyncStore {
    private static let relevantEventTypes = [
        "task.created",
        "session.imported",
        "session.attached",
        "session.indexed",
        "session.started",
        "session.resumed",
        "session.restarted",
        "session.ended",
        "session.status.reconciled",
        "session.output.updated",
        "task.status.reconciled",
        "evidence.added"
    ]

    public static func conversationId(for managerSessionId: String) -> String {
        "manager:\(managerSessionId)"
    }

    public static func ensureConversation(
        managerSessionId: String,
        databaseURL: URL
    ) throws -> String {
        try TaskBoardBootstrapper.ensureDatabase(at: databaseURL)
        let requestedConversationId = conversationId(for: managerSessionId)
        var resolvedConversationId = requestedConversationId
        try withDatabase(at: databaseURL) { database in
            try exec(database, "BEGIN IMMEDIATE;")
            var committed = false
            defer {
                if !committed { sqlite3_exec(database, "ROLLBACK;", nil, nil, nil) }
            }
            if let existingConversationId = try scalarText(
                database,
                "SELECT conversation_id FROM agent_conversations WHERE codex_thread_id = ?;",
                .text(managerSessionId)
            ) {
                resolvedConversationId = existingConversationId
            }
            try run(
                database,
                """
                INSERT INTO agent_conversations(
                    conversation_id, codex_thread_id, role, status, last_event_at
                ) VALUES (?, ?, 'manager', 'active', ?)
                ON CONFLICT(conversation_id) DO UPDATE SET
                    codex_thread_id = excluded.codex_thread_id,
                    status = 'active';
                """,
                .text(resolvedConversationId), .text(managerSessionId), .text(now())
            )
            try exec(database, "COMMIT;")
            committed = true
        }
        return resolvedConversationId
    }

    /// Creates one bounded, idempotent analysis batch. Existing events are
    /// inserted into the outbox only once, while a currently running manager
    /// turn prevents a second manager turn from being started.
    public static func enqueueAnalysis(
        trigger: TaskBoardAnalysisTrigger,
        managerSessionId: String,
        databaseURL: URL,
        limit: Int = 40
    ) throws -> TaskBoardAnalysisBatch? {
        let conversationId = try ensureConversation(
            managerSessionId: managerSessionId,
            databaseURL: databaseURL
        )

        return try withDatabase(at: databaseURL) { database in
            try exec(database, "BEGIN IMMEDIATE;")
            var committed = false
            defer {
                if !committed { sqlite3_exec(database, "ROLLBACK;", nil, nil, nil) }
            }

            try recoverDispatchingRuns(database)
            if trigger == .initialStartup || trigger == .managerReconnect {
                try recoverStaleSentRuns(database)
            }

            if try hasActiveRun(database, conversationId: conversationId) {
                try exec(database, "COMMIT;")
                committed = true
                return nil
            }

            let eventTypePlaceholders = Array(repeating: "?", count: relevantEventTypes.count)
                .joined(separator: ",")
            let insertOutboxSQL = """
                INSERT OR IGNORE INTO agent_sync_outbox(
                    event_id, conversation_id, payload_json, status
                )
                SELECT e.event_id, ?, e.payload_json, 'queued'
                FROM events e
                WHERE e.event_type IN (\(eventTypePlaceholders));
                """
            try run(
                database,
                insertOutboxSQL,
                [.text(conversationId)] + relevantEventTypes.map { .text($0) }
            )

            let outboxRows = try queryEvents(
                database,
                conversationId: conversationId,
                limit: max(1, limit)
            )
            let outboxTaskIds = outboxRows.compactMap(\.taskId)
            var taskIds = unique(outboxTaskIds)

            if trigger == .initialStartup || trigger == .managerReconnect || trigger == .manual {
                taskIds.append(contentsOf: try inboxTaskIds(
                    database,
                    limit: limit,
                    onlyUnanalyzed: trigger != .manual
                ))
                taskIds = unique(taskIds)
            }

            guard !taskIds.isEmpty else {
                try exec(database, "COMMIT;")
                committed = true
                return nil
            }

            let runId = newId("analysis")
            let eventIds = outboxRows.map(\.id)
            let eventCursor = outboxRows.last?.id
            let taskIdsJSON = try json(taskIds)
            try run(
                database,
                """
                INSERT INTO analysis_runs(
                    run_id, conversation_id, trigger, task_ids_json,
                    event_cursor, status, attempts, created_at
                ) VALUES (?, ?, ?, ?, ?, 'queued', 0, ?);
                """,
                .text(runId), .text(conversationId), .text(trigger.rawValue),
                .text(taskIdsJSON), optionalText(eventCursor), .text(now())
            )

            if !eventIds.isEmpty {
                let placeholders = Array(repeating: "?", count: eventIds.count).joined(separator: ",")
                try run(
                    database,
                    "UPDATE agent_sync_outbox SET analysis_run_id = ? WHERE event_id IN (\(placeholders));",
                    [.text(runId)] + eventIds.map { .text($0) }
                )
            }

            try exec(database, "COMMIT;")
            committed = true
            return TaskBoardAnalysisBatch(
                runId: runId,
                conversationId: conversationId,
                trigger: trigger,
                taskIds: taskIds,
                eventIds: eventIds,
                eventCursor: eventCursor,
                events: outboxRows
            )
        }
    }

    public static func markAnalysisDispatching(
        runId: String,
        databaseURL: URL
    ) throws {
        try updateAnalysisRun(
            runId: runId,
            databaseURL: databaseURL,
            sql: """
            UPDATE analysis_runs
            SET status = 'sending', attempts = attempts + 1
            WHERE run_id = ? AND status = 'queued';
            """
        )
    }

    public static func markAnalysisSent(
        runId: String,
        turnId: String,
        databaseURL: URL
    ) throws {
        try TaskBoardBootstrapper.ensureDatabase(at: databaseURL)
        try withDatabase(at: databaseURL) { database in
            try exec(database, "BEGIN IMMEDIATE;")
            var committed = false
            defer {
                if !committed { sqlite3_exec(database, "ROLLBACK;", nil, nil, nil) }
            }
            let timestamp = now()
            try run(
                database,
                """
                UPDATE analysis_runs
                SET status = 'sent', manager_turn_id = ?, sent_at = ?
                WHERE run_id = ?;
                """,
                .text(turnId), .text(timestamp), .text(runId)
            )
            try run(
                database,
                """
                UPDATE agent_sync_outbox
                SET status = 'sent', sent_at = ?, last_error = NULL
                WHERE analysis_run_id = ?;
                """,
                .text(timestamp), .text(runId)
            )
            try exec(database, "COMMIT;")
            committed = true
        }
    }

    public static func markAnalysisAcknowledged(
        runId: String,
        databaseURL: URL
    ) throws {
        try TaskBoardBootstrapper.ensureDatabase(at: databaseURL)
        try withDatabase(at: databaseURL) { database in
            try exec(database, "BEGIN IMMEDIATE;")
            var committed = false
            defer {
                if !committed { sqlite3_exec(database, "ROLLBACK;", nil, nil, nil) }
            }
            let timestamp = now()
            try run(
                database,
                """
                UPDATE analysis_runs
                SET status = 'acknowledged', acknowledged_at = ?
                WHERE run_id = ?;
                """,
                .text(timestamp), .text(runId)
            )
            try run(
                database,
                """
                UPDATE agent_sync_outbox
                SET status = 'acknowledged', acknowledged_at = ?
                WHERE analysis_run_id = ?;
                """,
                .text(timestamp), .text(runId)
            )

            let run = try queryRun(database, runId: runId)
            if let run {
                try runStatement(
                    database,
                    """
                    UPDATE agent_conversations
                    SET last_seen_event_id = COALESCE(NULLIF(?, ''), last_seen_event_id),
                        analysis_cursor = COALESCE(NULLIF(?, ''), analysis_cursor),
                        last_event_at = ?
                    WHERE conversation_id = ?;
                    """,
                    [.text(run.eventCursor ?? ""), .text(run.eventCursor ?? ""),
                     .text(timestamp), .text(run.conversationId)]
                )
                let taskIds = decodeStringArray(run.taskIdsJSON)
                if !taskIds.isEmpty {
                    let placeholders = Array(repeating: "?", count: taskIds.count).joined(separator: ",")
                    let maxRevisionRows = try query(
                        database,
                        "SELECT COALESCE(MAX(revision), 0) FROM tasks WHERE task_id IN (\(placeholders));",
                        taskIds.map { .text($0) }
                    )
                    let maxRevision = Int(maxRevisionRows.first?.first ?? "0") ?? 0
                    try runStatement(
                        database,
                        """
                        UPDATE agent_conversations
                        SET last_synced_task_revision = MAX(last_synced_task_revision, ?)
                        WHERE conversation_id = ?;
                        """,
                        [.integer(maxRevision), .text(run.conversationId)]
                    )
                    try runStatement(
                        database,
                        "UPDATE tasks SET last_analyzed_at = ? WHERE task_id IN (\(placeholders));",
                        [.text(timestamp)] + taskIds.map { .text($0) }
                    )
                }
            }
            try exec(database, "COMMIT;")
            committed = true
        }
    }

    public static func markAnalysisFailed(
        runId: String,
        error: String,
        databaseURL: URL
    ) throws {
        try TaskBoardBootstrapper.ensureDatabase(at: databaseURL)
        try withDatabase(at: databaseURL) { database in
            try exec(database, "BEGIN IMMEDIATE;")
            var committed = false
            defer {
                if !committed { sqlite3_exec(database, "ROLLBACK;", nil, nil, nil) }
            }
            let timestamp = now()
            try run(
                database,
                """
                UPDATE analysis_runs
                SET status = 'failed', error = ?, next_retry_at = ?
                WHERE run_id = ?;
                """,
                .text(String(error.prefix(1000))),
                .text(iso8601(Date().addingTimeInterval(30))),
                .text(runId)
            )
            try run(
                database,
                """
                UPDATE agent_sync_outbox
                SET status = 'queued', analysis_run_id = NULL, next_retry_at = ?, last_error = ?
                WHERE analysis_run_id = ?;
                """,
                .text(iso8601(Date().addingTimeInterval(30))),
                .text(String(error.prefix(1000))), .text(runId)
            )
            try run(database, "UPDATE analysis_runs SET sent_at = COALESCE(sent_at, ?) WHERE run_id = ?;", .text(timestamp), .text(runId))
            try exec(database, "COMMIT;")
            committed = true
        }
    }

    public static func appendAgentMessage(
        conversationId: String,
        message: AgentMessage,
        databaseURL: URL
    ) throws {
        try TaskBoardBootstrapper.ensureDatabase(at: databaseURL)
        try withDatabase(at: databaseURL) { database in
            let sequence = try scalarInt(
                database,
                "SELECT COALESCE(MAX(sequence), 0) + 1 FROM agent_messages WHERE conversation_id = ?;",
                .text(conversationId)
            )
            try run(
                database,
                """
                INSERT OR IGNORE INTO agent_messages(
                    message_id, conversation_id, sequence, role, content, created_at
                ) VALUES (?, ?, ?, ?, ?, ?);
                """,
                .text(message.id), .text(conversationId), .integer(sequence),
                .text(message.role.rawValue), .text(message.text), .text(iso8601(message.createdAt))
            )
            try run(
                database,
                "UPDATE agent_conversations SET last_message_at = ?, last_event_at = ? WHERE conversation_id = ?;",
                .text(iso8601(message.createdAt)), .text(now()), .text(conversationId)
            )
        }
    }

    private static func recoverDispatchingRuns(_ database: OpaquePointer) throws {
        let cutoff = iso8601(Date().addingTimeInterval(-60))
        try run(
            database,
            """
            UPDATE analysis_runs
            SET status = 'failed', error = 'dispatch interrupted before turn id was recorded', next_retry_at = ?
            WHERE status = 'sending' AND created_at < ?;
            """,
            .text(iso8601(Date().addingTimeInterval(30))), .text(cutoff)
        )
        try run(
            database,
            """
            UPDATE agent_sync_outbox
            SET status = 'queued', analysis_run_id = NULL, next_retry_at = ?
            WHERE analysis_run_id IN (
                SELECT run_id FROM analysis_runs
                WHERE status = 'failed' AND error = 'dispatch interrupted before turn id was recorded'
            );
            """,
            .text(iso8601(Date().addingTimeInterval(30)))
        )
    }

    private static func recoverStaleSentRuns(_ database: OpaquePointer) throws {
        let cutoff = iso8601(Date().addingTimeInterval(-600))
        try run(
            database,
            """
            UPDATE analysis_runs
            SET status = 'failed', error = 'manager turn was not acknowledged before reconnect',
                next_retry_at = ?
            WHERE status = 'sent' AND sent_at < ?;
            """,
            .text(iso8601(Date().addingTimeInterval(30))), .text(cutoff)
        )
        try run(
            database,
            """
            UPDATE agent_sync_outbox
            SET status = 'queued', analysis_run_id = NULL,
                next_retry_at = ?, last_error = 'manager turn was not acknowledged before reconnect'
            WHERE analysis_run_id IN (
                SELECT run_id FROM analysis_runs
                WHERE status = 'failed'
                  AND error = 'manager turn was not acknowledged before reconnect'
            );
            """,
            .text(iso8601(Date().addingTimeInterval(30)))
        )
    }

    private static func hasActiveRun(_ database: OpaquePointer, conversationId: String) throws -> Bool {
        try scalarInt(
            database,
            """
            SELECT COUNT(*) FROM analysis_runs
            WHERE conversation_id = ? AND status IN ('queued', 'sending', 'sent');
            """,
            .text(conversationId)
        ) > 0
    }

    private static func queryEvents(
        _ database: OpaquePointer,
        conversationId: String,
        limit: Int
    ) throws -> [TaskBoardSyncEvent] {
        let rows = try query(
            database,
            """
            SELECT e.event_id, e.task_id, e.session_id, e.event_type,
                   e.source, e.payload_json, e.occurred_at
            FROM agent_sync_outbox o
            JOIN events e ON e.event_id = o.event_id
            WHERE o.conversation_id = ?
              AND o.status = 'queued'
              AND (o.next_retry_at IS NULL OR o.next_retry_at <= ?)
              AND o.analysis_run_id IS NULL
            ORDER BY e.occurred_at ASC, e.event_id ASC
            LIMIT ?;
            """,
            .text(conversationId), .text(now()), .integer(limit)
        )
        return rows.compactMap { row in
            guard row.count == 7 else { return nil }
            return TaskBoardSyncEvent(
                id: row[0], taskId: row[1].isEmpty ? nil : row[1],
                sessionId: row[2].isEmpty ? nil : row[2], type: row[3],
                source: row[4], payload: row[5], occurredAt: row[6]
            )
        }
    }

    private static func inboxTaskIds(
        _ database: OpaquePointer,
        limit: Int,
        onlyUnanalyzed: Bool
    ) throws -> [String] {
        let analyzedClause = onlyUnanalyzed ? " AND last_analyzed_at IS NULL" : ""
        let rows = try query(
            database,
            "SELECT task_id FROM tasks WHERE status = 'inbox'\(analyzedClause) ORDER BY updated_at ASC LIMIT ?;",
            .integer(limit)
        )
        return rows.compactMap { row in
            guard let first = row.first, !first.isEmpty else { return nil }
            return first
        }
    }

    private struct RunRow {
        let conversationId: String
        let eventCursor: String?
        let taskIdsJSON: String
    }

    private static func queryRun(_ database: OpaquePointer, runId: String) throws -> RunRow? {
        let rows = try query(
            database,
            "SELECT conversation_id, event_cursor, task_ids_json FROM analysis_runs WHERE run_id = ?;",
            .text(runId)
        )
        guard let row = rows.first, row.count == 3 else { return nil }
        return RunRow(conversationId: row[0], eventCursor: row[1].isEmpty ? nil : row[1], taskIdsJSON: row[2])
    }

    private static func updateAnalysisRun(runId: String, databaseURL: URL, sql: String) throws {
        try TaskBoardBootstrapper.ensureDatabase(at: databaseURL)
        try withDatabase(at: databaseURL) { database in
            try run(database, sql, .text(runId))
        }
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private static func optionalText(_ value: String?) -> SQLValue {
        value.map(SQLValue.text) ?? .null
    }

    private static func json(_ values: [String]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: values, options: [])
        return String(decoding: data, as: UTF8.self)
    }

    private static func decodeStringArray(_ value: String) -> [String] {
        guard let data = value.data(using: .utf8),
              let values = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return []
        }
        return values
    }

    private static func withDatabase<T>(at url: URL, body: (OpaquePointer) throws -> T) throws -> T {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &database, flags, nil) == SQLITE_OK, let database else {
            throw storeError("无法打开任务数据库同步写入")
        }
        defer { sqlite3_close(database) }
        try exec(database, "PRAGMA foreign_keys = ON;")
        try exec(database, "PRAGMA busy_timeout = 5000;")
        return try body(database)
    }

    private enum SQLValue {
        case text(String)
        case integer(Int)
        case null
    }

    private static func run(_ database: OpaquePointer, _ sql: String, _ values: SQLValue...) throws {
        try runStatement(database, sql, values)
    }

    private static func run(_ database: OpaquePointer, _ sql: String, _ values: [SQLValue]) throws {
        try runStatement(database, sql, values)
    }

    private static func runStatement(_ database: OpaquePointer, _ sql: String, _ values: [SQLValue]) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw storeError(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }

        for (index, value) in values.enumerated() {
            let boundIndex = Int32(index + 1)
            switch value {
            case .text(let text):
                sqlite3_bind_text(statement, boundIndex, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .integer(let integer):
                sqlite3_bind_int64(statement, boundIndex, sqlite3_int64(integer))
            case .null:
                sqlite3_bind_null(statement, boundIndex)
            }
        }
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE || result == SQLITE_ROW else {
            throw storeError(String(cString: sqlite3_errmsg(database)))
        }
    }

    private static func query(_ database: OpaquePointer, _ sql: String, _ values: SQLValue...) throws -> [[String]] {
        try queryRows(database, sql, values)
    }

    private static func query(_ database: OpaquePointer, _ sql: String, _ values: [SQLValue]) throws -> [[String]] {
        try queryRows(database, sql, values)
    }

    private static func queryRows(_ database: OpaquePointer, _ sql: String, _ values: [SQLValue]) throws -> [[String]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw storeError(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            let boundIndex = Int32(index + 1)
            switch value {
            case .text(let text):
                sqlite3_bind_text(statement, boundIndex, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .integer(let integer):
                sqlite3_bind_int64(statement, boundIndex, sqlite3_int64(integer))
            case .null:
                sqlite3_bind_null(statement, boundIndex)
            }
        }
        var result: [[String]] = []
        let count = Int(sqlite3_column_count(statement))
        while sqlite3_step(statement) == SQLITE_ROW {
            result.append((0..<count).map { index in
                guard sqlite3_column_type(statement, Int32(index)) != SQLITE_NULL,
                      let value = sqlite3_column_text(statement, Int32(index)) else { return "" }
                return String(cString: value)
            })
        }
        return result
    }

    private static func scalarInt(_ database: OpaquePointer, _ sql: String, _ values: SQLValue...) throws -> Int {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw storeError(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            switch value {
            case .text(let text): sqlite3_bind_text(statement, Int32(index + 1), text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .integer(let integer): sqlite3_bind_int64(statement, Int32(index + 1), sqlite3_int64(integer))
            case .null: sqlite3_bind_null(statement, Int32(index + 1))
            }
        }
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(statement, 0))
    }

    private static func scalarText(_ database: OpaquePointer, _ sql: String, _ values: SQLValue...) throws -> String? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw storeError(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            let boundIndex = Int32(index + 1)
            switch value {
            case .text(let text):
                sqlite3_bind_text(statement, boundIndex, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .integer(let integer):
                sqlite3_bind_int64(statement, boundIndex, sqlite3_int64(integer))
            case .null:
                sqlite3_bind_null(statement, boundIndex)
            }
        }
        guard sqlite3_step(statement) == SQLITE_ROW,
              sqlite3_column_type(statement, 0) != SQLITE_NULL,
              let value = sqlite3_column_text(statement, 0) else {
            return nil
        }
        return String(cString: value)
    }

    private static func exec(_ database: OpaquePointer, _ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
        guard result == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? "sqlite error \(result)"
            if let errorMessage { sqlite3_free(errorMessage) }
            throw storeError(message)
        }
    }

    private static func now() -> String {
        iso8601(Date())
    }

    private static func iso8601(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private static func newId(_ prefix: String) -> String {
        "\(prefix)_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
    }

    private static func storeError(_ message: String) -> NSError {
        NSError(domain: "CodexIsland.TaskBoardSync", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

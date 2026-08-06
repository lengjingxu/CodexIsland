import Foundation
import SQLite3

public struct TaskBoardBootstrapReport: Equatable, Sendable {
    public let importedTasks: Int
    public let importedSessions: Int
    public let skippedSessions: Int
    public let reclassifiedTasks: Int
    public let databasePath: String

    public init(
        importedTasks: Int,
        importedSessions: Int,
        skippedSessions: Int,
        reclassifiedTasks: Int = 0,
        databasePath: String
    ) {
        self.importedTasks = importedTasks
        self.importedSessions = importedSessions
        self.skippedSessions = skippedSessions
        self.reclassifiedTasks = reclassifiedTasks
        self.databasePath = databasePath
    }
}

/// Initializes the local task board from current Codex threads.
///
/// This is app-side board hydration only. It does not send messages into any
/// task Codex session. Writes stay compatible with `agent/tools/task_board.py`.
public enum TaskBoardBootstrapper {
    public static let initialImportDefaultsKey = "codex.taskBoard.initialImportCompleted"

    public static func ensureDatabase(at databaseURL: URL = CodexIslandConfiguration.current.taskDatabaseURL) throws {
        try TaskBoardSQLite.ensureSchema(at: databaseURL)
    }

    /// Import currently known Codex threads into the task board.
    ///
    /// - Parameter force: when false, still imports missing threads, but only
    ///   logs first-run completion once.
    @discardableResult
    public static func importActiveThreads(
        _ threads: [CodexThreadSummary],
        managerSessionId: String?,
        managerProjectPath: String? = CodexIslandConfiguration.current.managerProjectPath,
        databaseURL: URL = CodexIslandConfiguration.current.taskDatabaseURL,
        force: Bool = false
    ) throws -> TaskBoardBootstrapReport {
        try ensureDatabase(at: databaseURL)

        let managerId = managerSessionId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let managerProject = (managerProjectPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let reclassifiedTasks = try TaskBoardSQLite.reclassifyUnanalyzedImportedTasks(at: databaseURL)
        let existingThreadIds = try TaskBoardSQLite.existingCodexThreadIds(at: databaseURL)

        var importedTasks = 0
        var importedSessions = 0
        var skipped = 0

        // Prefer fresher threads and keep the first-open import bounded.
        let candidates = threads
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(80)

        for thread in candidates {
            if let managerId, thread.id == managerId {
                skipped += 1
                continue
            }
            if !managerProject.isEmpty, thread.cwd == managerProject {
                skipped += 1
                continue
            }
            if thread.cwd.hasSuffix("/ManagerProject") || thread.cwd.hasSuffix("ManagerProject") {
                skipped += 1
                continue
            }
            if existingThreadIds.contains(thread.id) {
                try TaskBoardSQLite.reconcileExistingThread(
                    databaseURL: databaseURL,
                    codexThreadId: thread.id,
                    derivedTaskStatus: TaskBoardStatusResolver.taskStatus(for: thread.status),
                    sessionStatus: TaskBoardStatusResolver.sessionStatus(for: thread.status),
                    title: cleanedTitle(thread.displayName),
                    workspace: thread.cwd,
                    summary: thread.preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? nil
                        : String(thread.preview.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500)),
                    lastEventAt: thread.updatedAt
                )
                skipped += 1
                continue
            }

            let projectId = projectId(for: thread.cwd)
            let projectName = thread.workspaceName
            let title = cleanedTitle(thread.displayName)
            let goal = cleanedGoal(thread.preview, fallbackTitle: title)
            let status = TaskBoardStatusResolver.taskStatus(for: thread.status)
            let role = sessionRole(for: thread)
            let taskId = "task_\(stableToken(thread.id))"
            let sessionId = "session_\(stableToken(thread.id))"
            let summary = thread.preview.trimmingCharacters(in: .whitespacesAndNewlines)

            do {
                try TaskBoardSQLite.upsertImportedThread(
                    databaseURL: databaseURL,
                    projectId: projectId,
                    projectName: projectName,
                    rootPath: thread.cwd,
                    taskId: taskId,
                    title: title,
                    goal: goal,
                    status: status,
                    sessionId: sessionId,
                    codexThreadId: thread.id,
                    role: role,
                    sessionStatus: TaskBoardStatusResolver.sessionStatus(for: thread.status),
                    summary: summary.isEmpty ? nil : String(summary.prefix(500)),
                    lastEventAt: thread.updatedAt
                )
                importedTasks += 1
                importedSessions += 1
            } catch {
                CodexIslandFileLog.write(
                    "task board skip thread \(thread.id): \(error.localizedDescription)"
                )
                skipped += 1
            }
        }

        let defaults = UserDefaults.standard
        if force || defaults.bool(forKey: initialImportDefaultsKey) == false {
            defaults.set(true, forKey: initialImportDefaultsKey)
            defaults.set(ISO8601DateFormatter().string(from: Date()), forKey: "codex.taskBoard.initialImportAt")
        }

        let report = TaskBoardBootstrapReport(
            importedTasks: importedTasks,
            importedSessions: importedSessions,
            skippedSessions: skipped,
            reclassifiedTasks: reclassifiedTasks,
            databasePath: databaseURL.path
        )
        CodexIslandFileLog.write(
            "task board bootstrap importedTasks=\(report.importedTasks) importedSessions=\(report.importedSessions) " +
                "reclassifiedTasks=\(report.reclassifiedTasks) skipped=\(report.skippedSessions)"
        )
        return report
    }

    private static func projectId(for cwd: String) -> String {
        let path = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty {
            return "project_unknown"
        }
        let base = URL(fileURLWithPath: path).lastPathComponent
        let slug = base
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "/", with: "-")
        return "project_\(slug)_\(stableToken(path).prefix(8))"
    }

    private static func cleanedTitle(_ value: String) -> String {
        let firstLine = value.components(separatedBy: .newlines).first ?? value
        let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "未命名 Codex 会话" }
        return String(trimmed.prefix(120))
    }

    private static func cleanedGoal(_ preview: String, fallbackTitle: String) -> String {
        let trimmed = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "从活跃 Codex 会话初始化：\(fallbackTitle)"
        }
        return String(trimmed.prefix(800))
    }

    private static func sessionRole(for thread: CodexThreadSummary) -> String {
        let haystack = (thread.displayName + " " + thread.preview).lowercased()
        if haystack.contains("review") || haystack.contains("审查") || haystack.contains("评审") {
            return "review"
        }
        if haystack.contains("deploy") || haystack.contains("发布") || haystack.contains("上线") {
            return "deployment"
        }
        if haystack.contains("verify") || haystack.contains("验收") || haystack.contains("测试") {
            return "verification"
        }
        if haystack.contains("分析") || haystack.contains("调研") || haystack.contains("analysis") {
            return "analysis"
        }
        if thread.status.lowercased() == "notloaded" || thread.status.lowercased() == "idle" {
            return "analysis"
        }
        return "implementation"
    }

    private static func stableToken(_ value: String) -> String {
        var hash: UInt64 = 5381
        for byte in value.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return String(hash, radix: 16)
    }
}

enum TaskBoardSQLite {
    static func ensureSchema(at databaseURL: URL) throws {
        let directory = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &database, flags, nil) == SQLITE_OK, let database else {
            throw storeError("无法创建任务数据库")
        }
        defer { sqlite3_close(database) }

        try exec(
            database,
            """
            PRAGMA journal_mode = WAL;
            PRAGMA foreign_keys = ON;
            PRAGMA busy_timeout = 5000;
            CREATE TABLE IF NOT EXISTS projects (
                project_id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                root_path TEXT,
                codex_project_path TEXT,
                repository TEXT,
                branch TEXT,
                last_seen_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS tasks (
                task_id TEXT PRIMARY KEY,
                project_id TEXT NOT NULL,
                title TEXT NOT NULL,
                goal TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'inbox',
                revision INTEGER NOT NULL DEFAULT 0,
                status_source TEXT NOT NULL DEFAULT 'import',
                status_reason TEXT,
                last_analyzed_at TEXT,
                priority TEXT NOT NULL DEFAULT 'normal',
                acceptance_criteria TEXT NOT NULL DEFAULT '[]',
                result TEXT,
                next_action TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                completed_at TEXT,
                FOREIGN KEY(project_id) REFERENCES projects(project_id)
            );
            CREATE TABLE IF NOT EXISTS agent_conversations (
                conversation_id TEXT PRIMARY KEY,
                codex_thread_id TEXT NOT NULL UNIQUE,
                project_id TEXT,
                role TEXT NOT NULL DEFAULT 'manager',
                status TEXT NOT NULL DEFAULT 'active',
                last_seen_event_id TEXT,
                last_synced_task_revision INTEGER NOT NULL DEFAULT 0,
                analysis_cursor TEXT,
                last_message_at TEXT,
                last_event_at TEXT,
                FOREIGN KEY(project_id) REFERENCES projects(project_id)
            );
            CREATE TABLE IF NOT EXISTS task_sessions (
                session_id TEXT PRIMARY KEY,
                codex_thread_id TEXT NOT NULL UNIQUE,
                project_id TEXT NOT NULL,
                task_id TEXT,
                role TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'active',
                runtime_status TEXT,
                observed_at TEXT,
                last_event_id TEXT,
                attempt INTEGER NOT NULL DEFAULT 1,
                parent_session_id TEXT,
                end_reason TEXT,
                title TEXT,
                workspace TEXT,
                deep_link TEXT,
                summary TEXT,
                started_at TEXT,
                last_event_at TEXT,
                ended_at TEXT,
                FOREIGN KEY(project_id) REFERENCES projects(project_id),
                FOREIGN KEY(task_id) REFERENCES tasks(task_id)
            );
            CREATE TABLE IF NOT EXISTS task_session_links (
                task_id TEXT NOT NULL,
                session_id TEXT NOT NULL,
                relation TEXT NOT NULL DEFAULT 'execution',
                is_primary INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY(task_id, session_id),
                FOREIGN KEY(task_id) REFERENCES tasks(task_id),
                FOREIGN KEY(session_id) REFERENCES task_sessions(session_id)
            );
            CREATE TABLE IF NOT EXISTS agent_messages (
                message_id TEXT PRIMARY KEY,
                conversation_id TEXT NOT NULL,
                sequence INTEGER NOT NULL,
                role TEXT NOT NULL,
                content TEXT NOT NULL,
                created_at TEXT NOT NULL,
                FOREIGN KEY(conversation_id) REFERENCES agent_conversations(conversation_id)
            );
            CREATE TABLE IF NOT EXISTS evidence (
                evidence_id TEXT PRIMARY KEY,
                task_id TEXT NOT NULL,
                session_id TEXT,
                kind TEXT NOT NULL,
                reference TEXT,
                summary TEXT NOT NULL,
                verified_at TEXT,
                source TEXT,
                FOREIGN KEY(task_id) REFERENCES tasks(task_id),
                FOREIGN KEY(session_id) REFERENCES task_sessions(session_id)
            );
            CREATE TABLE IF NOT EXISTS events (
                event_id TEXT PRIMARY KEY,
                task_id TEXT,
                session_id TEXT,
                event_type TEXT NOT NULL,
                source TEXT NOT NULL,
                payload_json TEXT NOT NULL DEFAULT '{}',
                occurred_at TEXT NOT NULL,
                FOREIGN KEY(task_id) REFERENCES tasks(task_id),
                FOREIGN KEY(session_id) REFERENCES task_sessions(session_id)
            );
            CREATE TABLE IF NOT EXISTS analysis_runs (
                run_id TEXT PRIMARY KEY,
                conversation_id TEXT NOT NULL,
                trigger TEXT NOT NULL,
                task_ids_json TEXT NOT NULL DEFAULT '[]',
                event_cursor TEXT,
                manager_turn_id TEXT,
                status TEXT NOT NULL DEFAULT 'queued',
                attempts INTEGER NOT NULL DEFAULT 0,
                next_retry_at TEXT,
                error TEXT,
                created_at TEXT NOT NULL,
                sent_at TEXT,
                acknowledged_at TEXT
            );
            CREATE TABLE IF NOT EXISTS agent_sync_outbox (
                event_id TEXT PRIMARY KEY,
                conversation_id TEXT NOT NULL,
                analysis_run_id TEXT,
                payload_json TEXT NOT NULL DEFAULT '{}',
                status TEXT NOT NULL DEFAULT 'queued',
                attempts INTEGER NOT NULL DEFAULT 0,
                next_retry_at TEXT,
                sent_at TEXT,
                acknowledged_at TEXT,
                last_error TEXT,
                FOREIGN KEY(analysis_run_id) REFERENCES analysis_runs(run_id)
            );
            CREATE VIRTUAL TABLE IF NOT EXISTS tasks_fts USING fts5(
                task_id UNINDEXED,
                project_id UNINDEXED,
                content
            );
            """
        )
        try migrateSchema(database)
    }

    /// Adds columns introduced after the first public database schema. SQLite
    /// does not apply new columns to an existing `CREATE TABLE IF NOT EXISTS`,
    /// so migrations must be explicit and idempotent.
    private static func migrateSchema(_ database: OpaquePointer) throws {
        let columns: [(String, String, String)] = [
            ("tasks", "revision", "INTEGER NOT NULL DEFAULT 0"),
            ("tasks", "status_source", "TEXT NOT NULL DEFAULT 'import'"),
            ("tasks", "status_reason", "TEXT"),
            ("tasks", "last_analyzed_at", "TEXT"),
            ("agent_conversations", "last_seen_event_id", "TEXT"),
            ("agent_conversations", "last_synced_task_revision", "INTEGER NOT NULL DEFAULT 0"),
            ("agent_conversations", "analysis_cursor", "TEXT"),
            ("task_sessions", "runtime_status", "TEXT"),
            ("task_sessions", "observed_at", "TEXT"),
            ("task_sessions", "last_event_id", "TEXT"),
            ("task_sessions", "attempt", "INTEGER NOT NULL DEFAULT 1"),
            ("task_sessions", "parent_session_id", "TEXT"),
            ("task_sessions", "end_reason", "TEXT")
        ]

        for (table, column, definition) in columns where !hasColumn(database, table: table, column: column) {
            try exec(database, "ALTER TABLE \(table) ADD COLUMN \(column) \(definition);")
        }

        try exec(database, "PRAGMA user_version = 2;")
    }

    private static func hasColumn(_ database: OpaquePointer, table: String, column: String) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA table_info(\(table));", -1, &statement, nil) == SQLITE_OK,
              let statement else {
            return false
        }
        defer { sqlite3_finalize(statement) }

        while sqlite3_step(statement) == SQLITE_ROW {
            guard let name = sqlite3_column_text(statement, 1) else { continue }
            if String(cString: name) == column { return true }
        }
        return false
    }

    static func existingCodexThreadIds(at databaseURL: URL) throws -> Set<String> {
        var database: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let database else {
            return []
        }
        defer { sqlite3_close(database) }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT codex_thread_id FROM task_sessions", -1, &statement, nil) == SQLITE_OK,
              let statement else {
            return []
        }
        defer { sqlite3_finalize(statement) }

        var values = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            if let cString = sqlite3_column_text(statement, 0) {
                values.insert(String(cString: cString))
            }
        }
        return values
    }

    /// Reclassifies legacy imports that were incorrectly labeled as planning
    /// only because their Codex thread was not loaded into the App Server.
    /// Agent-authored task updates are protected by the task.updated event.
    static func reclassifyUnanalyzedImportedTasks(at databaseURL: URL) throws -> Int {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &database, flags, nil) == SQLITE_OK,
              let database else {
            throw storeError("无法打开任务数据库重分类")
        }
        defer { sqlite3_close(database) }

        try exec(database, "PRAGMA foreign_keys = ON;")
        try exec(database, "PRAGMA busy_timeout = 5000;")
        try exec(database, "BEGIN IMMEDIATE;")
        var committed = false
        defer {
            if !committed {
                sqlite3_exec(database, "ROLLBACK;", nil, nil, nil)
            }
        }

        let query = """
            SELECT t.task_id, s.session_id, s.codex_thread_id
            FROM tasks t
            JOIN task_sessions s ON s.task_id = t.task_id
            WHERE t.status = 'planning'
              AND lower(coalesce(s.status, '')) IN ('notloaded', 'not_loaded', 'idle', 'unknown')
              AND EXISTS (
                  SELECT 1 FROM events imported
                  WHERE imported.task_id = t.task_id
                    AND imported.event_type = 'session.imported'
                    AND imported.source = 'task_board.bootstrap'
              )
              AND NOT EXISTS (
                  SELECT 1 FROM events updated
                  WHERE updated.task_id = t.task_id
                    AND updated.event_type = 'task.updated'
              )
              AND NOT EXISTS (
                  SELECT 1 FROM task_sessions active
                  WHERE active.task_id = t.task_id
                    AND lower(coalesce(active.status, '')) IN
                        ('active', 'running', 'started', 'in_progress', 'thinking', 'executing')
              );
            """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw storeError(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }

        var reclassified = 0
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let taskCString = sqlite3_column_text(statement, 0),
                  let sessionCString = sqlite3_column_text(statement, 1),
                  let threadCString = sqlite3_column_text(statement, 2) else {
                continue
            }

            let taskId = String(cString: taskCString)
            let sessionId = String(cString: sessionCString)
            let threadId = String(cString: threadCString)
            let timestamp = ISO8601DateFormatter().string(from: Date())

            try run(
                database,
                """
                UPDATE tasks
                SET status = 'inbox', revision = revision + 1,
                    status_source = 'import',
                    status_reason = 'Codex 会话未加载，等待管家语义分析',
                    updated_at = ?
                WHERE task_id = ?;
                """,
                .text(timestamp), .text(taskId)
            )

            let eventId = "event_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
            let payload = "{\"from\":\"planning\",\"to\":\"inbox\",\"reason\":\"codex_thread_not_loaded\",\"codex_thread_id\":\(jsonString(threadId))}"
            try run(
                database,
                """
                INSERT INTO events(
                    event_id, task_id, session_id, event_type, source,
                    payload_json, occurred_at
                ) VALUES (?, ?, ?, 'task.status.reclassified', 'task_board.bootstrap', ?, ?);
                """,
                .text(eventId), .text(taskId), .text(sessionId), .text(payload), .text(timestamp)
            )
            reclassified += 1
        }

        try exec(database, "COMMIT;")
        committed = true
        return reclassified
    }

    /// Updates the read-only session projection from the latest thread/list
    /// result. Task status is changed only when there is no Agent-authored
    /// task.updated event, and an unloaded thread never downgrades a task that
    /// was previously observed in a stronger state.
    static func reconcileExistingThread(
        databaseURL: URL,
        codexThreadId: String,
        derivedTaskStatus: String,
        sessionStatus: String,
        title: String,
        workspace: String,
        summary: String?,
        lastEventAt: Date
    ) throws {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &database, flags, nil) == SQLITE_OK,
              let database else {
            throw storeError("无法打开任务数据库同步会话")
        }
        defer { sqlite3_close(database) }

        try exec(database, "PRAGMA foreign_keys = ON;")
        try exec(database, "PRAGMA busy_timeout = 5000;")
        try exec(database, "BEGIN IMMEDIATE;")
        var committed = false
        defer {
            if !committed {
                sqlite3_exec(database, "ROLLBACK;", nil, nil, nil)
            }
        }

        let query = """
            SELECT s.session_id,
                   s.task_id,
                   s.status,
                   coalesce(t.status, ''),
                   EXISTS(
                       SELECT 1 FROM events updated
                       WHERE updated.task_id = s.task_id
                         AND updated.event_type = 'task.updated'
                   ),
                   EXISTS(
                       SELECT 1 FROM task_sessions active
                       WHERE active.task_id = s.task_id
                         AND active.codex_thread_id <> s.codex_thread_id
                         AND lower(coalesce(active.status, '')) IN
                             ('active', 'running', 'started', 'in_progress', 'thinking', 'executing')
                   ),
                   coalesce(s.last_event_at, '')
            FROM task_sessions s
            LEFT JOIN tasks t ON t.task_id = s.task_id
            WHERE s.codex_thread_id = ?;
            """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw storeError(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, codexThreadId, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))

        guard sqlite3_step(statement) == SQLITE_ROW,
              let sessionCString = sqlite3_column_text(statement, 0) else {
            try exec(database, "COMMIT;")
            committed = true
            return
        }

        let sessionId = String(cString: sessionCString)
        let taskId = sqlite3_column_text(statement, 1).map(String.init(cString:))
        let previousSessionStatus = sqlite3_column_text(statement, 2).map(String.init(cString:)) ?? "unknown"
        let previousTaskStatus = sqlite3_column_text(statement, 3).map(String.init(cString:)) ?? ""
        let hasAgentTaskUpdate = sqlite3_column_int(statement, 4) != 0
        let hasOtherActiveSession = sqlite3_column_int(statement, 5) != 0
        let previousEventTimestamp = sqlite3_column_text(statement, 6).map(String.init(cString:)) ?? ""
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let eventTimestamp = ISO8601DateFormatter().string(from: lastEventAt)
        let summaryValue = summary ?? ""

        try run(
                database,
                """
                UPDATE task_sessions
                SET status = ?, runtime_status = ?, title = ?, workspace = ?,
                    summary = ?, observed_at = ?, last_event_at = ?
                WHERE codex_thread_id = ?;
                """,
                .text(sessionStatus), .text(sessionStatus), .text(title), .text(workspace),
                .text(summaryValue), .text(timestamp), .text(eventTimestamp), .text(codexThreadId)
            )

            var observationEventId: String?
            if previousSessionStatus != sessionStatus {
                let eventId = "event_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
                let payload = "{\"codex_thread_id\":\(jsonString(codexThreadId)),\"from\":\(jsonString(previousSessionStatus)),\"to\":\(jsonString(sessionStatus))}"
            try run(
                database,
                """
                INSERT INTO events(
                    event_id, task_id, session_id, event_type, source,
                    payload_json, occurred_at
                ) VALUES (?, ?, ?, 'session.status.reconciled', 'task_board.reconcile', ?, ?);
                """,
                    .text(eventId), taskId.map(SQLValue.text) ?? .null, .text(sessionId), .text(payload), .text(timestamp)
                )
                observationEventId = eventId
            } else if !previousEventTimestamp.isEmpty, previousEventTimestamp != eventTimestamp {
                let eventId = "event_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
                let payload = "{\"codex_thread_id\":\(jsonString(codexThreadId)),\"status\":\(jsonString(sessionStatus)),\"previous_event_at\":\(jsonString(previousEventTimestamp)),\"event_at\":\(jsonString(eventTimestamp))}"
                try run(
                    database,
                    """
                    INSERT INTO events(
                        event_id, task_id, session_id, event_type, source,
                        payload_json, occurred_at
                    ) VALUES (?, ?, ?, 'session.output.updated', 'task_board.reconcile', ?, ?);
                    """,
                    .text(eventId), taskId.map(SQLValue.text) ?? .null, .text(sessionId), .text(payload), .text(timestamp)
                )
                observationEventId = eventId
            }
            if let observationEventId {
                try run(
                    database,
                    "UPDATE task_sessions SET last_event_id = ? WHERE session_id = ?;",
                    .text(observationEventId), .text(sessionId)
                )
            }

        if let taskId,
           !hasAgentTaskUpdate,
           !hasOtherActiveSession,
           let nextTaskStatus = taskStatusToApply(
               derivedTaskStatus: derivedTaskStatus,
               previousTaskStatus: previousTaskStatus
           ),
           nextTaskStatus != previousTaskStatus {
            try run(
                database,
                """
                UPDATE tasks
                SET status = ?, revision = revision + 1,
                    status_source = 'runtime',
                    status_reason = ?, updated_at = ?
                WHERE task_id = ?;
                """,
                .text(nextTaskStatus), .text("Codex 会话状态：\(sessionStatus)"),
                .text(timestamp), .text(taskId)
            )

            let eventId = "event_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
            let payload = "{\"from\":\(jsonString(previousTaskStatus)),\"to\":\(jsonString(nextTaskStatus)),\"reason\":\"codex_thread_status\",\"codex_thread_id\":\(jsonString(codexThreadId))}"
            try run(
                database,
                """
                INSERT INTO events(
                    event_id, task_id, session_id, event_type, source,
                    payload_json, occurred_at
                ) VALUES (?, ?, ?, 'task.status.reconciled', 'task_board.reconcile', ?, ?);
                """,
                .text(eventId), .text(taskId), .text(sessionId), .text(payload), .text(timestamp)
            )
            try run(
                database,
                "UPDATE task_sessions SET last_event_id = ? WHERE session_id = ?;",
                .text(eventId), .text(sessionId)
            )
        }

        try exec(database, "COMMIT;")
        committed = true
    }

    private static func taskStatusToApply(
        derivedTaskStatus: String,
        previousTaskStatus: String
    ) -> String? {
        if derivedTaskStatus == "inbox" {
            // An unloaded/idle thread only proves that the task needs analysis
            // when it still has the legacy planning placeholder.
            return previousTaskStatus == "planning" ? "inbox" : nil
        }
        return derivedTaskStatus
    }

    static func upsertImportedThread(
        databaseURL: URL,
        projectId: String,
        projectName: String,
        rootPath: String,
        taskId: String,
        title: String,
        goal: String,
        status: String,
        sessionId: String,
        codexThreadId: String,
        role: String,
        sessionStatus: String,
        summary: String?,
        lastEventAt: Date
    ) throws {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &database, flags, nil) == SQLITE_OK, let database else {
            throw storeError("无法打开任务数据库写入")
        }
        defer { sqlite3_close(database) }

        try exec(database, "PRAGMA foreign_keys = ON;")
        try exec(database, "PRAGMA busy_timeout = 5000;")
        try exec(database, "BEGIN IMMEDIATE;")
        defer {
            // no-op; commit/rollback handled below
        }

        let timestamp = ISO8601DateFormatter().string(from: Date())
        let eventAt = ISO8601DateFormatter().string(from: lastEventAt)
        let deepLink = "codex://threads/\(codexThreadId)"
        let summaryValue = summary ?? ""

        try run(
            database,
            """
            INSERT INTO projects(project_id, name, root_path, last_seen_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(project_id) DO UPDATE SET
                name = excluded.name,
                root_path = COALESCE(excluded.root_path, projects.root_path),
                last_seen_at = excluded.last_seen_at;
            """,
            .text(projectId), .text(projectName), .text(rootPath), .text(timestamp)
        )

        try run(
            database,
            """
            INSERT INTO tasks(
                task_id, project_id, title, goal, status, priority,
                status_source, status_reason, acceptance_criteria,
                next_action, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, 'normal', ?, ?, '[]', ?, ?, ?)
            ON CONFLICT(task_id) DO UPDATE SET
                title = excluded.title,
                goal = excluded.goal,
                status = CASE
                    WHEN tasks.status_source IN ('agent', 'manager') THEN tasks.status
                    ELSE excluded.status
                END,
                revision = tasks.revision + 1,
                status_source = CASE
                    WHEN tasks.status_source IN ('agent', 'manager') THEN tasks.status_source
                    ELSE 'import'
                END,
                status_reason = CASE
                    WHEN tasks.status_source IN ('agent', 'manager') THEN tasks.status_reason
                    ELSE '从 Codex TaskSession 导入，等待管家分析'
                END,
                next_action = excluded.next_action,
                updated_at = excluded.updated_at;
            """,
            .text(taskId), .text(projectId), .text(title), .text(goal), .text(status),
            .text("import"), .text("从 Codex TaskSession 导入，等待管家分析"),
            .text("在原生 Codex 中继续会话 \(codexThreadId)"), .text(timestamp), .text(timestamp)
        )

        try run(
            database,
            """
            INSERT INTO task_sessions(
                session_id, codex_thread_id, project_id, task_id, role, status,
                runtime_status, observed_at, title, workspace, deep_link,
                summary, started_at, last_event_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(codex_thread_id) DO UPDATE SET
                project_id = excluded.project_id,
                task_id = excluded.task_id,
                role = excluded.role,
                status = excluded.status,
                runtime_status = excluded.runtime_status,
                observed_at = excluded.observed_at,
                title = excluded.title,
                workspace = excluded.workspace,
                deep_link = excluded.deep_link,
                summary = excluded.summary,
                last_event_at = excluded.last_event_at;
            """,
            .text(sessionId), .text(codexThreadId), .text(projectId), .text(taskId),
            .text(role), .text(sessionStatus), .text(sessionStatus), .text(timestamp),
            .text(title), .text(rootPath), .text(deepLink), .text(summaryValue),
            .text(eventAt), .text(eventAt)
        )

        // Resolve the canonical session_id after upsert (conflict may keep old PK).
        let linkedSessionId = try scalarText(
            database,
            "SELECT session_id FROM task_sessions WHERE codex_thread_id = ?",
            .text(codexThreadId)
        ) ?? sessionId

        try run(
            database,
            """
            INSERT INTO task_session_links(task_id, session_id, relation, is_primary)
            VALUES (?, ?, 'execution', 1)
            ON CONFLICT(task_id, session_id) DO UPDATE SET
                relation = excluded.relation,
                is_primary = excluded.is_primary;
            """,
            .text(taskId), .text(linkedSessionId)
        )

        let eventId = "event_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let payload = "{\"codex_thread_id\":\(jsonString(codexThreadId)),\"source\":\"bootstrap\"}"
        try run(
            database,
            """
            INSERT INTO events(event_id, task_id, session_id, event_type, source, payload_json, occurred_at)
            VALUES (?, ?, ?, 'session.imported', 'task_board.bootstrap', ?, ?);
            """,
            .text(eventId), .text(taskId), .text(linkedSessionId), .text(payload), .text(timestamp)
        )
        try run(
            database,
            "UPDATE task_sessions SET last_event_id = ? WHERE session_id = ?;",
            .text(eventId), .text(linkedSessionId)
        )

        let ftsContent = [title, goal, summaryValue].joined(separator: " ")
        try run(database, "DELETE FROM tasks_fts WHERE task_id = ?", .text(taskId))
        try run(
            database,
            "INSERT INTO tasks_fts(task_id, project_id, content) VALUES (?, ?, ?);",
            .text(taskId), .text(projectId), .text(ftsContent)
        )

        try exec(database, "COMMIT;")
    }

    private enum SQLValue {
        case text(String)
        case null
    }

    private static func run(_ database: OpaquePointer, _ sql: String, _ values: SQLValue...) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw storeError(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }

        for (index, value) in values.enumerated() {
            let boundIndex = Int32(index + 1)
            switch value {
            case .text(let text):
                sqlite3_bind_text(statement, boundIndex, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .null:
                sqlite3_bind_null(statement, boundIndex)
            }
        }

        let step = sqlite3_step(statement)
        guard step == SQLITE_DONE || step == SQLITE_ROW else {
            throw storeError(String(cString: sqlite3_errmsg(database)))
        }
    }

    private static func scalarText(_ database: OpaquePointer, _ sql: String, _ values: SQLValue...) throws -> String? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw storeError(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            let boundIndex = Int32(index + 1)
            switch value {
            case .text(let text):
                sqlite3_bind_text(statement, boundIndex, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .null:
                sqlite3_bind_null(statement, boundIndex)
            }
        }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        guard let cString = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: cString)
    }

    private static func exec(_ database: OpaquePointer, _ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
        if result != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? "sqlite error \(result)"
            if let errorMessage { sqlite3_free(errorMessage) }
            sqlite3_exec(database, "ROLLBACK;", nil, nil, nil)
            throw storeError(message)
        }
    }

    private static func sql(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "''"))'"
    }

    private static func jsonString(_ value: String) -> String {
        // Avoid NSJSONSerialization top-level String which throws ObjC exceptions.
        var escaped = ""
        for ch in value {
            switch ch {
            case "\"":
                escaped += "\\\""
            case "\\":
                escaped += "\\\\"
            case "\n":
                escaped += "\\n"
            case "\r":
                escaped += "\\r"
            case "\t":
                escaped += "\\t"
            default:
                escaped.append(ch)
            }
        }
        return "\"\(escaped)\""
    }


    private static func storeError(_ message: String) -> NSError {
        NSError(domain: "CodexIsland.TaskBoard", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

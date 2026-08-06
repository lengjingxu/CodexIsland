import Combine
import Foundation
import SQLite3

public enum TaskStoreState: Equatable {
    case idle
    case loading
    case ready(lastUpdated: Date)
    case unavailable(String)
}

public struct StoredProject: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let rootPath: String
    public let repository: String
    public let branch: String
}

public struct StoredTask: Identifiable, Equatable, Sendable {
    public let id: String
    public let projectId: String
    public let projectName: String
    public let title: String
    public let goal: String
    public let status: String
    public let priority: String
    public let acceptanceCriteria: [String]
    public let result: String?
    public let nextAction: String?
    public let updatedAt: Date
    public let sessionCount: Int
    public let revision: Int
    public let statusSource: String
    public let statusReason: String?
    public let lastAnalyzedAt: Date?

    public init(
        id: String,
        projectId: String,
        projectName: String,
        title: String,
        goal: String,
        status: String,
        priority: String,
        acceptanceCriteria: [String],
        result: String?,
        nextAction: String?,
        updatedAt: Date,
        sessionCount: Int,
        revision: Int = 0,
        statusSource: String = "unknown",
        statusReason: String? = nil,
        lastAnalyzedAt: Date? = nil
    ) {
        self.id = id
        self.projectId = projectId
        self.projectName = projectName
        self.title = title
        self.goal = goal
        self.status = status
        self.priority = priority
        self.acceptanceCriteria = acceptanceCriteria
        self.result = result
        self.nextAction = nextAction
        self.updatedAt = updatedAt
        self.sessionCount = sessionCount
        self.revision = revision
        self.statusSource = statusSource
        self.statusReason = statusReason
        self.lastAnalyzedAt = lastAnalyzedAt
    }
}

public struct StoredTaskSession: Identifiable, Equatable, Sendable {
    public let id: String
    public let codexThreadId: String
    public let projectId: String
    public let taskId: String?
    public let role: String
    public let status: String
    public let title: String
    public let workspace: String
    public let deepLink: String
    public let summary: String?
    public let lastEventAt: Date?
    public let relation: String?
    public let isPrimary: Bool
    public let runtimeStatus: String?
    public let observedAt: Date?
    public let lastEventId: String?
    public let attempt: Int
    public let parentSessionId: String?
    public let endReason: String?

    public init(
        id: String,
        codexThreadId: String,
        projectId: String,
        taskId: String?,
        role: String,
        status: String,
        title: String,
        workspace: String,
        deepLink: String,
        summary: String?,
        lastEventAt: Date?,
        relation: String?,
        isPrimary: Bool,
        runtimeStatus: String? = nil,
        observedAt: Date? = nil,
        lastEventId: String? = nil,
        attempt: Int = 1,
        parentSessionId: String? = nil,
        endReason: String? = nil
    ) {
        self.id = id
        self.codexThreadId = codexThreadId
        self.projectId = projectId
        self.taskId = taskId
        self.role = role
        self.status = status
        self.title = title
        self.workspace = workspace
        self.deepLink = deepLink
        self.summary = summary
        self.lastEventAt = lastEventAt
        self.relation = relation
        self.isPrimary = isPrimary
        self.runtimeStatus = runtimeStatus
        self.observedAt = observedAt
        self.lastEventId = lastEventId
        self.attempt = attempt
        self.parentSessionId = parentSessionId
        self.endReason = endReason
    }
}

public struct StoredEvidence: Identifiable, Equatable, Sendable {
    public let id: String
    public let taskId: String
    public let sessionId: String?
    public let kind: String
    public let reference: String?
    public let summary: String
    public let verifiedAt: Date?
    public let source: String?
}

public struct StoredTaskEvent: Identifiable, Equatable, Sendable {
    public let id: String
    public let taskId: String?
    public let sessionId: String?
    public let type: String
    public let source: String
    public let payload: String
    public let occurredAt: Date
}

public struct TaskStoreSnapshot: Sendable {
    public let projects: [StoredProject]
    public let tasks: [StoredTask]
    public let sessions: [StoredTaskSession]
    public let evidence: [StoredEvidence]
    public let events: [StoredTaskEvent]
}

@MainActor
public final class TaskStoreReader: ObservableObject {
    public static let shared = TaskStoreReader()

    @Published public private(set) var state: TaskStoreState = .idle
    @Published public private(set) var projects: [StoredProject] = []
    @Published public private(set) var tasks: [StoredTask] = []
    @Published public private(set) var sessions: [StoredTaskSession] = []
    @Published public private(set) var evidence: [StoredEvidence] = []
    @Published public private(set) var events: [StoredTaskEvent] = []
    @Published public private(set) var lastUpdated: Date?

    private var refreshTask: Task<Void, Never>?
    private var refreshTimer: Timer?

    private init() {}

    deinit {
        refreshTask?.cancel()
        refreshTimer?.invalidate()
    }

    public func refresh() {
        refreshTask?.cancel()
        let databaseURL = CodexIslandConfiguration.current.taskDatabaseURL
        state = .loading
        refreshTask = Task { @MainActor [weak self] in
            do {
                let snapshot = try await Task.detached(priority: .utility) {
                    try Self.readSnapshot(databaseURL: databaseURL)
                }.value
                self?.projects = snapshot.projects
                self?.tasks = snapshot.tasks
                self?.sessions = snapshot.sessions
                self?.evidence = snapshot.evidence
                self?.events = snapshot.events
                let updatedAt = Date()
                self?.lastUpdated = updatedAt
                self?.state = .ready(lastUpdated: updatedAt)
            } catch {
                self?.state = .unavailable(error.localizedDescription)
            }
        }
    }

    public func startAutoRefresh(interval: TimeInterval = 5) {
        refreshTimer?.invalidate()
        refresh()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    public func stopAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        refreshTask?.cancel()
        refreshTask = nil
    }

    public var activeSessions: [StoredTaskSession] {
        sessions.filter { session in
            let normalized = session.status.lowercased()
            return ["active", "running", "started", "in_progress", "thinking", "executing"].contains(normalized)
        }
    }

    public func task(id: String) -> StoredTask? {
        tasks.first(where: { $0.id == id })
    }

    public func sessions(for taskId: String) -> [StoredTaskSession] {
        sessions.filter { $0.taskId == taskId }
    }

    public func evidence(for taskId: String) -> [StoredEvidence] {
        evidence.filter { $0.taskId == taskId }
    }

    public func events(for taskId: String) -> [StoredTaskEvent] {
        events.filter { $0.taskId == taskId }
    }

    private nonisolated static func readSnapshot(databaseURL: URL) throws -> TaskStoreSnapshot {
        // Migrate before opening the read-only projection. This also handles
        // databases created by an older CodexIsland build when App Server is
        // unavailable at startup.
        try TaskBoardBootstrapper.ensureDatabase(at: databaseURL)

        var database: OpaquePointer?
        let openResult = sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_READONLY, nil)
        guard openResult == SQLITE_OK, let database else {
            let message = database.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let database { sqlite3_close(database) }
            throw NSError(
                domain: "CodexIsland.TaskStore",
                code: Int(openResult),
                userInfo: [NSLocalizedDescriptionKey: "无法读取任务数据库: \(message)"]
            )
        }
        defer { sqlite3_close(database) }

        return TaskStoreSnapshot(
            projects: try readProjects(database),
            tasks: try readTasks(database),
            sessions: try readSessions(database),
            evidence: try readEvidence(database),
            events: try readEvents(database)
        )
    }

    private nonisolated static func readProjects(_ database: OpaquePointer) throws -> [StoredProject] {
        try query(database, sql: "SELECT project_id, name, root_path, repository, branch FROM projects ORDER BY name") { statement in
            StoredProject(
                id: text(statement, 0),
                name: text(statement, 1),
                rootPath: text(statement, 2),
                repository: text(statement, 3),
                branch: text(statement, 4)
            )
        }
    }

    private nonisolated static func readTasks(_ database: OpaquePointer) throws -> [StoredTask] {
        try query(
            database,
            sql: """
            SELECT t.task_id, t.project_id, COALESCE(p.name, t.project_id), t.title,
                   t.goal, t.status, t.priority, t.acceptance_criteria, t.result,
                   t.next_action, t.updated_at, t.revision, t.status_source,
                   t.status_reason, t.last_analyzed_at,
                   (SELECT COUNT(*) FROM task_session_links l WHERE l.task_id = t.task_id)
            FROM tasks t LEFT JOIN projects p ON p.project_id = t.project_id
            ORDER BY t.updated_at DESC
            """
        ) { statement in
            StoredTask(
                id: text(statement, 0),
                projectId: text(statement, 1),
                projectName: text(statement, 2),
                title: text(statement, 3),
                goal: text(statement, 4),
                status: text(statement, 5),
                priority: text(statement, 6),
                acceptanceCriteria: parseStringArray(text(statement, 7)),
                result: optionalText(statement, 8),
                nextAction: optionalText(statement, 9),
                updatedAt: parseDate(text(statement, 10)) ?? Date.distantPast,
                sessionCount: Int(sqlite3_column_int(statement, 15)),
                revision: Int(sqlite3_column_int(statement, 11)),
                statusSource: text(statement, 12),
                statusReason: optionalText(statement, 13),
                lastAnalyzedAt: parseDate(optionalText(statement, 14))
            )
        }
    }

    private nonisolated static func readSessions(_ database: OpaquePointer) throws -> [StoredTaskSession] {
        try query(
            database,
            sql: """
            SELECT s.session_id, s.codex_thread_id, s.project_id,
                   COALESCE(s.task_id, l.task_id),
                   s.role, s.status, COALESCE(s.title, ''), COALESCE(s.workspace, ''),
                   COALESCE(s.deep_link, ''), s.summary, s.last_event_at,
                   l.relation, l.is_primary, s.runtime_status, s.observed_at,
                   s.last_event_id, s.attempt, s.parent_session_id, s.end_reason
            FROM task_sessions s
            LEFT JOIN task_session_links l ON l.session_id = s.session_id
            ORDER BY s.last_event_at DESC
            """
        ) { statement in
            StoredTaskSession(
                id: text(statement, 0),
                codexThreadId: text(statement, 1),
                projectId: text(statement, 2),
                taskId: optionalText(statement, 3),
                role: text(statement, 4),
                status: text(statement, 5),
                title: text(statement, 6),
                workspace: text(statement, 7),
                deepLink: text(statement, 8),
                summary: optionalText(statement, 9),
                lastEventAt: parseDate(optionalText(statement, 10)),
                relation: optionalText(statement, 11),
                isPrimary: sqlite3_column_int(statement, 12) != 0,
                runtimeStatus: optionalText(statement, 13),
                observedAt: parseDate(optionalText(statement, 14)),
                lastEventId: optionalText(statement, 15),
                attempt: Int(sqlite3_column_int(statement, 16)),
                parentSessionId: optionalText(statement, 17),
                endReason: optionalText(statement, 18)
            )
        }
    }

    private nonisolated static func readEvidence(_ database: OpaquePointer) throws -> [StoredEvidence] {
        try query(
            database,
            sql: """
            SELECT evidence_id, task_id, session_id, kind, reference, summary, verified_at, source
            FROM evidence ORDER BY verified_at DESC
            """
        ) { statement in
            StoredEvidence(
                id: text(statement, 0),
                taskId: text(statement, 1),
                sessionId: optionalText(statement, 2),
                kind: text(statement, 3),
                reference: optionalText(statement, 4),
                summary: text(statement, 5),
                verifiedAt: parseDate(optionalText(statement, 6)),
                source: optionalText(statement, 7)
            )
        }
    }

    private nonisolated static func readEvents(_ database: OpaquePointer) throws -> [StoredTaskEvent] {
        try query(
            database,
            sql: """
            SELECT event_id, task_id, session_id, event_type, source, payload_json, occurred_at
            FROM events ORDER BY occurred_at DESC LIMIT 500
            """
        ) { statement in
            StoredTaskEvent(
                id: text(statement, 0),
                taskId: optionalText(statement, 1),
                sessionId: optionalText(statement, 2),
                type: text(statement, 3),
                source: text(statement, 4),
                payload: text(statement, 5),
                occurredAt: parseDate(text(statement, 6)) ?? Date.distantPast
            )
        }
    }

    private nonisolated static func query<T>(
        _ database: OpaquePointer,
        sql: String,
        transform: (OpaquePointer) -> T
    ) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw NSError(
                domain: "CodexIsland.TaskStore",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))]
            )
        }
        defer { sqlite3_finalize(statement) }

        var values: [T] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            values.append(transform(statement))
        }
        return values
    }

    private nonisolated static func text(_ statement: OpaquePointer, _ index: Int32) -> String {
        guard let value = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: value)
    }

    private nonisolated static func optionalText(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
        return text(statement, index)
    }

    private nonisolated static func parseStringArray(_ value: String) -> [String] {
        guard let data = value.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return value.isEmpty ? [] : [value]
        }
        return decoded
    }

    private nonisolated static func parseDate(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        return ISO8601DateFormatter().date(from: value)
    }
}

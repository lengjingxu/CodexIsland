import Foundation
import SQLite3
import Testing
@testable import CodexIsland

@Suite("Task board status resolution")
struct TaskBoardStatusTests {
    @Test("unloaded Codex sessions stay pending analysis")
    func unloadedSessionsStayPendingAnalysis() {
        #expect(TaskBoardStatusResolver.taskStatus(for: "notLoaded") == "inbox")
        #expect(TaskBoardStatusResolver.taskStatus(for: "idle") == "inbox")
        #expect(TaskBoardStatusResolver.sessionStatus(for: "notLoaded") == "notloaded")
    }

    @Test("runtime signals map to conservative task states")
    func runtimeSignalsMapToTaskStates() {
        #expect(TaskBoardStatusResolver.taskStatus(for: "active") == "running")
        #expect(TaskBoardStatusResolver.taskStatus(for: "waiting_user") == "waiting_user")
        #expect(TaskBoardStatusResolver.taskStatus(for: "failed") == "blocked")
        #expect(TaskBoardStatusResolver.taskStatus(for: "completed") == "verifying")
    }

    @Test("the board groups detailed statuses into four user-facing columns")
    func boardStatusGroupsCollapseDetailedStatuses() {
        #expect(TaskBoardStatusGroup.allCases.count == 4)
        #expect(TaskBoardStatusGroup.group(for: "inbox") == .todo)
        #expect(TaskBoardStatusGroup.group(for: "planning") == .todo)
        #expect(TaskBoardStatusGroup.group(for: "running") == .active)
        #expect(TaskBoardStatusGroup.group(for: "waiting_user") == .attention)
        #expect(TaskBoardStatusGroup.group(for: "verifying") == .attention)
        #expect(TaskBoardStatusGroup.group(for: "failed") == .attention)
        #expect(TaskBoardStatusGroup.group(for: "completed") == .completed)
        #expect(TaskBoardStatusGroup.group(for: "archived") == .completed)
    }

    @Test("the default board hides stale backlog but keeps active work visible")
    func defaultBoardActivityPolicy() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let old = now.addingTimeInterval(-TaskBoardActivityPolicy.recentActivityInterval - 1)
        let recent = now.addingTimeInterval(-60)
        let staleInbox = makeTask(id: "stale", projectId: "history", status: "inbox", updatedAt: old)
        let activeTask = makeTask(id: "active", projectId: "current", status: "running", updatedAt: old)
        let recentCompleted = makeTask(id: "recent", projectId: "recent", status: "completed", updatedAt: recent)
        let archivedTask = makeTask(id: "archived", projectId: "archive", status: "archived", updatedAt: recent)

        #expect(!TaskBoardActivityPolicy.isVisibleByDefault(task: staleInbox, sessions: [], now: now))
        #expect(TaskBoardActivityPolicy.isVisibleByDefault(task: activeTask, sessions: [], now: now))
        #expect(TaskBoardActivityPolicy.isVisibleByDefault(task: recentCompleted, sessions: [], now: now))
        #expect(!TaskBoardActivityPolicy.isVisibleByDefault(task: archivedTask, sessions: [], now: now))
    }

    @Test("a recent task session keeps its historical task project discoverable")
    func recentSessionKeepsProjectVisible() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let old = now.addingTimeInterval(-TaskBoardActivityPolicy.recentActivityInterval - 1)
        let task = makeTask(id: "history-task", projectId: "recent-project", status: "completed", updatedAt: old)
        let session = StoredTaskSession(
            id: "session-history",
            codexThreadId: "thread-history",
            projectId: "recent-project",
            taskId: task.id,
            role: "implementation",
            status: "completed",
            title: "最近补充证据",
            workspace: "/tmp/recent-project",
            deepLink: "codex://threads/thread-history",
            summary: nil,
            lastEventAt: now.addingTimeInterval(-60),
            relation: "execution",
            isPrimary: true
        )

        #expect(TaskBoardActivityPolicy.isVisibleByDefault(task: task, sessions: [session], now: now))
        #expect(TaskBoardActivityPolicy.activeProjectIDs(tasks: [task], sessions: [session], now: now) == ["recent-project"])
    }

    @Test("legacy imported planning tasks are reclassified")
    func legacyImportedPlanningTasksAreReclassified() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexIslandTaskBoardTests-\(UUID().uuidString)")
        let databaseURL = directory.appendingPathComponent("tasks.sqlite3")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let thread = CodexThreadSummary(
            id: "thread-status-test",
            preview: "历史任务",
            cwd: "/tmp/CodexIslandStatusTestProject",
            status: "notLoaded"
        )
        let firstReport = try TaskBoardBootstrapper.importActiveThreads(
            [thread],
            managerSessionId: nil,
            managerProjectPath: "/tmp/CodexIslandManagerProject",
            databaseURL: databaseURL,
            force: true
        )
        #expect(firstReport.importedTasks == 1)
        #expect(readText(databaseURL: databaseURL, sql: "SELECT status FROM tasks LIMIT 1") == "inbox")

        try execute(databaseURL: databaseURL, sql: "UPDATE tasks SET status = 'planning';")
        let secondReport = try TaskBoardBootstrapper.importActiveThreads(
            [thread],
            managerSessionId: nil,
            managerProjectPath: "/tmp/CodexIslandManagerProject",
            databaseURL: databaseURL,
            force: true
        )

        #expect(secondReport.reclassifiedTasks == 1)
        #expect(readText(databaseURL: databaseURL, sql: "SELECT status FROM tasks LIMIT 1") == "inbox")
    }

    private func execute(databaseURL: URL, sql: String) throws {
        var database: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let database else {
            throw TestError.databaseOpen
        }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw TestError.databaseQuery
        }
    }

    private func readText(databaseURL: URL, sql: String) -> String? {
        var database: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let database else {
            return nil
        }
        defer { sqlite3_close(database) }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let value = sqlite3_column_text(statement, 0) else {
            return nil
        }
        return String(cString: value)
    }

    private func makeTask(id: String, projectId: String, status: String, updatedAt: Date) -> StoredTask {
        StoredTask(
            id: id,
            projectId: projectId,
            projectName: projectId,
            title: id,
            goal: "验证看板展示",
            status: status,
            priority: "normal",
            acceptanceCriteria: [],
            result: nil,
            nextAction: nil,
            updatedAt: updatedAt,
            sessionCount: 0
        )
    }
}

private enum TestError: Error {
    case databaseOpen
    case databaseQuery
}

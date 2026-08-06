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
}

private enum TestError: Error {
    case databaseOpen
    case databaseQuery
}

import Foundation
import Testing
@testable import CodexIsland

@Suite("Task board event synchronization")
struct TaskBoardSyncTests {
    @Test("imports an event once and acknowledges a manager analysis batch")
    func analysisBatchUsesEventCursorAndDoesNotRepeatOnPolling() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexIslandSyncTests-\(UUID().uuidString)", isDirectory: true)
        let databaseURL = directory.appendingPathComponent("tasks.sqlite3")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let thread = CodexThreadSummary(
            id: "thread-sync-test",
            preview: "同步测试任务",
            cwd: "/tmp/CodexIslandSyncProject",
            status: "notLoaded"
        )
        _ = try TaskBoardBootstrapper.importActiveThreads(
            [thread],
            managerSessionId: "manager-thread",
            managerProjectPath: "/tmp/CodexIslandManagerProject",
            databaseURL: databaseURL,
            force: true
        )

        let first = try TaskBoardSyncStore.enqueueAnalysis(
            trigger: .initialStartup,
            managerSessionId: "manager-thread",
            databaseURL: databaseURL
        )
        #expect(first != nil)
        #expect(first?.taskIds.count == 1)
        #expect(first?.eventIds.count == 1)

        let duplicateWhileActive = try TaskBoardSyncStore.enqueueAnalysis(
            trigger: .sessionChanged,
            managerSessionId: "manager-thread",
            databaseURL: databaseURL
        )
        #expect(duplicateWhileActive == nil)

        guard let first else { return }
        try TaskBoardSyncStore.markAnalysisDispatching(runId: first.runId, databaseURL: databaseURL)
        try TaskBoardSyncStore.markAnalysisSent(
            runId: first.runId,
            turnId: "turn-sync-test",
            databaseURL: databaseURL
        )
        try TaskBoardSyncStore.markAnalysisAcknowledged(runId: first.runId, databaseURL: databaseURL)

        let afterAcknowledgement = try TaskBoardSyncStore.enqueueAnalysis(
            trigger: .sessionChanged,
            managerSessionId: "manager-thread",
            databaseURL: databaseURL
        )
        #expect(afterAcknowledgement == nil)
    }
}

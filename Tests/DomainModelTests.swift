import Testing
import Foundation
@testable import CodexIsland

@Suite("CodexIsland domain boundaries")
struct DomainModelTests {
    @Test("Task and Codex Thread use different identifiers")
    func taskAndCodexThreadUseDifferentIdentifiers() {
        let task = StoredTask(
            id: "task_123",
            projectId: "project_demo",
            projectName: "Demo",
            title: "任务",
            goal: "完成目标",
            status: "running",
            priority: "normal",
            acceptanceCriteria: ["通过测试"],
            result: nil,
            nextAction: "继续实现",
            updatedAt: Date(),
            sessionCount: 1
        )
        let session = StoredTaskSession(
            id: "session_123",
            codexThreadId: "thread_456",
            projectId: "project_demo",
            taskId: task.id,
            role: "implementation",
            status: "active",
            title: "实现会话",
            workspace: "/tmp/demo",
            deepLink: "codex://threads/thread_456",
            summary: nil,
            lastEventAt: Date(),
            relation: "execution",
            isPrimary: true
        )

        #expect(task.id != session.codexThreadId)
        #expect(session.taskId == task.id)
        #expect(session.deepLink.hasPrefix("codex://threads/"))
    }

    @Test("Thread summary builds Codex deep link")
    func threadSummaryBuildsCodexDeepLink() {
        let summary = CodexThreadSummary(
            id: "thread_789",
            preview: "历史任务",
            cwd: "/work/project"
        )
        #expect(summary.deepLink?.absoluteString == "codex://threads/thread_789")
        #expect(summary.workspaceName == "project")
    }
}

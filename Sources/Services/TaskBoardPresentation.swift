import Foundation

/// The small set of states that the task board presents as columns and
/// filters. The persisted task status remains more precise; this is only a
/// user-facing grouping.
public enum TaskBoardStatusGroup: String, CaseIterable, Identifiable, Sendable {
    case todo
    case active
    case attention
    case completed

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .todo: return "待开始"
        case .active: return "进行中"
        case .attention: return "需关注"
        case .completed: return "已结束"
        }
    }

    public var representativeStatus: String {
        switch self {
        case .todo: return "inbox"
        case .active: return "running"
        case .attention: return "blocked"
        case .completed: return "completed"
        }
    }

    public var statuses: Set<String> {
        switch self {
        case .todo:
            return ["inbox", "planning"]
        case .active:
            return ["running", "active", "executing"]
        case .attention:
            return ["waiting_user", "blocked", "verifying", "partial", "failed"]
        case .completed:
            return ["completed", "cancelled", "archived"]
        }
    }

    public func contains(_ status: String) -> Bool {
        statuses.contains(Self.normalized(status))
    }

    public static func group(for status: String) -> Self {
        let normalizedStatus = normalized(status)
        return allCases.first(where: { $0.statuses.contains(normalizedStatus) }) ?? .attention
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Keeps the board focused on work that still matters while preserving a
/// deliberate way to inspect the complete historical record.
public enum TaskBoardActivityPolicy {
    public static let recentActivityInterval: TimeInterval = 30 * 24 * 60 * 60

    public static func isVisibleByDefault(
        task: StoredTask,
        sessions: [StoredTaskSession],
        now: Date,
        recentActivityInterval: TimeInterval = Self.recentActivityInterval
    ) -> Bool {
        let normalizedStatus = task.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedStatus != "archived" else { return false }

        let group = TaskBoardStatusGroup.group(for: normalizedStatus)
        if group == .active || group == .attention {
            return true
        }

        let cutoff = now.addingTimeInterval(-recentActivityInterval)
        if task.updatedAt >= cutoff {
            return true
        }

        return sessions.contains { session in
            session.taskId == task.id &&
                session.lastEventAt.map { $0 >= cutoff } == true
        }
    }

    public static func activeProjectIDs(
        tasks: [StoredTask],
        sessions: [StoredTaskSession],
        now: Date,
        recentActivityInterval: TimeInterval = Self.recentActivityInterval
    ) -> Set<String> {
        Set(
            tasks
                .filter {
                    isVisibleByDefault(
                        task: $0,
                        sessions: sessions,
                        now: now,
                        recentActivityInterval: recentActivityInterval
                    )
                }
                .map(\.projectId)
        )
    }
}

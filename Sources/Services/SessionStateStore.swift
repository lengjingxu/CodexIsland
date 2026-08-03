import Foundation
import Combine
import AppKit

public enum DisplayTargetMode: String, CaseIterable, Identifiable, Codable {
    case builtIn = "builtIn"
    case activeMouse = "activeMouse"
    case primaryScreen = "primaryScreen"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .builtIn: return "MacBook 刘海/内建屏"
        case .activeMouse: return "跟随鼠标所在屏幕"
        case .primaryScreen: return "主菜单栏显示器"
        }
    }
}

public struct CPAAccountQuota: Identifiable, Codable {
    public var id: String { name }
    public let name: String
    public let provider: String
    public let status: String // active, cooling_down, disabled
    public let planType: String // pro, plus, free
    public let subscriptionUntil: String?
    public let cooldownUntil: String?
    public let quotaRemainingPercent: Double
    public let successCount: Int
    public let failedCount: Int
    public let reset5hTimestamp: Double?
}

public struct UserUsageItem: Identifiable, Codable {
    public var id: String { apiKey }
    public let apiKey: String
    public let successCount: Int
    public let failedCount: Int
    public let totalTokens: Int
}

public struct TaskProgressState: Identifiable, Equatable {
    public var id: String { sessionId }
    public var sessionId: String
    public var agent: String
    public var taskName: String
    public var currentStep: String
    public var status: String // thinking, executing, plan, completed, error
    public var previewMessage: String
    public var workspaceName: String
    public var isPlanMode: Bool
    public var timestamp: Date
    public var completedAt: Date?
}

public struct PendingApproval: Identifiable, Equatable {
    public var id: String { requestId }
    public let requestId: String
    public let sessionId: String
    public let agent: String
    public let toolName: String
    public let riskLevel: String // low, medium, high
    public let toolArgsSummary: String
    public let continuationHandler: (Bool) -> Void

    public static func == (lhs: PendingApproval, rhs: PendingApproval) -> Bool {
        lhs.requestId == rhs.requestId
    }
}

@MainActor
public final class SessionStateStore: ObservableObject {
    public static let shared = SessionStateStore()

    // CPA 代理中转节点真实账号与 Key 状态
    @Published public var accountsQuota: [CPAAccountQuota] = []
    @Published public var userUsages: [UserUsageItem] = []
    @Published public var activeAccountEmail: String = "user@example.com"
    @Published public var activePlanType: String = "Pro"
    @Published public var usedPercent: Int = 10
    @Published public var remainingPercent: Int = 90
    @Published public var nextResetCountdownText: String = "4天 20小时 33分"
    @Published public var totalCPASuccessRequests: Int = 0
    @Published public var isCPAOnline: Bool = true

    // 多显示器定位模式
    @Published public var displayTargetMode: DisplayTargetMode = .builtIn

    // Codex Hook / App 交互任务列表
    @Published public var activeTasks: [TaskProgressState] = []
    @Published public var pendingApproval: PendingApproval? = nil
    @Published public var isExpanded: Bool = false
    @Published public var showSettings: Bool = false

    private var cleanupTimer: Timer?

    private init() {
        startCleanupTimer()
    }

    private func startCleanupTimer() {
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.cleanupStaleCompletedTasks()
            }
        }
    }

    public func updateTaskProgress(_ task: TaskProgressState) {
        var updatedTask = task
        if updatedTask.status == "completed" || updatedTask.status == "stop" {
            updatedTask.completedAt = Date()
        }

        if let idx = self.activeTasks.firstIndex(where: { $0.sessionId == task.sessionId }) {
            self.activeTasks[idx] = updatedTask
        } else {
            self.activeTasks.insert(updatedTask, at: 0)
        }
    }

    public func cleanupStaleCompletedTasks() {
        let now = Date()
        self.activeTasks.removeAll { task in
            if let finished = task.completedAt {
                return now.timeIntervalSince(finished) > 30.0 // 已完成任务超过 30 秒自动清理平滑淡出
            }
            return false
        }
    }

    public func removeTask(sessionId: String) {
        self.activeTasks.removeAll { $0.sessionId == sessionId }
    }

    public func setPendingApproval(_ approval: PendingApproval) {
        self.pendingApproval = approval
        self.isExpanded = true
    }

    public func resolveApproval(approved: Bool) {
        guard let approval = pendingApproval else { return }
        approval.continuationHandler(approved)
        self.pendingApproval = nil
    }

    public func updateCPAStats(accounts: [CPAAccountQuota], users: [UserUsageItem], whamUsage: [String: Any]?) {
        self.accountsQuota = accounts
        self.userUsages = users
        self.totalCPASuccessRequests = accounts.reduce(0) { $0 + $1.successCount }

        if let wham = whamUsage {
            if let email = wham["email"] as? String {
                self.activeAccountEmail = email
            }
            if let plan = wham["plan_type"] as? String {
                self.activePlanType = plan.capitalized
            }

            // 提取 rate_limit.primary_window 中的 used_percent 与重置时间
            if let rateLimit = wham["rate_limit"] as? [String: Any],
               let primaryWindow = rateLimit["primary_window"] as? [String: Any] {
                
                let used = primaryWindow["used_percent"] as? Int ?? 0
                self.usedPercent = used
                self.remainingPercent = max(0, 100 - used)

                if let resetAfterSeconds = primaryWindow["reset_after_seconds"] as? Int {
                    let days = resetAfterSeconds / 86400
                    let hours = (resetAfterSeconds % 86400) / 3600
                    let mins = (resetAfterSeconds % 3600) / 60
                    if days > 0 {
                        self.nextResetCountdownText = "\(days)天 \(hours)小时 \(mins)分"
                    } else {
                        self.nextResetCountdownText = "\(hours)小时 \(mins)分"
                    }
                } else if let resetAtTs = primaryWindow["reset_at"] as? Double {
                    let diff = Int(resetAtTs - Date().timeIntervalSince1970)
                    if diff > 0 {
                        let days = diff / 86400
                        let hours = (diff % 86400) / 3600
                        let mins = (diff % 3600) / 60
                        self.nextResetCountdownText = "\(days)天 \(hours)小时 \(mins)分"
                    }
                }
            }
        }
    }
}

import Foundation

/// Maps Codex runtime signals to the smallest task status that the signal can
/// prove. A thread that is not loaded is not evidence that the task is being
/// planned; it remains in the inbox until the manager Agent analyzes it.
public enum TaskBoardStatusResolver {
    public static func taskStatus(for threadStatus: String) -> String {
        switch normalized(threadStatus) {
        case "active", "running", "in_progress", "thinking", "executing", "processing":
            return "running"
        case "waiting", "waiting_user", "approvalrequired", "approval_required":
            return "waiting_user"
        case "error", "failed":
            return "blocked"
        case "completed", "stop", "stopped":
            return "verifying"
        case "notloaded", "not_loaded", "idle", "unknown", "":
            return "inbox"
        default:
            return "inbox"
        }
    }

    public static func sessionStatus(for threadStatus: String) -> String {
        switch normalized(threadStatus) {
        case "active", "running", "in_progress", "thinking", "executing", "processing":
            return "active"
        case "waiting", "waiting_user":
            return "waiting"
        case "error", "failed":
            return "error"
        case "completed", "stop", "stopped":
            return "completed"
        case "notloaded", "not_loaded":
            return "notloaded"
        case "idle":
            return "idle"
        case "", "unknown":
            return "unknown"
        default:
            return normalized(threadStatus)
        }
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

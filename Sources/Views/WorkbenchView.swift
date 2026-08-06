import AppKit
import SwiftUI

public enum WorkbenchSection: String, CaseIterable, Identifiable, Hashable {
    case agent
    case tasks
    case sessions

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .agent: return "管家 Agent"
        case .tasks: return "任务看板"
        case .sessions: return "Codex 会话"
        }
    }

    public var subtitle: String {
        switch self {
        case .agent: return "需求、进度和语音入口"
        case .tasks: return "跨项目目标与证据"
        case .sessions: return "只读详情，跳转原生 Codex"
        }
    }

    public var icon: String {
        switch self {
        case .agent: return "bubble.left.and.bubble.right.fill"
        case .tasks: return "rectangle.3.group.fill"
        case .sessions: return "terminal.fill"
        }
    }
}

@MainActor
public struct WorkbenchView: View {
    @ObservedObject private var taskStore: TaskStoreReader
    @State private var selectedSection: WorkbenchSection

    public init(
        initialSection: WorkbenchSection = .agent,
        taskStore: TaskStoreReader? = nil
    ) {
        self.taskStore = taskStore ?? TaskStoreReader.shared
        _selectedSection = State(initialValue: initialSection)
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: $selectedSection) {
                Section("工作台") {
                    ForEach(WorkbenchSection.allCases) { section in
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(section.title)
                                Text(section.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: section.icon)
                                .foregroundStyle(section == .agent ? .blue : .secondary)
                        }
                        .tag(section)
                    }
                }

                Section("数据状态") {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(taskStoreStateColor)
                            .frame(width: 8, height: 8)
                        Text(taskStoreStateTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    if let lastUpdated = taskStore.lastUpdated {
                        Text("同步于 \(WorkbenchFormatters.time(lastUpdated))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("CodexIsland")
        } detail: {
            Group {
                switch selectedSection {
                case .agent:
                    AgentChatView(store: AgentChatStore.shared)
                case .tasks:
                    TaskBoardView(taskStore: taskStore)
                case .sessions:
                    TaskSessionBoardView(taskStore: taskStore)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    taskStore.refresh()
                } label: {
                    Label("刷新任务数据", systemImage: "arrow.clockwise")
                }
                .help("从本机任务数据库重新读取")

                Button {
                    WorkbenchWindowManager.shared.close()
                } label: {
                    Label("关闭工作台", systemImage: "xmark")
                }
            }
        }
        .onAppear {
            taskStore.startAutoRefresh()
        }
        .onDisappear {
            taskStore.stopAutoRefresh()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .codexIslandWorkbenchSelectSection
        )) { notification in
            if let section = notification.object as? WorkbenchSection {
                selectedSection = section
            }
        }
    }

    private var taskStoreStateTitle: String {
        switch taskStore.state {
        case .idle: return "尚未同步"
        case .loading: return "读取中"
        case .ready: return "任务库可用"
        case .unavailable: return "任务库不可用"
        }
    }

    private var taskStoreStateColor: Color {
        switch taskStore.state {
        case .ready: return .green
        case .loading: return .orange
        case .unavailable: return .red
        case .idle: return .secondary
        }
    }
}

private struct AgentEntryPlaceholderView: View {
    var body: some View {
        ContentUnavailableView {
            Label("管家 Agent 对话", systemImage: "bubble.left.and.bubble.right.fill")
        } description: {
            Text("对话界面将在工作台内承载文本和语音交互。任务内 Codex 对话仍通过原生 Codex 打开。")
        } actions: {
            Text("当前阶段先完成任务与会话只读工作台。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

public struct TaskBoardView: View {
    @ObservedObject var taskStore: TaskStoreReader
    @State private var searchText = ""
    @State private var projectFilter = "all"
    @State private var statusFilter = "all"
    @State private var showHistory = false
    @State private var selectedTaskID: String?
    @State private var isRequestingAnalysis = false
    @State private var analysisRequestMessage: String?

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "rectangle.3.group.fill")
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("任务看板")
                        .font(.title2.weight(.semibold))
                    Text("Task 与 Codex TaskSession 分开管理")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if taskStore.tasks.contains(where: { $0.status == "inbox" }) {
                    Button {
                        requestTaskBoardAnalysis()
                    } label: {
                        if isRequestingAnalysis {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("让管家分析", systemImage: "sparkles")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isRequestingAnalysis)
                    .help("把待分析任务交给固定管家 Agent；不会向任务内 Codex 会话发送消息")
                }
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(filteredTasks.count) 项")
                        .font(.caption.weight(.medium))
                    Text("\(projectGroups.count) 个项目")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 14)

            HStack(spacing: 8) {
                TextField("搜索任务、目标或结果", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                Picker("项目", selection: $projectFilter) {
                    Text(showHistory ? "所有项目" : "活跃项目").tag("all")
                    ForEach(projectOptions) { project in
                        Text(project.name).tag(project.id)
                    }
                }
                .frame(width: 150)
                Picker("状态", selection: $statusFilter) {
                    Text("所有状态").tag("all")
                    ForEach(TaskBoardStatusGroup.allCases) { group in
                        Text(group.title).tag(group.rawValue)
                    }
                }
                .frame(width: 145)
                Toggle("显示历史", isOn: $showHistory)
                    .toggleStyle(.checkbox)
                    .help("显示长期未活动的已完成、已取消和已归档任务")
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 12)

            if let analysisRequestMessage {
                Text(analysisRequestMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 10)
            }

            Divider()

            if case .unavailable(let message) = taskStore.state {
                UnavailableTaskStoreView(message: message)
            } else if filteredTasks.isEmpty {
                ContentUnavailableView(
                    "没有匹配任务",
                    systemImage: "checklist",
                    description: Text("任务由管家 Agent 工具写入本机任务库；这里不提供任务内聊天输入。")
                )
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        ForEach(projectGroups) { group in
                            ProjectKanbanSection(
                                group: group,
                                statusGroups: visibleStatusGroups,
                                onSelect: { task in
                                    selectedTaskID = task.id
                                }
                            )
                        }
                    }
                    .padding(22)
                }
            }
        }
        .sheet(item: selectedTaskBinding, onDismiss: {
            selectedTaskID = nil
        }) { task in
            TaskDetailView(task: task, taskStore: taskStore)
                .frame(minWidth: 760, minHeight: 620)
        }
        .onChange(of: showHistory) { _, _ in
            if projectFilter != "all" && !projectOptions.contains(where: { $0.id == projectFilter }) {
                projectFilter = "all"
            }
        }
    }

    private var filteredTasks: [StoredTask] {
        activityScopedTasks.filter { task in
            let matchesProject = projectFilter == "all" || task.projectId == projectFilter
            let matchesStatus = statusFilter == "all" ||
                TaskBoardStatusGroup(rawValue: statusFilter)?.contains(task.status) == true
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchesSearch = query.isEmpty || [
                task.title, task.goal, task.projectName, task.result ?? "", task.nextAction ?? ""
            ].joined(separator: " ").localizedCaseInsensitiveContains(query)
            return matchesProject && matchesStatus && matchesSearch
        }
    }

    private var activityScopedTasks: [StoredTask] {
        guard !showHistory else { return taskStore.tasks }
        return taskStore.tasks.filter { task in
            TaskBoardActivityPolicy.isVisibleByDefault(
                task: task,
                sessions: taskStore.sessions,
                now: Date()
            )
        }
    }

    private var visibleStatusGroups: [TaskBoardStatusGroup] {
        guard let selectedGroup = TaskBoardStatusGroup(rawValue: statusFilter) else {
            return TaskBoardStatusGroup.allCases
        }
        return [selectedGroup]
    }

    private var projectOptions: [StoredProject] {
        let visibleProjectIDs = Set(activityScopedTasks.map(\.projectId))
        return taskStore.projects
            .filter { visibleProjectIDs.contains($0.id) }
            .sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
    }

    private var projectGroups: [TaskProjectGroup] {
        Dictionary(grouping: filteredTasks, by: \.projectId)
            .compactMap { projectId, tasks in
                guard let firstTask = tasks.first else { return nil }
                return TaskProjectGroup(
                    id: projectId,
                    name: firstTask.projectName.isEmpty ? projectId : firstTask.projectName,
                    tasks: tasks.sorted { $0.updatedAt > $1.updatedAt }
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var selectedTaskBinding: Binding<StoredTask?> {
        Binding(
            get: { taskStore.tasks.first(where: { $0.id == selectedTaskID }) },
            set: { selectedTaskID = $0?.id }
        )
    }

    private func requestTaskBoardAnalysis() {
        guard !isRequestingAnalysis else { return }
        isRequestingAnalysis = true
        analysisRequestMessage = nil
        Task { @MainActor in
            do {
                try await CodexAppServerClient.shared.requestTaskBoardAnalysis()
                analysisRequestMessage = "已通知管家 Agent 分析待分析任务；结果会回写到看板。"
            } catch {
                analysisRequestMessage = "分析请求未发送：\(error.localizedDescription)"
            }
            isRequestingAnalysis = false
        }
    }
}

private struct TaskProjectGroup: Identifiable {
    let id: String
    let name: String
    let tasks: [StoredTask]
}

private struct ProjectKanbanSection: View {
    let group: TaskProjectGroup
    let statusGroups: [TaskBoardStatusGroup]
    let onSelect: (StoredTask) -> Void

    private var runningCount: Int {
        group.tasks.filter { ["running", "active", "executing"].contains($0.status.lowercased()) }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill")
                    .foregroundStyle(.blue)
                Text(group.name)
                    .font(.headline)
                Text("\(group.tasks.count) 项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if runningCount > 0 {
                    Text("\(runningCount) 个进行中")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
                Spacer()
            }

            ScrollView(.horizontal, showsIndicators: true) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(statusGroups) { statusGroup in
                        KanbanStatusColumn(
                            statusGroup: statusGroup,
                            tasks: group.tasks.filter { statusGroup.contains($0.status) },
                            onSelect: onSelect
                        )
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

private struct KanbanStatusColumn: View {
    let statusGroup: TaskBoardStatusGroup
    let tasks: [StoredTask]
    let onSelect: (StoredTask) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(WorkbenchFormatters.statusColor(statusGroup.representativeStatus))
                    .frame(width: 8, height: 8)
                Text(statusGroup.title)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(tasks.count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            if tasks.isEmpty {
                Text("暂无任务")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 74, alignment: .center)
            } else {
                ForEach(tasks) { task in
                    Button {
                        onSelect(task)
                    } label: {
                        KanbanTaskCard(task: task)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .frame(width: 258, alignment: .topLeading)
        .background(.thinMaterial)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

private struct KanbanTaskCard: View {
    let task: StoredTask

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text(task.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                WorkbenchStatusBadge(status: task.status)
            }

            Text(task.goal)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)

            if let nextAction = task.nextAction,
               !nextAction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(nextAction)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }

            HStack(spacing: 7) {
                Label("\(task.sessionCount)", systemImage: "terminal")
                Spacer()
                Text(WorkbenchFormatters.time(task.updatedAt))
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Color.secondary.opacity(0.09))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.secondary.opacity(0.12), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }
}

public struct TaskDetailView: View {
    let task: StoredTask
    @ObservedObject var taskStore: TaskStoreReader
    @Environment(\.dismiss) private var dismiss
    @State private var selectedSession: StoredTaskSession?

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Label("返回任务列表", systemImage: "chevron.left")
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                }

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(task.title)
                            .font(.title2.weight(.semibold))
                        Label(task.projectName, systemImage: "folder")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    WorkbenchStatusBadge(status: task.status)
                }

                TaskDetailSection(title: "目标", icon: "scope") {
                    Text(task.goal)
                        .textSelection(.enabled)
                }

                if !task.acceptanceCriteria.isEmpty {
                    TaskDetailSection(title: "验收条件", icon: "checkmark.seal") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(task.acceptanceCriteria.enumerated()), id: \.offset) { index, criterion in
                                Label(criterion, systemImage: "circle")
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .alignmentGuide(.leading) { _ in 0 }
                                    .overlay(alignment: .leading) {
                                        Text("\(index + 1)")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.secondary)
                                            .offset(x: -20)
                                    }
                                    .padding(.leading, 20)
                            }
                        }
                    }
                }

                HStack(alignment: .top, spacing: 18) {
                    TaskFact(title: "当前结果", value: task.result ?? "尚未记录")
                    TaskFact(title: "下一步", value: task.nextAction ?? "由管家 Agent 汇总")
                }

                TaskDetailSection(title: "状态依据", icon: "checkmark.shield") {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(task.statusReason ?? "尚未记录状态判断依据")
                        Text("来源：\(task.statusSource) · revision \(task.revision)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let analyzedAt = task.lastAnalyzedAt {
                            Text("最近分析：\(WorkbenchFormatters.time(analyzedAt))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .textSelection(.enabled)
                }

                TaskDetailSection(title: "关联 Codex 会话", icon: "terminal") {
                    if taskSessions.isEmpty {
                        Text("尚未关联任务内 Codex 会话")
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(taskSessions) { session in
                                Button {
                                    selectedSession = session
                                } label: {
                                    SessionSummaryRow(session: session)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                TaskDetailSection(title: "证据", icon: "doc.text.magnifyingglass") {
                    if evidence.isEmpty {
                        Text("还没有验收证据；任务不能仅凭会话结束标记为完成。")
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(evidence) { item in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(item.kind.uppercased())
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.blue)
                                        Spacer()
                                        if let verifiedAt = item.verifiedAt {
                                            Text(WorkbenchFormatters.time(verifiedAt))
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    Text(item.summary)
                                    if let reference = item.reference, !reference.isEmpty {
                                        Text(reference)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                    }
                                }
                                .padding(10)
                                .background(Color.secondary.opacity(0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }

                TaskDetailSection(title: "时间线", icon: "clock.arrow.circlepath") {
                    if events.isEmpty {
                        Text("尚无事件记录")
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(events) { event in
                                HStack(alignment: .top, spacing: 10) {
                                    Circle()
                                        .fill(Color.secondary)
                                        .frame(width: 7, height: 7)
                                        .padding(.top, 5)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(event.type)
                                            .font(.subheadline.weight(.medium))
                                        Text("\(event.source) · \(WorkbenchFormatters.time(event.occurredAt))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if event.payload != "{}" {
                                            Text(event.payload)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(2)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(28)
        }
        .sheet(item: $selectedSession) { session in
            SessionDetailView(session: session, task: task)
                .frame(minWidth: 680, minHeight: 540)
        }
    }

    private var taskSessions: [StoredTaskSession] {
        taskStore.sessions.filter { session in
            session.taskId == task.id || taskStore.sessions(for: task.id).contains(session)
        }
    }

    private var evidence: [StoredEvidence] { taskStore.evidence(for: task.id) }
    private var events: [StoredTaskEvent] { taskStore.events(for: task.id).prefix(80).map { $0 } }
}

private struct TaskDetailSection<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.headline)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct TaskFact: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SessionSummaryRow: View {
    let session: StoredTaskSession

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal.fill")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title.isEmpty ? session.codexThreadId : session.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(session.role) · \(session.status) · Thread \(session.codexThreadId)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "arrow.up.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.blue)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

public struct TaskSessionBoardView: View {
    @ObservedObject var taskStore: TaskStoreReader
    @State private var searchText = ""
    @State private var selectedSession: StoredTaskSession?

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Codex 会话", systemImage: "terminal.fill")
                        .font(.title2.weight(.semibold))
                    Text("只读查看任务会话；完整代码对话在原生 Codex 中继续")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(filteredSessions.count) 个")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 12)

            TextField("搜索标题、Thread ID 或工作目录", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 22)
                .padding(.bottom, 12)

            Divider()

            if filteredSessions.isEmpty {
                ContentUnavailableView(
                    "没有任务会话",
                    systemImage: "terminal",
                    description: Text("任务会话由 Agent 工具关联，AgentConversation 与 TaskSession 不会混用。")
                )
            } else {
                List(filteredSessions) { session in
                    Button {
                        selectedSession = session
                    } label: {
                        SessionSummaryRow(session: session)
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                }
                .listStyle(.inset)
            }
        }
        .sheet(item: $selectedSession) { session in
            SessionDetailView(session: session, task: task(for: session))
                .frame(minWidth: 680, minHeight: 540)
        }
    }

    private var filteredSessions: [StoredTaskSession] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return taskStore.sessions }
        return taskStore.sessions.filter { session in
            [session.title, session.codexThreadId, session.workspace, session.role]
                .joined(separator: " ")
                .localizedCaseInsensitiveContains(query)
        }
    }

    private func task(for session: StoredTaskSession) -> StoredTask? {
        guard let taskId = session.taskId else { return nil }
        return taskStore.task(id: taskId)
    }
}

public struct SessionDetailView: View {
    let session: StoredTaskSession
    let task: StoredTask?
    @State private var openError: String?

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(session.title.isEmpty ? "Codex 任务会话" : session.title)
                            .font(.title2.weight(.semibold))
                        Text("任务内会话只读详情")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    WorkbenchStatusBadge(status: session.status)
                }

                if let task {
                    Label("所属任务：\(task.title)", systemImage: "checklist")
                        .font(.subheadline)
                }

                VStack(alignment: .leading, spacing: 10) {
                    SessionFact(label: "Codex Thread ID", value: session.codexThreadId)
                    SessionFact(label: "项目", value: session.projectId)
                    SessionFact(label: "角色", value: session.role)
                    SessionFact(label: "工作目录", value: session.workspace.isEmpty ? "未记录" : session.workspace)
                    SessionFact(label: "最近事件", value: session.lastEventAt.map(WorkbenchFormatters.time) ?? "未记录")
                }

                if let summary = session.summary, !summary.isEmpty {
                    TaskDetailSection(title: "最近输出摘要", icon: "text.alignleft") {
                        Text(summary)
                            .textSelection(.enabled)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("原生 Codex")
                        .font(.headline)
                    Text("CodexIsland 不复制任务内聊天，也不提供任务消息输入。点击下面的按钮进入 Codex 原生界面。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button {
                        openCodex()
                    } label: {
                        Label("在 Codex 中打开", systemImage: "arrow.up.right.square.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .padding(14)
                .background(Color.accentColor.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .padding(28)
        }
        .alert("无法打开 Codex", isPresented: openErrorBinding) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(openError ?? "未知原因")
        }
    }

    private var deepLink: URL? {
        let value = session.deepLink.isEmpty
            ? "codex://threads/\(session.codexThreadId)"
            : session.deepLink
        guard let url = URL(string: value), url.scheme == "codex" else { return nil }
        return url
    }

    private func openCodex() {
        guard let url = deepLink else {
            openError = "会话没有有效的 codex://threads/<id> 深链接。Thread ID：\(session.codexThreadId)"
            return
        }
        guard NSWorkspace.shared.open(url) else {
            openError = "系统未能打开原生 Codex。请确认 Codex 已安装，或手动使用 Thread ID：\(session.codexThreadId)"
            return
        }
    }

    private var openErrorBinding: Binding<Bool> {
        Binding(
            get: { openError != nil },
            set: { if !$0 { openError = nil } }
        )
    }
}

private struct SessionFact: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 120, alignment: .leading)
            Text(value)
                .font(.callout.monospaced())
                .textSelection(.enabled)
            Spacer()
        }
    }
}

public struct WorkbenchStatusBadge: View {
    let status: String

    public var body: some View {
        Text(WorkbenchFormatters.status(status))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(WorkbenchFormatters.statusColor(status))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(WorkbenchFormatters.statusColor(status).opacity(0.12))
            .clipShape(Capsule())
    }
}

private struct UnavailableTaskStoreView: View {
    let message: String

    var body: some View {
        ContentUnavailableView(
            "任务库不可用",
            systemImage: "externaldrive.badge.xmark",
            description: Text("不会使用过期缓存推断任务状态。\n\(message)")
        )
    }
}

public enum WorkbenchFormatters {
    public static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    public static func status(_ value: String) -> String {
        switch value.lowercased() {
        case "inbox": return "待分析"
        case "planning": return "规划中"
        case "running", "active", "executing": return "进行中"
        case "waiting_user": return "等待确认"
        case "blocked": return "阻塞"
        case "verifying": return "验收中"
        case "completed": return "已完成"
        case "partial": return "部分完成"
        case "failed": return "失败"
        case "cancelled": return "已取消"
        case "archived": return "已归档"
        default: return value.isEmpty ? "未知" : value
        }
    }

    public static func statusColor(_ value: String) -> Color {
        switch value.lowercased() {
        case "running", "active", "executing": return .blue
        case "completed": return .green
        case "blocked", "failed": return .red
        case "verifying", "waiting_user": return .orange
        case "partial": return .yellow
        case "cancelled", "archived": return .secondary
        default: return .secondary
        }
    }
}

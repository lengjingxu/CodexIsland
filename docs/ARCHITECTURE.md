# CodexIsland 系统架构

## 1. 分层职责

```mermaid
flowchart TD
    U[用户] --> DI[灵动岛快速入口]
    DI --> I[CodexIsland 独立工作台]
    I --> AC[AgentChatTransport]
    AC --> AS[Codex App Server]
    AS --> M[指定的管家 Agent 会话]

    M --> AT[agent 工具和 Skill]
    AT --> DB[(SQLite 任务库)]
    DB --> O[analysis_runs + agent_sync_outbox]
    O --> M

    I --> R[只读 TaskStore Reader]
    R --> DB
    I --> SR[CodexSessionReader]
    SR --> AS
    I --> DL[codex://threads/<id>]
    DL --> C[原生 Codex]
```

CodexIsland 的界面层必须保持三面分离：

- `DynamicIslandSurface`：常驻和轻量展开，只显示摘要和快捷动作。
- `WorkbenchSurface`：独立窗口，显示 Agent 对话、任务看板和详情。
- `CodexSurface`：原生 Codex，显示任务内完整代码对话。

### CodexIsland 应用层

负责：

- 灵动岛窗口和完整工作台。
- Agent 对话输入、消息展示和事件渲染。
- 只读任务看板和会话详情。
- 唤起原生 Codex。
- 展示连接、数据和错误状态。

灵动岛和工作台必须是不同的 SwiftUI/AppKit 窗口表面。灵动岛不能通过无限增加高度来承载工作台内容。

不负责：

- 重新实现 Agent 推理。
- 实现任务内 Codex 聊天。
- 解析用户回复来代替 Agent 更新任务。
- 直接写入任务业务状态。

### AgentChatTransport

负责将 SwiftUI 对话层与 Codex App Server 解耦：

- 连接指定管家会话。
- 发送 Agent 对话消息。
- 接收流式事件。
- 恢复会话历史。
- 处理断线和错误。

### CodexSessionReader

只读读取任务内 Codex 会话的：

- Thread 元数据。
- 状态。
- 工作目录。
- 最近事件。
- 最近输出摘要。

### Agent 工具层

`agent/` 中的 Skill 和 Python 工具由管家 Agent 调用，负责：

- 任务库写入。
- 历史搜索。
- 会话关联。
- 证据记录。
- 状态对账。

Agent 工具不运行常驻独立 Agent 服务。

## 2. 关键边界

| 能力 | CodexIsland | 管家 Agent | 原生 Codex |
| --- | --- | --- | --- |
| Agent 对话入口 | 提供 | 处理 | 提供底层会话 |
| 需求理解 | 展示 | 负责 | 可被调用 |
| 任务创建和维护 | 只读展示 | 负责 | 执行任务 |
| 任务内对话 | 不提供 | 不替代 | 负责 |
| 任务会话跳转 | 提供 | 提供 ID | 负责打开 |
| 代码修改 | 不负责 | 调度 | 负责执行 |
| 证据验收 | 展示 | 负责判断 | 提供原始结果 |

## 3. 现有代码的演进方向

- `CodexAppServerClient.swift` 拆分为 Agent 对话传输和会话只读读取两类职责。
- `SessionStateStore.swift` 中的 `TaskProgressState` 改成会话状态投影，不作为长期 Task 主模型。
- `TaskListCardView.swift` 保留为灵动岛摘要视图，完整看板放到独立 SwiftUI 窗口。
- `LocalIPCServer.swift` 仅保留状态事件、刷新和本地通知语义，不承载 Agent 对话协议。
- `TaskSessionMonitor.swift` 负责周期性触发只读会话观察；状态变化先写 `Event`，再由 `TaskBoardSyncStore` 合并为管家分析批次。
- `TaskBoardSyncStore.swift` 负责 outbox、分析运行、事件游标和 AgentConversation 的本地同步索引，不调用模型。

## 4. 故障原则

- 指定管家会话不可用时，显示明确错误，不自动切换会话。
- 任务数据库不可用时，显示数据不可用和最后同步时间，不推断当前状态。
- 会话结束不等于任务完成。
- 本地提交不等于部署完成。
- 部署成功不等于线上功能验证完成。

# CodexIsland 领域模型

## 1. Project

Project 表示一个 Codex 项目和工作空间。

| 字段 | 含义 |
| --- | --- |
| `projectId` | 稳定标识 |
| `name` | 展示名称 |
| `rootPath` | 本地工作目录 |
| `codexProjectPath` | Codex 项目路径 |
| `repository` | Git 仓库标识 |
| `branch` | 最近关联分支 |
| `lastSeenAt` | 最近读取时间 |

## 2. Task

Task 表示用户希望完成的长期目标，不等同于 Codex Thread。

| 字段 | 含义 |
| --- | --- |
| `taskId` | 任务标识 |
| `projectId` | 所属项目 |
| `title` | 任务标题 |
| `goal` | 目标描述 |
| `status` | 任务生命周期状态 |
| `priority` | 优先级 |
| `acceptanceCriteria` | 验收条件 |
| `result` | 最终结果或当前结论 |
| `nextAction` | 下一步动作 |
| `createdAt` | 创建时间 |
| `updatedAt` | 更新时间 |
| `completedAt` | 完成时间 |

任务状态：

```text
inbox
planning
running
waiting_user
blocked
verifying
completed
partial
failed
cancelled
archived
```

`inbox` 在历史 Codex 会话导入场景中表示“待分析”，不是“已经进入规划阶段”。
Codex 的 `notloaded`、`idle` 等会话状态只描述会话运行时投影，不能单独作为 Task 生命周期状态。

## 3. AgentConversation

AgentConversation 表示管家 Agent 的长期对话。

| 字段 | 含义 |
| --- | --- |
| `conversationId` | 本地对话标识 |
| `codexThreadId` | Codex App Server 会话 ID |
| `projectId` | 管家会话使用的 Codex 项目 |
| `role` | 固定为 `manager` |
| `status` | 连接和会话状态 |
| `lastMessageAt` | 最近消息时间 |
| `lastEventAt` | 最近事件时间 |

默认只使用一个管家会话，不自动切换其他会话。

## 4. TaskSession

TaskSession 表示一个具体任务的 Codex 执行会话。

| 字段 | 含义 |
| --- | --- |
| `sessionId` | 本地会话标识 |
| `codexThreadId` | Codex Thread ID |
| `taskId` | 所属任务 |
| `role` | 执行阶段 |
| `status` | 会话状态 |
| `workspace` | 工作目录 |
| `deepLink` | Codex 跳转地址 |
| `startedAt` | 开始时间 |
| `lastEventAt` | 最近事件时间 |
| `endedAt` | 结束时间 |

会话角色：

```text
analysis
implementation
review
deployment
verification
```

## 5. Evidence

Evidence 表示任务结论的可验证依据。

支持的证据类型：

```text
commit
pull_request
test
deployment
migration
runtime
log
screenshot
document
```

## 6. Event

Event 表示任务或会话的不可变时间线事件。事件追加后不覆盖历史，只通过新事件修正状态。

## 7. 关系约束

```text
Project 1 -> N Task
AgentConversation 1 -> N Task
Task 1 -> N TaskSession
Task N -> N Evidence
TaskSession 1 -> N Event
Task 1 -> N Event
```

AgentConversation 不属于具体 Task。它负责管理任务；TaskSession 负责完成任务内的 Codex 工作。

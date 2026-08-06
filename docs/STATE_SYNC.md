# Task、TaskSession 与管家同步设计

## 单一事实来源

```text
Codex App Server thread/list
        │ 只读观察
        ▼
TaskSession 投影 + session.* Event
        │
        ▼
agent_sync_outbox（按固定 manager conversation 隔离）
        │ 事件批次、run_id、event_cursor
        ▼
管家 Agent
        │ 调用 task_board.py，使用 revision 乐观并发更新
        ▼
Task + Evidence + task.updated Event
        │
        ▼
TaskStoreReader / 看板 / 灵动岛摘要
```

`Task` 是长期目标，`TaskSession` 是一次 Codex 执行会话，`AgentConversation` 是管家的控制平面。三者的 ID 和状态不能互相替代。

## 触发时机

以下事实会进入管家分析队列：

- 首次启动导入历史 Codex 会话。
- `TaskSession` 首次关联、启动、等待用户、结束或报错。
- 会话轮询发现状态发生变化。
- 新增 Evidence。
- 外部工具创建了新 Task。
- 管家重连或用户点击“让管家分析”。

五秒轮询本身不会产生消息。只有数据库里出现新的相关 Event，或者用户/启动触发了待分析 `inbox`，才会创建一个新的 `analysis_run`。

## 幂等和失败处理

- `events.event_id` 是事实事件 ID。
- `agent_sync_outbox.event_id` 唯一，同一个事件不会被重复插入队列。
- 一个 `analysis_run` 一次只领取有限数量的事件，避免把整个历史一次性塞进管家上下文。
- 发送前状态为 `sending`，收到 `turn/start` 的 Thread Turn ID 后变成 `sent`。
- 收到对应 `turn/completed` 后变成 `acknowledged`，同时写入 `AgentConversation.last_seen_event_id`。
- 发送失败会把事件放回 `queued`，等待下一个轮询或手动触发；用户普通对话不会自动重发。
- 重连时只恢复超时且没有确认的分析批次，并把原事件 ID再次带给管家，管家工具必须按 ID 幂等。

## 状态写入规则

Task 状态由管家根据目标、验收条件、Session 输出和 Evidence 判断。每次写入都携带：

- `revision`：防止并发更新覆盖。
- `status_source`：`agent`、`manager`、`runtime`、`import` 或 `system`。
- `status_reason`：可读的事实依据。
- `last_analyzed_at`：管家最近一次完成语义分析的时间。

TaskSession 的 `status`、`runtime_status`、`observed_at`、`last_event_id` 和 `attempt` 只描述会话。`turn/completed` 只表示该会话结束，不能直接关闭 Task。

## 生命周期

```text
创建 Task(inbox)
  └─ attach-session -> TaskSession(attempt=1)

继续同一目标
  └─ resume 原 TaskSession / 原 Codex Thread

重启
  └─ 旧 Session=ended/cancelled
  └─ 新 Session(attempt+1, parent_session_id=旧 Session)

结束
  └─ Session=completed/failed
  └─ Task=verifying
  └─ 管家检查 Evidence
  └─ 满足验收条件后 Task=completed
```

本地工具只维护索引和生命周期事实，不向任务内 Codex 会话发送 Prompt。任务内完整对话始终在原生 Codex 中进行。

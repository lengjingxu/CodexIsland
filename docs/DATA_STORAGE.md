# CodexIsland 数据存储

## 1. 数据库位置

默认数据库：

```text
~/Library/Application Support/CodexIsland/tasks.sqlite3
```

数据库属于本机用户运行数据，不提交到 Git。仓库只保存 schema、迁移、工具代码和示例。

## 2. 核心表

```text
projects
tasks
agent_conversations
task_sessions
task_session_links
agent_messages
evidence
events
analysis_runs
agent_sync_outbox
```

## 3. 写入和读取职责

- `agent/tools` 负责写入 Task、关联 Session、Evidence 和 Event。
- CodexIsland 通过只读连接读取任务、会话和证据。
- Agent 对话消息由 AgentChatTransport 写入本地索引。
- 任务内 Codex 完整对话不复制进本地聊天系统。

## 4. 搜索

使用 SQLite FTS5 为以下字段建立全文搜索：

- 任务标题。
- 任务目标。
- 任务结果。
- 阻塞原因。
- Agent 汇报。
- 证据摘要。
- 会话预览。

搜索结果必须返回 Task ID、项目、更新时间和来源类型，避免把多个项目的相似问题混在一起。

## 5. 事件和一致性

- Event 采用追加写入。
- `analysis_runs` 记录一次管家分析批次；`agent_sync_outbox` 按事件 ID 去重并记录发送、确认和重试状态。
- Task 的当前状态是事件和 Agent 判断的投影。
- Task 使用 `revision`、`status_source`、`status_reason` 和 `last_analyzed_at` 记录状态依据。
- TaskSession 使用 `runtime_status`、`observed_at`、`last_event_id`、`attempt` 和 `parent_session_id` 记录会话生命周期。
- AgentConversation 使用 `last_seen_event_id`、`last_synced_task_revision` 和 `analysis_cursor` 记录管家同步进度。
- 重复事件通过 `eventId` 和 `sequence` 去重。
- Agent 工具写入失败时返回错误，不报告成功。
- 数据库不可用时，界面显示数据不可用和最后同步时间。
- 不使用过期缓存推断当前生产状态。

## 6. 权限和敏感数据

- 数据库目录使用当前用户权限。
- Agent 工具不得写入密钥、密码和 Token。
- 日志只记录脱敏后的项目、任务和状态信息。
- 会话 ID 可以记录，但不将会话内容和凭据写入公开文档。

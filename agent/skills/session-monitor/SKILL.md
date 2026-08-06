# Session Monitor

## 目标

读取 Codex TaskSession 的状态，并将其与 Task 分开汇报。

## 规则

- `active`、`waiting`、`completed` 和 `error` 是会话状态。
- 会话状态不直接覆盖 Task 状态。
- 长时间没有事件应标记为需要检查，而不是推断失败。
- 会话 ID、项目和工作目录必须写入关联记录。
- 每次观察到状态变化都保留 `session.*` 事件和 `last_event_id`，由 CodexIsland
  的分析 outbox 通知固定管家。
- `turn/completed` 只结束当前 Session；必须等管家验收 Evidence 后才能结束 Task。
- 继续同一目标使用原 Task 和原 Thread；重启保留旧 Session 并递增新的 attempt。

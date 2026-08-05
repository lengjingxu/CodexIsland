# Session Monitor

## 目标

读取 Codex TaskSession 的状态，并将其与 Task 分开汇报。

## 规则

- `active`、`waiting`、`completed` 和 `error` 是会话状态。
- 会话状态不直接覆盖 Task 状态。
- 长时间没有事件应标记为需要检查，而不是推断失败。
- 会话 ID、项目和工作目录必须写入关联记录。

# Codex 管家 Agent 包

本目录保存 Codex 管家 Agent 的角色定义、Skill、任务工具和数据契约。

它不是一个常驻独立服务，也不实现新的模型调用层。管家 Agent 运行在指定的 Codex 项目和 Codex App Server 会话中，通过本目录中的 Skill 和工具维护任务看板。

## 目录职责

- `agents/`：Agent 角色和行为定义。
- `skills/`：可复用的需求、任务、历史和验收能力。
- `tools/`：使用 Python 标准库实现的本地任务工具。
- `schemas/`：Task、Session、Evidence 和 Event 的 JSON Schema。
- `examples/`：任务记录和汇报示例。

## 对话边界

- Agent 对话入口由 CodexIsland 提供。
- Agent 对话后端连接 Codex App Server 中指定的管家会话。
- 任务内 Codex 对话继续在原生 Codex 中进行。
- 本目录中的工具不发送任务内 Codex Prompt。

## 本地任务库

默认数据库：

```text
~/Library/Application Support/CodexIsland/tasks.sqlite3
```

可以通过 `--db` 参数或 `CODEXISLAND_TASK_DB` 环境变量指定测试数据库。

## 快速检查

```bash
python3 agent/tools/task_board.py --help
python3 agent/tools/task_board.py init
python3 agent/tools/task_board.py list
python3 agent/tools/history_search.py --help
python3 agent/tools/task_board.py sync-status --manager-session-id <manager-thread-id>
```

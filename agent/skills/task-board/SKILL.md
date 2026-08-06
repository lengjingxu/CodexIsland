# Task Board

## 目标

维护长期 Task，而不是复制 Codex Session。

## 操作

- 创建 Task。
- 更新 Task 状态、结果和下一步。
- 关联 TaskSession。
- 添加 Evidence。
- 追加 Event。
- 搜索和对账。

## 状态规则

```text
inbox(待分析) -> planning -> running -> verifying -> completed
```

分支状态包括 `waiting_user`、`blocked`、`partial`、`failed`、`cancelled` 和 `archived`。

## 规则

- Session 结束不能自动关闭 Task。
- Codex `notloaded` / `idle` 只表示当前会话没有加载或没有可用运行信号，不能直接推断 Task 处于 `planning`。
- 历史会话导入后先进入 `inbox`，由管家 Agent 分析需求、验收条件和最近结果后再进入 `planning`。
- Task 状态更新必须带来源和时间。
- 删除任务只允许归档，不删除历史事件。

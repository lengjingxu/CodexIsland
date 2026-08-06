# 任务与 Codex 会话集成

## 1. 核心区别

Task 是用户要完成的长期目标；TaskSession 是完成该目标时使用的某一次 Codex 会话。

```text
一个 Task 可以有多个 TaskSession
一个 TaskSession 默认只服务一个 Task
Session 完成不等于 Task 完成
```

## 2. 会话来源

CodexIsland 通过 Codex App Server 只读读取任务会话的：

- Thread ID。
- 标题和预览。
- 所属项目和工作目录。
- 当前状态。
- 最近更新时间。
- 最近事件和输出摘要。

## 3. 会话角色

```text
analysis
implementation
review
deployment
verification
```

角色由管家 Agent 在关联会话时写入，不根据标题猜测最终任务角色。

## 4. 会话详情

会话详情页只读显示：

- 会话元数据。
- 任务关联。
- 最近事件。
- 最近输出摘要。
- 关联证据。
- Codex 深链接。

完整任务对话在 Codex 原生应用中打开。CodexIsland 不显示任务内 Prompt 输入框，也不发送任务内消息。

## 5. 跳转规则

优先使用：

```text
codex://threads/<codexThreadId>
```

如果深链接不可用，显示跳转失败原因和 Thread ID，不伪造已打开状态。

## 6. 状态聚合

任务状态由 Agent 根据多个会话和证据聚合：

- `thread/list` 的会话状态只作为 TaskSession 的运行时投影，不直接等同于 Task 状态。
- `notloaded` / `idle` 会话只能让历史导入任务保持 `inbox`（待分析）；它们不是规划中的证明。
- 有会话运行时，任务可以是 `running`。
- 所有会话结束但缺少部署证据时，任务可以是 `verifying`。
- 一个实现会话失败不必然代表任务整体 `failed`，需要 Agent 评估是否有后续尝试。
- 只有验收条件和必要证据满足时，任务才是 `completed`。

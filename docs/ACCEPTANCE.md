# CodexIsland 验收标准

## 1. Agent 对话

- Agent 对话只出现在独立工作台，不出现在灵动岛展开卡片中。
- 主窗口存在独立 Agent 对话入口。
- 消息发送到配置的 `managerSessionId`。
- Agent 回复支持增量流式显示。
- 工具调用、任务创建和任务更新可以显示为事件。
- 应用重启后可以恢复管家会话历史。
- 管家会话不可用时显示明确错误，不自动切换其他会话。
- 未知是否提交成功的消息不会被静默重复发送。

## 2. 任务看板

- 完整任务看板只出现在独立工作台。
- 可以跨项目显示任务。
- 可以按项目和状态筛选。
- 默认状态筛选只展示“待开始、进行中、需关注、已结束”四组；任务卡片仍显示具体状态。
- 默认隐藏长期未活动的历史项目；打开“显示历史”后可以查看完整记录。
- 可以查看运行、等待用户、阻塞、验收和完成任务。
- 任务卡片显示最近活动和下一步动作。
- 任务状态不会直接等同于某个 Session 状态。
- 历史会话导入后显示为待分析，不会因 `notloaded` / `idle` 被误标为规划中。
- 已有 Agent `task.updated` 事件的任务不会被 Codex 会话同步覆盖。

## 3. 任务详情和会话

- 任务详情显示目标、验收条件、结果、阻塞和证据。
- 一个任务可以显示多个关联 TaskSession。
- 会话详情是只读的。
- 任务详情没有任务内 Codex 聊天输入框。
- 点击会话可以打开原生 Codex。
- 跳转失败时显示明确原因。

## 4. 界面分层

- 灵动岛折叠状态只显示状态摘要和快速入口。
- 灵动岛轻量展开状态不显示完整聊天记录、完整看板、任务时间线或会话明细。
- 灵动岛展开状态最多显示少量任务摘要和一个主要跳转动作。
- 点击灵动岛可以打开或聚焦独立工作台。
- 独立工作台可以单独调整大小和保持打开。
- 任务内完整对话只能在原生 Codex 中进行。

## 5. 边界

- CodexIsland 不实现任务内 Codex Prompt 发送。
- CodexIsland 不提供任务内模型选择和 Provider 切换。
- CodexIsland 不重新实现 Agent 推理。
- Agent 工具负责写任务库，界面不解析自然语言来代替 Agent 更新任务。

## 6. 数据和失败场景

- 数据库不可用时显示不可用状态，不显示伪造的实时状态。
- Codex App Server 中没有指定会话时显示配置错误。
- Session 结束但验收证据不完整时，Task 不得显示为 `completed`。
- 本地 Commit、CI 成功、部署成功和线上验证分别展示。
- 多个项目的同名任务可以被区分。
- 每次 TaskSession 状态变化都会追加事件；没有新事件时五秒轮询不会重复发送管家消息。
- 相同事件 ID 只进入一次 `agent_sync_outbox`，分析批次带有稳定 `run_id` 和事件游标。
- 管家分析收到对应 `turn/completed` 后，批次才进入 `acknowledged`；发送失败会保留可重试状态。
- 并发更新 Task 时 revision 冲突不会静默覆盖，`completed` 缺少验收条件或 Evidence 会被工具拒绝。
- 继续任务复用原 Task；重启创建新的 TaskSession attempt 并保留 parent_session_id；结束 Session 不自动完成 Task。

## 7. TalkHead 兼容性

- TalkHead 可以只订阅 `AgentChatEvent`。
- TalkHead 不需要直接了解 Codex JSON-RPC。
- 增加语音或头像事件不会改变 Task 和 TaskSession 模型。

## 8. Agent 语音

- 语音入口只出现在 Agent 对话，不出现在任务内 Codex 会话。
- 默认按住说话，可选免提；松开后才提交 final transcript。
- partial transcript 不会发送给 Agent。
- 同一语音轮次只发送一次 final transcript。
- Agent 回复完成后才进行 TTS，不对每个增量重复合成。
- 用户开始下一轮说话时，TTS 立即停止，生成中的 Agent turn 被取消。
- 语音错误不会伪造“Agent 已收到”，文字对话仍可继续。
- DashScope ASR 通过 Qwen3-ASR-Flash-Realtime WebSocket 接收实时 PCM 分片，不走文件上传。
- partial 仅显示在界面，只有 `transcript` final 结果发送给 Agent，且每轮只发送一次。
- VAD 的 speech start/stop、ASR partial/final 和 `session.finished` 均有明确事件处理。
- 原始录音不落盘，`DASHSCOPE_API_KEY` 只从环境变量读取，不写入 Keychain、日志或 SQLite。
- DashScope 网络鉴权/服务不可用时显示明确错误，不调用本地 `bl`，不切换其他供应商。

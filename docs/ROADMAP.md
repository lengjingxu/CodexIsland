# CodexIsland 实现路线图

## Phase 1 - 文档和 Agent 契约

- 完成产品、架构、领域模型和数据存储文档。
- 建立 `agent/` 目录。
- 固化管家 Agent 角色和 Skill。
- 固化 Task、TaskSession、Evidence 和 Event schema。

## Phase 2 - 任务库和只读工作台

- 建立本机 SQLite 数据库和迁移。
- 将当前会话状态转换成 TaskSession 只读投影。
- 增加完整 SwiftUI 工作台窗口。
- 增加跨项目任务看板和任务详情。
- 保留灵动岛作为摘要入口。

## Phase 3 - Agent 对话代理

- 抽象 `AgentChatTransport`。
- 连接指定 Codex App Server 管家会话。
- 支持历史恢复、流式事件、断线提示和错误状态。
- 将 Agent 事件映射到任务看板刷新。

## Phase 4 - Agent 工具和状态对账

- 实现任务创建、更新、会话关联、证据记录和历史搜索工具。
- 增加状态对账和事件去重。
- 补充任务完成验收门禁。

## Phase 5 - 语音和 TalkHead

- 使用 `AgentChatEvent` 接入语音和头像状态。
- 通过官方 Qwen3-ASR-Flash-Realtime WebSocket 接入实时 PCM ASR，禁止文件上传路径。
- 通过 DashScope HTTPS CosyVoice 接入 TTS，并保留播放取消能力。
- 默认按住说话，用户新输入立即打断 TTS 和当前 Agent turn。
- `DASHSCOPE_API_KEY` 从环境变量读取，只存在进程内存中。
- 增加 Agent 思考、回复、工具调用和等待状态动画。
- 保持任务内 Codex 对话仍由原生 Codex 承担。

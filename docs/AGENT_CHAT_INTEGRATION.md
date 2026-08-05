# Agent 对话集成

## 1. 目标

CodexIsland 主窗口提供管家 Agent 的对话入口。对话后端不在 SwiftUI 中实现模型调用，而是连接 Codex App Server 中指定的长期管家会话。

## 2. 会话绑定

应用使用唯一的 `managerSessionId` 连接管家会话。配置应保存在本机用户配置中，示例配置可以提交，真实用户配置不得提交到 Git。

如果会话不存在、已归档、无法连接或不是预期项目，应用必须显示错误并停止发送，不自动寻找替代会话。

## 3. 内部传输接口

SwiftUI 只依赖以下抽象接口：

```text
connect(managerSessionId)
loadHistory()
sendMessage(text)
cancelCurrentTurn()
subscribeEvents()
disconnect()
```

`CodexAppServerAdapter` 负责把这些操作映射到当前安装版本的 Codex App Server JSON-RPC 协议。协议细节不能泄漏到视图层。

## 4. AgentChatEvent

应用内部使用统一事件：

```text
messageStarted
messageDelta
messageCompleted
thinkingStarted
toolStarted
toolCompleted
taskCreated
taskUpdated
approvalRequired
sessionStateChanged
error
```

事件至少包含：

- `conversationId`
- `codexThreadId`
- `eventId`
- `sequence`
- `occurredAt`
- `payload`

事件序号用于断线后的恢复和去重。

## 5. 流式处理

- 用户发送消息后立即显示发送状态。
- 增量文本通过 `messageDelta` 渲染。
- 工具调用显示为状态事件，不伪装成最终回复。
- 收到 `messageCompleted` 后保存本地消息索引。
- 连接中断时保留已收到的内容，并显示恢复状态。
- 恢复失败时显示明确错误，不重发未知是否成功的消息。

## 6. 历史恢复

Agent 对话的消息和事件保留本地索引，用于窗口恢复和 TalkHead。Codex App Server 是原始会话来源，本地索引不是第二个 Agent。

任务内 Codex 的完整聊天记录不复制到这里，只保存摘要和会话元数据。

## 7. TalkHead 扩展

TalkHead 订阅 `AgentChatEvent`，不得直接调用 Codex App Server。未来可在事件层增加：

```text
voiceInputStarted
voiceInputCompleted
voiceOutputStarted
avatarStateChanged
emotionChanged
```

## 8. 语音边界

语音只属于 AgentConversation，不属于任何 TaskSession。语音编排遵循：

```text
ASR final transcript
  -> AgentChatTransport.sendMessage
  -> Agent message stream
  -> messageCompleted
  -> TTS synthesize and play
```

用户开始下一轮说话时，必须先停止 TTS；如果 Agent 仍在生成，则调用
`cancelCurrentTurn()`。原始音频不写入 SQLite 或磁盘，只保留最终转写文本和
Agent 消息。

当前仓库已提供 `VoiceInputTransport`、`VoiceOutputTransport`、原生麦克风/播放
边界、语音状态机和 TalkHead 事件层。`AliyunRealtimeASRClient` 现在只是兼容名称，
实际委托给 `DashScopeRealtimeASRClient`，通过官方 Qwen3-ASR-Flash-Realtime WebSocket
发送 PCM 音频分片；`AliyunTTSClient` 实际委托给直接 HTTPS 的 `DashScopeTTSClient`。
两者都不会调用本地 `bl` 或文件上传 ASR。

ASR 的 partial 事件来自 `conversation.item.input_audio_transcription.text`，需要将
服务端返回的 `text` 和 `stash` 拼接；final 事件来自
`conversation.item.input_audio_transcription.completed`。客户端在收到
`session.finished` 后才关闭 WebSocket。

## 管家会话解析

连接顺序：

1. 优先使用环境变量 `CODEXISLAND_MANAGER_SESSION_ID`；显式环境变量无效时明确报错，不搜索替代会话。
2. 否则使用本机 UserDefaults 中的固定会话 ID，并通过 `thread/resume` 恢复；若 rollout 丢失或为空，只重建专用管家会话，不改用其他任务会话。
3. 若仍无会话 ID，在 `~/Library/Application Support/CodexIsland/ManagerProject` 创建专用管家项目和长期线程，写入最小可恢复 rollout，并把新会话 ID 写回本机配置。

真实会话 ID 与 API Key 不得提交到 Git。


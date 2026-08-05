# Agent 语音集成边界

## 目标

CodexIsland 的语音功能只服务于管家 Agent 对话：

```text
麦克风 -> 实时 ASR -> AgentConversation -> TTS -> 扬声器
```

任务内 Codex 会话继续在原生 Codex 中对话，不能从语音层直接向任务会话发消息。

## 当前已实现

- `VoiceInputTransport`：语音输入供应商抽象。
- `VoiceOutputTransport`：语音输出供应商抽象。
- `VoiceSessionCoordinator`：按住说话、免提、Agent 发送、TTS 播放和打断状态机。
- `MacMicrophoneCapture`：使用 `AVAudioEngine` 在内存中采集音频帧，不写原始录音。
- `MacAudioPlayback`：使用 macOS 原生播放器播放已合成音频。
- `TalkHeadEventHub`：TalkHead 只订阅标准化事件，不直接依赖 ASR、TTS 或 Codex App Server。

状态机：

```text
idle -> armed -> listening -> transcribing -> sending -> agentSpeaking
  ^                                                        |
  +---------------------- interrupted <-------------------+
```

## 阿里云适配器状态

P0-02 必须先确认官方实时 ASR/TTS 契约，包括端点、鉴权、音频格式、流式 partial/final
事件、VAD、取消和播放格式。当前本地 CLI 文档只证明文件型 ASR 和 TTS 能力，不能证明
实时 ASR/VAD 契约。

因此当前 `AliyunRealtimeASRClient` 和 `AliyunTTSClient` 会返回明确的
`providerContractNotVerified` 错误。它们不会猜测 WebSocket 协议、伪造识别结果，
也不会静默 fallback 到其他 ASR/TTS 服务。

## 凭据

- API Key 由 `KeychainSecretStore` 读写 macOS Keychain。
- 不将 API Key 写入源码、配置提交、日志、任务事件或 SQLite。
- 原始音频默认不落盘。

## 发布前验收

- 获得官方实时契约后，补充真实服务适配器和脱敏 fixture。
- 验证 partial/final transcript、VAD 停止和 TTS 取消。
- 验证用户说话时 TTS 立即停止，旧回复不会覆盖新轮次。
- provider 错误时保留 Agent 文字回复，并允许继续文字对话。

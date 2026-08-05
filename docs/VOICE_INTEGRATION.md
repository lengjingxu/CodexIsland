# Agent 语音集成

CodexIsland 的语音只服务于工作台里的管家 Agent：

```text
麦克风
  -> DashScope Qwen3-ASR-Flash-Realtime WebSocket
  -> AgentConversation / Codex App Server manager session
  -> DashScope CosyVoice TTS HTTPS
  -> macOS 扬声器
```

任务内 Codex 会话不接入语音输入，也不从 CodexIsland 接收任务消息。

## 已实现边界

- `DashScopeRealtimeASRClient`：直接使用 `URLSessionWebSocketTask`，不启动
  `bl`，不上传录音文件，不写入原始音频。
- `DashScopeTTSClient`：直接使用 DashScope HTTPS TTS 接口，下载返回音频并交给
  `AVAudioPlayer` 播放。
- `VoiceSessionCoordinator`：负责按住说话、语音轮次、Agent 发送、TTS 播放和打断。
- `TalkHeadEventHub`：只提供标准化事件，TalkHead 不直接依赖 DashScope 或 Codex。
- `MacMicrophoneCapture`：使用 `AVAudioEngine` 在内存中采集，转换为单声道 PCM16。

## DashScope ASR Realtime 协议

实现依据阿里云官方文档：

- [Qwen-ASR-Realtime WebSocket API](https://help.aliyun.com/zh/model-studio/qwen-asr-realtime-interaction-process)
- [客户端事件](https://help.aliyun.com/zh/model-studio/qwen-asr-realtime-client-events)
- [服务端事件](https://help.aliyun.com/zh/model-studio/qwen-asr-realtime-server-events)

连接使用：

```text
wss://{WorkspaceId}.{Region}.maas.aliyuncs.com/api-ws/v1/realtime?model=qwen3-asr-flash-realtime
```

请求头：

```text
Authorization: Bearer $DASHSCOPE_API_KEY
OpenAI-Beta: realtime=v1
```

默认会话配置：

```json
{
  "type": "session.update",
  "session": {
    "input_audio_format": "pcm",
    "sample_rate": 16000,
    "input_audio_transcription": {"language": "zh"},
    "turn_detection": {
      "type": "server_vad",
      "threshold": 0.2,
      "silence_duration_ms": 400
    }
  }
}
```

音频通过多个 `input_audio_buffer.append` 事件实时发送，`audio` 字段是每个 PCM
分片的 Base64。服务端返回：

- `input_audio_buffer.speech_started` / `speech_stopped`：VAD 边界。
- `conversation.item.input_audio_transcription.text`：实时预览；UI 使用
  `text + stash` 拼接当前最完整文本。
- `conversation.item.input_audio_transcription.completed`：最终 `transcript`，
  只有这个结果会发送给 Agent。
- `session.finished`：客户端先发送 `session.finish` 后等待该事件再断开。

设置 `DASHSCOPE_ASR_MODE=manual` 时，客户端在松开按钮后发送
`input_audio_buffer.commit` 再发送 `session.finish`，仍然是实时 WebSocket 音频，
不是文件上传模式。

## 配置

最少需要：

```text
DASHSCOPE_API_KEY=...
```

实时 ASR 还需要区域工作空间端点。可使用以下任一方式：

```text
DASHSCOPE_WORKSPACE_ID=...
DASHSCOPE_REGION=cn-beijing
```

或者直接配置完整端点：

```text
DASHSCOPE_REALTIME_URL=wss://<workspace>.cn-beijing.maas.aliyuncs.com/api-ws/v1/realtime
```

可选项：

```text
DASHSCOPE_ASR_MODEL=qwen3-asr-flash-realtime
DASHSCOPE_ASR_LANGUAGE=zh
DASHSCOPE_ASR_SAMPLE_RATE=16000
DASHSCOPE_ASR_MODE=server_vad
DASHSCOPE_ASR_VAD_THRESHOLD=0.2
DASHSCOPE_ASR_SILENCE_DURATION_MS=400
DASHSCOPE_TTS_MODEL=cosyvoice-v3-flash
DASHSCOPE_TTS_VOICE=longxiaochun_v3
DASHSCOPE_TTS_FORMAT=wav
DASHSCOPE_TTS_SAMPLE_RATE=24000
```

`DASHSCOPE_API_KEY` 只在进程内存中使用，不写入源码、日志、SQLite 或提交内容。
如果连接或鉴权失败，界面显示错误；不会切换到本地 ASR/TTS、`bl` 或文件上传接口。

## 语音轮次和打断

```text
按住说话
  -> WebSocket append 音频分片
  -> partial transcript（只显示）
松开 / VAD 结束
  -> final transcript（只发送一次）
  -> Codex App Server manager session
  -> Agent messageCompleted
  -> DashScope TTS HTTPS
  -> 播放
```

用户开始下一轮时：

1. 立即停止当前 TTS 播放和网络合成请求。
2. 取消仍在生成的 Agent turn。
3. 丢弃旧轮次未完成的事件，不覆盖新轮次。

文字回复始终保留，即使 TTS 失败；文字模式不会因为 Agent 回复完成而自动播报。

# CodexIsland 🏝️

**原生 macOS 灵动岛：Codex 管家入口、跨项目任务工作台与会话导航器**

<p align="center">
  <img src="docs/images/expanded_preview.png" width="600" alt="CodexIsland Preview">
</p>

`CodexIsland` 是一款 SwiftUI + AppKit 原生 macOS 应用。它将体验明确分为三个界面：灵动岛负责快速入口和轻量提醒，独立工作台窗口承载 Codex 管家 Agent 对话、跨项目任务看板和任务会话详情，任务内代码对话继续使用原生 Codex。

项目明确区分两类对话：

- **Agent 对话**：在 CodexIsland 主窗口中进行，后端连接 Codex App Server 中指定的长期管家会话。
- **任务内 Codex 对话**：继续在原生 Codex 中进行。CodexIsland 只展示会话状态、摘要和关联信息，并通过 `codex://threads/<id>` 跳转。

CodexIsland 不重新实现 Codex 的任务聊天客户端，不提供任务内 Codex 的输入框、Prompt 发送、模型选择或 Provider 切换。管家 Agent 的角色、Skill、任务工具和数据契约位于 [`agent/`](agent/README.md)。

---

## 🌟 核心功能亮点

- 🏝️ **物理贴合 Mac 刘海**：完美适配 MacBook Retina 屏顶部 Notch 区域，支持平滑物理弹性展开与折叠。
- 🪟 **独立完整工作台**：灵动岛只做快速查看和跳转，复杂对话、看板和会话详情在独立可调整窗口中完成。
- 💬 **管家 Agent 对话**：在完整窗口中与指定 Codex App Server 会话实时对话，支持回复流、工具状态和任务更新。
- 🗂️ **跨项目任务看板**：查看任务目标、状态、阻塞、结果、关联会话和 Commit/PR/部署/线上验证证据。
- 🔎 **任务会话导航**：任务和 Codex 会话保持独立，点击关联会话即可进入原生 Codex。
- 🎭 **TalkHead 扩展接口**：Agent 对话使用标准化事件流，为语音、头像、表情和动画保留扩展点。
- 🎙️ **Agent 实时语音**：通过 DashScope Qwen3-ASR-Flash-Realtime WebSocket 实时转写，使用 DashScope HTTPS TTS 播放；不调用本地 `bl`，不上传语音文件。
- 📊 **CPA 真实用量与重置倒计时**：直连 CPA 服务节点，解析官方 ChatGPT `/wham/usage` 剩余额度百分比、5小时/7天重置倒计时及用户 Key 状态。
- ⚡ **后台低占用与 5 分钟轮询**：优化轮询间隔为 5 分钟 1 次，支持手动点击一键刷新与可视化参数配置 (`Base URL` / `Management Key`)。
- 🔐 **快捷键确认授权 (Y / N)**：收到 Codex 命令行敏感操作请求（如 `git push`、`rm`）时，弹出浮层并伴随 macOS 提示音，支持 `Y` (允许) / `N` (拒绝) 键盘一键授权。
- 🎯 **一键跳转 (Jump-Back)**：点击任务卡片，通过 `codex://threads/<id>` 自动唤醒 Codex 桌面客户端或对应的终端环境 (Ghostty, iTerm2, Terminal, VS Code, Trae)。
- 📁 **项目工作区与 Plan 模式识别**：自动展示任务所在项目文件夹名（如 `opencraft`），识别起草方案模式并高亮 `PLAN` 徽章。
- 🔒 **单实例文件锁与无感后台运行**：基于 `flock` 严防重复多开，启动自动注入 Hooks 且绝不弹出多余的命令行窗口。

---

## 📚 设计文档

- [产品设计](docs/PRODUCT_DESIGN.md)
- [界面分层](docs/UI_SURFACES.md)
- [系统架构](docs/ARCHITECTURE.md)
- [领域模型](docs/DOMAIN_MODEL.md)
- [Agent 职责契约](docs/AGENT_CONTRACT.md)
- [Agent 对话集成](docs/AGENT_CHAT_INTEGRATION.md)
- [Agent 语音集成边界](docs/VOICE_INTEGRATION.md)
- [任务会话集成](docs/TASK_SESSION_INTEGRATION.md)
- [数据存储](docs/DATA_STORAGE.md)
- [状态同步](docs/STATE_SYNC.md)
- [验收标准](docs/ACCEPTANCE.md)
- [实现路线图](docs/ROADMAP.md)

## 📸 功能效果预览

| 折叠状态 (Compact Notch) | 展开状态 (Expanded Mission Control) |
| :---: | :---: |
| <img src="docs/images/preview.png" width="300" alt="Notch Collapsed"> | <img src="docs/images/expanded_preview.png" width="300" alt="Expanded Panel"> |

---

## 🛠️ 构建与打包 (.app Bundle)

```bash
# 1. 进入项目目录
cd CodexIsland

# 2. 构建 Release 版原生应用包 (CodexIsland.app)
./Scripts/package-app.sh

# 3. 运行已打包的应用
open .build/CodexIsland.app
```

---

## ⚙️ 参数配置

点击灵动岛展开面板中 ⚙️ **设置图标**，即可在界面中直接配置：
- **CPA 服务地址**：如 `http://your-cpa-server.com`
- **管理密钥 (Management Key)**：如 `your_management_key`
- **轮询频率**：默认 5 分钟（可调整为 1分 / 3分 / 5分 / 10分钟）
- **显示屏幕**：MacBook 刘海屏 / 跟随鼠标所在屏幕 / 主显示器

管家会话和任务数据库配置属于本机用户配置，不应将会话凭据、管理密钥或数据库文件提交到 Git。任务数据库默认位于：

```text
~/Library/Application Support/CodexIsland/tasks.sqlite3
```

可用环境变量：

```text
CODEX_EXECUTABLE=/opt/homebrew/bin/codex
CODEXISLAND_MANAGER_SESSION_ID=<固定的管家 Thread ID>
CODEXISLAND_MANAGER_PROJECT=/path/to/manager/project
CODEXISLAND_TASK_DB=~/Library/Application Support/CodexIsland/tasks.sqlite3
DASHSCOPE_API_KEY=<从环境变量读取，不提交>
DASHSCOPE_WORKSPACE_ID=<实时 ASR 所属 Workspace ID>
DASHSCOPE_REGION=cn-beijing
DASHSCOPE_ASR_MODEL=qwen3-asr-flash-realtime
DASHSCOPE_ASR_MODE=server_vad
DASHSCOPE_TTS_MODEL=cosyvoice-v3-flash
DASHSCOPE_TTS_VOICE=longxiaochun_v3
```

管家会话绑定规则：

- 配置了 `CODEXISLAND_MANAGER_SESSION_ID` 时，固定使用该会话；无效时明确报错，不会自动切换到其他会话。
- 未配置时，应用启动会在 `~/Library/Application Support/CodexIsland/ManagerProject` 创建专用管家项目和长期线程，并把 session ID 持久化到本机 UserDefaults。
- 本机自动持久化的 session 如果 rollout 丢失或为空，会重建专用管家会话，不会改用其他 Codex 任务会话。
- 创建后会在控制台输出 `CODEXISLAND_MANAGER_SESSION_ID=<generated-session-id>`，方便复用。
- `DASHSCOPE_API_KEY` 仅用于管家 Agent 的网络语音链路（Qwen3-ASR-Flash-Realtime + TTS），只从环境变量读取，不写入代码、日志或 SQLite。

## 🧪 验证

```bash
swift build
swift test
./Scripts/package-app.sh
```

自动化测试使用脱敏 App Server fixture、mock Agent 和 mock 语音供应商，不需要真实 API Key。
真实语音验收需要可用的 `DASHSCOPE_API_KEY` 和对应 Workspace 权限；应用不会用本地
客户端或其他服务静默替代网络语音链路。

---

## 📄 开源许可

本项目遵循 MIT 协议开源。

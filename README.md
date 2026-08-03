# CodexIsland 🏝️

**原生 macOS 刘海灵动岛：Codex AI 编程助手与 CPA 代理节点用量监控**

<p align="center">
  <img src="docs/images/expanded_preview.png" width="600" alt="CodexIsland Preview">
</p>

`CodexIsland` 是一款专为 **Codex** 及 **CPA 代理中转节点** 设计的原生 macOS 刘海灵动岛应用 (SwiftUI + AppKit)。贴合 MacBook 屏幕顶部刘海或外接显示器，提供用量余量、重置倒计时、实时 Codex 任务状态、一键跳转及快捷键确认授权功能。

---

## 🌟 核心功能亮点

- 🏝️ **物理贴合 Mac 刘海**：完美适配 MacBook Retina 屏顶部 Notch 区域，支持平滑物理弹性展开与折叠。
- 📊 **CPA 真实用量与重置倒计时**：直连 CPA 服务节点，解析官方 ChatGPT `/wham/usage` 剩余额度百分比、5小时/7天重置倒计时及用户 Key 状态。
- ⚡ **后台低占用与 5 分钟轮询**：优化轮询间隔为 5 分钟 1 次，支持手动点击一键刷新与可视化参数配置 (`Base URL` / `Management Key`)。
- 🔐 **快捷键确认授权 (Y / N)**：收到 Codex 命令行敏感操作请求（如 `git push`、`rm`）时，弹出浮层并伴随 macOS 提示音，支持 `Y` (允许) / `N` (拒绝) 键盘一键授权。
- 🎯 **一键跳转 (Jump-Back)**：点击任务卡片，通过 `codex://threads/<id>` 自动唤醒 Codex 桌面客户端或对应的终端环境 (Ghostty, iTerm2, Terminal, VS Code, Trae)。
- 📁 **项目工作区与 Plan 模式识别**：自动展示任务所在项目文件夹名（如 `opencraft`），识别起草方案模式并高亮 `PLAN` 徽章。
- 🔒 **单实例文件锁与无感后台运行**：基于 `flock` 严防重复多开，启动自动注入 Hooks 且绝不弹出多余的命令行窗口。

---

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

---

## 📄 开源许可

本项目遵循 MIT 协议开源。

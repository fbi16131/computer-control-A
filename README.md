# Antigravity 电脑操控插件

[中文](./README.md) | [English](./README.en.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)
[![Platform: Windows x64](https://img.shields.io/badge/Platform-Windows%20x64-0078D6.svg)](#环境要求与一键安装windows-x64)
[![MCP: Stdio + MCP App](https://img.shields.io/badge/MCP-Stdio%20%2B%20MCP%20App-22c55e.svg)](#目录结构)

一款面向 **Windows** 的 **Antigravity 本地电脑操控插件**，附带 **「CUA 虚拟屏」静默后台实时预览界面**（Antigravity MCP App）与 **Windows 后台防鼠标冲突调优**；核心桌面操控能力基于 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 官方对外开放的 Computer Use MCP 封装（`packages/computer-use/cua-mcp`）。

> **独立运行、零侵入**：插件在自身目录内维护完全隔离的 `@deepseek-ai/dsh` CLI 运行时与独立 `DSH_HOME`，**不需要安装或运行 DeepSeek Harness 桌面客户端**，也**不会占用或修改**你本机原有的全局 `dsh` 与 `~/.dsh` 配置。

---

## 核心开源来源说明（Upstream Attribution）

本项目的核心桌面控制能力并非自研，而是基于 **DeepSeek AI** 开源的 **[deepseek-ai/deepseek-harness](https://github.com/deepseek-ai/deepseek-harness)**（MIT License）中专门对外提供的 MCP 封装构建：

| 上游路径 / 包名 | 作用 | 开源协议 |
| :--- | :--- | :--- |
| [`packages/computer-use/cua-mcp`](https://github.com/deepseek-ai/deepseek-harness) (`@deepseek-ai/dsh-cua-mcp`) | 官方独立 stdio MCP 服务端 Profile（通过 `dsh --profile cua-mcp` 启动），向外暴露 `cua_get_api_reference`、`cua_run_code`、`cua_reset` 三个工具 | MIT |
| [`packages/computer-use/cua-windows`](https://github.com/deepseek-ai/deepseek-harness) (`@deepseek-ai/dsh-cua-windows`) | Windows 原生桌面自动化驱动与已签名 `win-x64` 助手（UI Automation、后台窗口消息 `PostMessage`、窗口截图、输入保护 `inputGap`） | MIT |
| [`packages/computer-use/cua`](https://github.com/deepseek-ai/deepseek-harness) (`@deepseek-ai/dsh-cua`) | Computer Use 统一对象 API、权限控制与 TypeScript REPL 运行时 | MIT |
| [`apps/cli`](https://github.com/deepseek-ai/deepseek-harness) (`@deepseek-ai/dsh`) | Cordis Profile 启动器（本插件仅用以启动精简 `cua-mcp` 链路，不加载模型适配器、Web UI 或 Electron 客户端） | MIT |

本仓库新增的封装与增强部分：
1. **Antigravity 插件化封装**：`plugin.json`、`mcp_config.template.json`、`skills/deepseek-cua/SKILL.md`、`rules/AGENTS.md`（桌面与浏览器工具边界规则）及一键安装脚本 `install.ps1`。
2. **「电脑操控虚拟屏」侧边栏 + 自由悬浮画中画小窗 + 虚拟鼠标动画（`preview/` + `boot-cua-mcp.mjs`）**：
   - 基于 [MCP Apps (`@modelcontextprotocol/ext-apps`)](https://github.com/modelcontextprotocol/ext-apps) 与 DPI 感知的 Windows `PrintWindow(PW_RENDERFULLCONTENT)` 后台采集（约 35ms/帧），既可在 Antigravity 右侧边栏实时预览，也可一键弹出**无边框圆角置顶悬浮小窗（`floating-pip.ps1`）**——支持自由拖动、拖拽右下角缩放、调节透明度、不抢焦点（`WS_EX_NOACTIVATE`）、不闪 WGC 红/黄采集边框。
   - 通过在精简启动器 `boot-cua-mcp.mjs` 中原生监听 DeepSeek Harness 的 Cordis 内部事件（`cua/operation-submit` 与 `cua/operation-prepare`，零逆向、100% 开源接口），同时驱动：
     - **目标窗口原位发光覆盖层 + 智能防抢焦点护盾（`window-overlay.ps1`）**：基于 Windows 32 位每像素透明分层窗口（`UpdateLayeredWindow` + `WS_EX_TRANSPARENT` 完全点击穿透），在被操控的真实窗口边缘直接绘制**钴蓝内发光边框 + 底部圆角提示胶囊（电脑操控 · 正在操作）+ 桌面级虚拟鼠标与点击波纹**，自动跳过置顶窗口贴合目标 Z 序、目标被前台覆盖时自动隐藏（`DSH_CUA_OVERLAY=off` 可关闭）；同时内置基于 `EVENT_SYSTEM_FOREGROUND` 的 **Focus-Guard 后台防抢焦点护盾**，后台点击链接/卡片导致目标子窗口（如微信 `WeChatAppEx`）自发弹起抢焦点时，毫秒级自动压回后台并还原你正在打字的窗口焦点（手动切窗或显式 `activate` 自动放行，`DSH_CUA_FOCUS_GUARD=off` 可关闭）；
     - **自动精准跟窗 + 12 FPS 悬浮画中画小窗（`floating-pip.ps1`）**：操作期间自动提速至 ~12 FPS 并同步绘制蓝色虚拟鼠标、点击波纹、拖拽虚线与脱敏操作提示（绝不落盘原始输入文本）。
3. **极简精简内核（`runtime/boot-cua-mcp.mjs`）**：剥离完整 `@deepseek-ai/dsh` 中的 LibreOffice、Web UI、语音模型、LLM SDK 与遥测依赖，仅保留纯 CUA 运行时（121 个依赖包、约 127 MB，较完整版减重 **90.3%**，MCP 冷启动握手提速至 **~4.3 秒**）。
4. **后台防鼠标冲突 + 打字避让调优（`dsh-home-template/profiles/cua-mcp/cordis.patch.yml`）**：将 Windows `inputGap` 调整为仅监听键盘（`events: keyboard`，`activate: 1500ms`，`useSystemInput: 800ms`，`maxWaitMs: 5000`），用户动鼠标不会打断后台 CUA 任务，正在打字时也不会被后台抢焦点插队。

---

## 目录结构

```text
computer-control-A/
├── plugin.json                     # Antigravity 插件清单
├── mcp_config.template.json        # MCP 配置模板（install.ps1 会生成本机绝对路径版 mcp_config.json）
├── install.ps1                     # Windows 一键安装脚本（隔离安装依赖 + 构建虚拟屏 + 写入配置）
├── assets/logo.svg                 # 插件图标（源自 DeepSeek Harness cua-mcp/icon.svg / Lucide ISC）
├── rules/AGENTS.md                 # 桌面自动化与浏览器工具分工规则
├── skills/deepseek-cua/SKILL.md    # Agent 操作指引
├── dsh-home-template/              # 隔离 DSH_HOME 初始配置（含防鼠标冲突 inputGap 补丁）
├── runtime/                        # 极简 CUA 隔离运行时（boot-cua-mcp.mjs，仅 ~127 MB、4 秒冷启）
├── preview/                        # 「电脑操控虚拟屏」、悬浮画中画小窗与目标窗口发光覆盖层
│   ├── capture-worker.ps1          # DPI 感知 Windows PrintWindow 后台抓帧进程
│   ├── floating-pip.ps1            # 可自由拖动/缩放/自动跟窗/12 FPS 的 Windows 原生置顶悬浮小窗
│   ├── window-overlay.ps1          # 32 位每像素透明点击穿透覆盖层（原位蓝色发光边框 + 底部胶囊 + 虚拟鼠标）
│   ├── server.mjs                  # stdio MCP App 服务端（open_cua_preview，支持 floating=true）
│   ├── build.mjs                   # esbuild 单文件 HTML 打包脚本
│   └── ui/app.ts                   # 虚拟屏交互界面
├── LICENSE                         # MIT License
└── THIRD_PARTY_NOTICES.md          # 第三方开源组件与完整协议声明
```

---

## 环境要求与一键安装（Windows x64）

### 前置依赖
- **Windows 10 / 11 (x64)**（`@deepseek-ai/dsh-cua-windows` npm 包内置已签名的 `win-x64` 助手；ARM64 需按上游文档自行编译并配置 `helperPath`）
- **Node.js >= 20**
- **pnpm**（`npm install -g pnpm`）
- **Antigravity** 桌面客户端

### 安装步骤

```powershell
git clone https://github.com/fbi16131/computer-control-A.git
cd computer-control-A
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

安装脚本会自动完成以下工作（目标目录默认 `%USERPROFILE%\.gemini\config\plugins\deepseek-cua`）：
1. 复制插件清单、规则、技能与虚拟屏源码；
2. 在插件内部的 `runtime/` 安装隔离的 `@deepseek-ai/dsh@0.4.0-rc.2`（不污染全局环境）；
3. 在插件内部的 `preview/` 安装 MCP App 依赖并打包单文件 `preview/dist/app.html`；
4. 初始化隔离目录 `dsh-home/` 并写入防鼠标冲突的 `cordis.patch.yml`；
5. 生成指向本机隔离路径的 `mcp_config.json`。

安装完成后，Antigravity 会自动发现 `deepseek-cua` 插件（包含 `deepseek-cua_cua-mcp` 与 `deepseek-cua_cua-preview` 两个 MCP 服务）。若界面缓存未刷新，重启一次 Antigravity 即可。

---

## 使用方式

- **桌面自动化**：直接向 Agent 下达针对本机桌面应用的指令（如「用 DeepSeek CUA 查看当前运行窗口」「打开微信文件传输助手输入测试文字」）。Agent 会按规则先调用 `cua_get_api_reference`，再通过 `cua_run_code` 在后台操作。
- **CUA 虚拟屏**：Agent 调用 `open_cua_preview` 时会在右侧边栏自动打开 **CUA 虚拟屏**，你也可以随时从 Antigravity 右侧栏 `+` 菜单或左侧栏手动打开，自由切换监控窗口、调整 `0.5 / 1 / 2 FPS`、暂停或一键后台还原最小化窗口。
- **完全卸载**：在 Antigravity 插件页卸载 `deepseek-cua`，或直接删除 `%USERPROFILE%\.gemini\config\plugins\deepseek-cua\` 目录即可彻底清理，不留任何系统残留。

---

## 安全与权限配置说明

1. **`DSH_CUA_CONSENT` 权限模式**：
   - 安装脚本默认在 `mcp_config.json` 中写入 `"DSH_CUA_CONSENT": "allow"`，以兼容尚未实现 MCP 2025 表单 Elicitation 的客户端（否则默认 `"elicit"` 模式会直接报错 `ELICITATION_UNSUPPORTED`）。
   - 如果你的客户端支持 MCP 表单 Elicitation，可将其改为 `"elicit"` 以对每次应用访问进行弹窗授权。
2. **禁用系统级键鼠输入（仅保留后台窗口消息）**：
   - 如需更严格的隔离，可在 `dsh-home/profiles/cua-mcp/cordis.patch.yml` 的 `cua-mcp-provider-windows.config` 下添加 `blockSystemInput: true`。
3. **使用边界**：
   - 请仅在你有权控制的本机环境中用于合法的个人效率自动化与调试；禁止用于绕过访问控制、验证码、反爬校验或未经授权的系统操作。
   - 请勿将包含本地会话日志与截图附件的 `dsh-home/` 目录提交到公共代码仓库（`.gitignore` 已默认排除）。

---

## 开源声明与免责声明（Open-Source License & Disclaimer）

- **本项目协议**：本仓库中的原创代码与配置（插件封装、安装脚本、CUA 虚拟屏 MCP App、技能与规则文档）均采用 **[MIT License](./LICENSE)** 开源发布。
- **第三方组件协议**：本项目依赖的上游开源项目（包括但不限于 DeepSeek Harness、Lucide Icons、Model Context Protocol SDK、esbuild）均遵循其各自的原始开源协议，完整版权与许可文本详见 [THIRD_PARTY_NOTICES.md](./THIRD_PARTY_NOTICES.md)。
- **非官方声明（No Affiliation）**：本项目为社区个人维护的非官方集成插件，**与 DeepSeek AI 及 Google Antigravity 官方均无任何隶属、合作、赞助或背书关系**。文中提及的所有产品名称与商标均归其各自权利人所有。
- **免责声明**：本软件按「原样（AS IS）」提供，不附带任何明示或暗示的担保。桌面自动化工具具备操作本地图形界面的能力，使用者需自行评估风险并对通过本插件执行的一切本地操作承担全部责任。

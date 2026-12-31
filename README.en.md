# Antigravity Computer Control Plugin

[中文](./README.md) | [English](./README.en.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)
[![Platform: Windows x64](https://img.shields.io/badge/Platform-Windows%20x64-0078D6.svg)](#requirements--one-click-install-windows-x64)
[![MCP: Stdio + MCP App](https://img.shields.io/badge/MCP-Stdio%20%2B%20MCP%20App-22c55e.svg)](#repository-structure)

A native **Windows desktop automation & computer-use plugin for Antigravity**, featuring a **silent background live virtual screen** (Antigravity MCP App) and **mouse non-conflict input tuning**. Core desktop control is powered by the official Computer Use MCP server (`packages/computer-use/cua-mcp`) from [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness).

> **Self-Contained & Zero-Intrusion**: Installs an isolated `@deepseek-ai/dsh` CLI runtime and private `DSH_HOME` strictly inside the plugin folder. **No DeepSeek Harness Desktop app required**, and it never touches or conflicts with any existing global `dsh` installation or `~/.dsh` data.

---

## Highlights

- **90% Slimmer & 5× Faster Runtime**: Ships a dedicated minimal launcher (`runtime/boot-cua-mcp.mjs`) that strips out LibreOffice, Web UI, voice models, LLM SDKs, and telemetry — cutting runtime size from `1.32 GB` to **~127 MB** (121 packages) and MCP cold start from `21s` to **~4.3s**.
- **No Mouse Conflicts & Typing Protection**: Pre-tuned Windows `inputGap` (`events: keyboard`, `activate: 1500ms`, `useSystemInput: 800ms`, `maxWaitMs: 5000`) plus background `PostMessage` / UI Automation actions mean moving or clicking your mouse never interrupts background CUA tasks while active typing is never cut off.
- **Smart Focus-Guard & Target-Window Cobalt Glow Overlay (`window-overlay.ps1`)**:
  - Built-in `EVENT_SYSTEM_FOREGROUND` **Focus-Guard** (`DSH_CUA_FOCUS_GUARD=off` to disable) catches accidental background-triggered popups (such as WeChat opening `WeChatAppEx` article windows after a background click) and snaps them back behind your active window while restoring keyboard focus within milliseconds — without fighting manual clicks, `Alt+Tab`, or explicit `activate()` calls.
  - Per-Pixel Alpha (`UpdateLayeredWindow` + `WS_EX_TRANSPARENT` click-through) cobalt inward glow border, floating bottom status pill, and virtual cursor that strictly skips TopMost/cloaked windows in Z-order and auto-hides whenever the target window is covered by your foreground app (`DSH_CUA_OVERLAY=off` to disable).
- **Side-Pane + 12 FPS Draggable Floating PiP with Auto-Follow**: Built-in Antigravity side-pane MCP App plus a one-click **native always-on-top floating PiP window** (`preview/floating-pip.ps1`) powered by DPI-aware `PrintWindow(PW_RENDERFULLCONTENT)` and Cordis event bridging (`cua/operation-submit` & `cua/operation-prepare`) — automatically follows the exact HWND being operated, adapts to ~12 FPS during activity, with **zero focus stealing (`WS_EX_NOACTIVATE`)** and never logging raw typed text.
- **Clean Desktop vs. Browser Separation**: Ships with Antigravity rules (`rules/AGENTS.md`) and a guided skill (`skills/deepseek-cua/SKILL.md`) so native desktop apps use CUA while web pages stay on browser tools.

---

## Upstream Open-Source Attribution

Core Windows Computer Use capabilities come from **[deepseek-ai/deepseek-harness](https://github.com/deepseek-ai/deepseek-harness)** (MIT License, Copyright (c) 2026 DeepSeek):

| Upstream Path / Package | Role | License |
| :--- | :--- | :--- |
| `packages/computer-use/cua-mcp` (`@deepseek-ai/dsh-cua-mcp`) | Official standalone stdio MCP server (`dsh --profile cua-mcp`) exposing `cua_get_api_reference`, `cua_run_code`, and `cua_reset` | MIT |
| `packages/computer-use/cua-windows` (`@deepseek-ai/dsh-cua-windows`) | Native Windows UI Automation & background window control driver with signed `win-x64` helper | MIT |
| `packages/computer-use/cua` (`@deepseek-ai/dsh-cua`) | Shared Computer Use object API, consent layer, and TypeScript REPL runtime | MIT |
| `apps/cli` (`@deepseek-ai/dsh`) | Cordis profile launcher used solely to boot the minimal `cua-mcp` profile (no LLM adapter, Web UI, or Electron desktop app) | MIT |

Additional components & original additions in this repository:
- Antigravity plugin packaging (`plugin.json`, `mcp_config.template.json`, `install.ps1`, `skills/`, `rules/`)
- Silent background live virtual screen MCP App (`preview/`, built with `@modelcontextprotocol/ext-apps` & `esbuild`)
- Windows mouse non-conflict `cordis.patch.yml` profile template

Full third-party copyright and license notices (including Lucide Icons ISC license) are listed in [THIRD_PARTY_NOTICES.md](./THIRD_PARTY_NOTICES.md).

---

## Repository Structure

```text
computer-control-A/
├── plugin.json                     # Antigravity plugin manifest
├── mcp_config.template.json        # Portable MCP config template
├── install.ps1                     # One-click Windows installer
├── assets/logo.svg                 # Plugin icon (reused from DeepSeek Harness / Lucide ISC)
├── rules/AGENTS.md                 # Desktop vs. browser automation boundary rules
├── skills/deepseek-cua/SKILL.md    # Agent workflow instructions
├── dsh-home-template/              # Isolated DSH_HOME template with mouse non-conflict inputGap
├── runtime/                        # Isolated @deepseek-ai/dsh dependency manifest
├── preview/                        # Live Virtual Screen MCP App (server + UI + DPI-aware capture worker)
├── LICENSE                         # MIT License
└── THIRD_PARTY_NOTICES.md          # Complete upstream open-source notices
```

---

## Requirements & One-Click Install (Windows x64)

### Prerequisites
- **Windows 10 / 11 (x64)** (`@deepseek-ai/dsh-cua-windows` ships a signed `win-x64` binary; ARM64 requires building the helper per upstream docs and configuring `helperPath`)
- **Node.js >= 20**
- **pnpm** (`npm install -g pnpm`)
- **Antigravity** desktop app

### Install

```powershell
git clone https://github.com/fbi16131/computer-control-A.git
cd computer-control-A
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

The installer copies the plugin to `%USERPROFILE%\.gemini\config\plugins\deepseek-cua`, installs the isolated runtime & preview dependencies, builds the single-file MCP App HTML, initializes `dsh-home/` with mouse non-conflict tuning, and writes `mcp_config.json`.

Restart or refresh Antigravity if the plugin or the **CUA 虚拟屏** side pane does not appear immediately.

---

## Security & Configuration

- **`DSH_CUA_CONSENT`**: Defaults to `"allow"` in generated `mcp_config.json` for compatibility with MCP clients that do not implement MCP 2025 form elicitation (otherwise `"elicit"` raises `ELICITATION_UNSUPPORTED`). Pass `-ConsentMode elicit` to `install.ps1` if your client supports form elicitation.
- **Disable System Input**: To restrict CUA strictly to background window messages, add `blockSystemInput: true` under `cua-mcp-provider-windows.config` in `dsh-home/profiles/cua-mcp/cordis.patch.yml`.
- **Privacy**: Never commit `dsh-home/` (local session logs and screenshots) to public repositories (excluded by `.gitignore`).

---

## License & Disclaimer

- **License**: Original wrapper code, installer, skills, rules, and virtual screen MCP App in this repository are licensed under the **[MIT License](./LICENSE)**. Upstream packages remain under their respective licenses ([THIRD_PARTY_NOTICES.md](./THIRD_PARTY_NOTICES.md)).
- **No Affiliation**: This is an independent, unofficial community plugin and is **not affiliated with, endorsed by, or sponsored by DeepSeek AI or Google Antigravity**.
- **Disclaimer**: Provided "AS IS" without warranty of any kind. Users are solely responsible for actions executed on their local machine via desktop automation.

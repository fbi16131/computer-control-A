---
name: deepseek-cua
description: Drive native Windows desktop applications via the DeepSeek Harness Computer Use MCP server (cua_get_api_reference, cua_run_code, cua_reset) with a live silent background virtual screen (open_cua_preview). Use when the user asks to observe, inspect, screenshot, or automate local desktop GUI applications outside the browser.
---

# DeepSeek Computer Use (CUA)

This plugin connects Antigravity to two companion MCP servers:

- **`deepseek-cua_cua-mcp`** (`@deepseek-ai/dsh-cua-mcp`, `dsh --profile cua-mcp`):
  - `cua_get_api_reference` — Returns the complete `cua` TypeScript API reference and platform operating rules.
  - `cua_run_code` — Executes TypeScript statements against the global `cua` object in a persistent per-connection Node environment and returns anything passed to `inspect(...)` (text and inline screenshots).
  - `cua_reset` — Cancels any running program and clears retained variables, imports, and app/window handles without touching desktop apps.
- **`deepseek-cua_cua-preview`** (MCP App side-pane virtual screen):
  - `open_cua_preview` — Opens or updates the **"CUA 虚拟屏"** live preview panel in Antigravity's side pane using silent DPI-aware Windows `PrintWindow` capture (no WGC border, no focus steal, no mouse interference).

## Operating Procedure

1. **Always fetch the API reference first.** Call `cua_get_api_reference` before the first `cua_run_code` call in a conversation (and again if context was compacted or a method name fails). Do not guess `cua` method signatures.
2. **Open the live virtual screen when helpful.** When starting an interactive desktop automation task (e.g. controlling WeChat, Excel, or Notepad), call `open_cua_preview({ windowTitle: "<target>" })` so the user can watch live background progress in the side pane without interrupting their own work.
3. **Prefer background, non-disruptive actions.** Keep `useSystemInput` false/omitted for `click`, `mouseMove`, and `pressKey` so operations run in the background via UI Automation / `PostMessage` without colliding with the user's mouse. The profile's `inputGap` is configured with `events: keyboard` so user mouse activity does not interrupt background `typeText` / `paste`.
4. **Keep observation explicit.** On Windows, accessibility trees (`window.getAccessibilityTree()`) and screenshots (`window.getScreenshot()`) are window-scoped. Pass values or screenshots to `inspect(...)` so they are returned in the tool result.
5. **Confirm before destructive actions.** Because `DSH_CUA_CONSENT` may be set to `allow`, always verify intent with the user before triggering irreversible desktop actions (deleting files, sending messages/emails, submitting orders/payments, changing system settings, or closing unsaved work).
6. **Do not pass sandbox-escalation fields.** `cua-mcp` rejects `sandbox_permissions` and `justification`; omit them from `cua_run_code` arguments.
7. **Reset cleanly between unrelated tasks.** Call `cua_reset` if handles become stale, a program gets stuck, or you want a fresh runtime state for a new task.

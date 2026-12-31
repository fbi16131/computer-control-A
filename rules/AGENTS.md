# DeepSeek CUA (Windows Desktop Automation) Boundary Rules

- **Scope separation (avoid browser tool conflicts):**
  - Use `deepseek-cua` (`cua_get_api_reference`, `cua_run_code`, `cua_reset`) **only for native Windows desktop applications** (e.g., WeChat, Excel/WPS, Notepad, ERP clients, local desktop utilities, OS dialogs) that cannot be automated via CLI or browser tools.
  - For **web pages, web apps, or browser automation**, keep using Antigravity's built-in `browser` subagent or `chrome-devtools` MCP — do **not** use `deepseek-cua` to click around inside a web browser unless the user explicitly asks for desktop-level browser window control.
- **API reference first:** Call `cua_get_api_reference` once at the start of any desktop automation session before writing `cua_run_code` scripts.
- **Least-disruption workflow:** Prefer Windows UI Automation (UIA) inspection and element actions (`getState`, `listActions`, `invoke`, `setValue`) over activating windows, stealing foreground focus, or dispatching raw mouse/keyboard coordinates. During background tasks, avoid repeatedly clicking cards/links inside chat apps (such as WeChat公众号 cards) that make the target app spawn a foreground viewer window (`WeChatAppEx`); prefer copying the link (e.g. right-click → copy link) or reading via UIA when possible.
- **Reset on stale state:** If a desktop automation script leaves an app handle or runtime environment in an unhealthy state, call `cua_reset` to recreate a clean runtime while preserving granted app permissions.

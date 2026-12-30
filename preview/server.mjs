import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { Server } from "@modelcontextprotocol/server";
import { StdioServerTransport } from "@modelcontextprotocol/server/stdio";

const ROOT = dirname(fileURLToPath(import.meta.url));
const APP_URI = "ui://cua-preview/app.html";
const APP_HTML_PATH = join(ROOT, "dist", "app.html");
const WORKER_SCRIPT = join(ROOT, "capture-worker.ps1");
const FLOATING_SCRIPT = join(ROOT, "floating-pip.ps1");
const DEFAULT_STATE_FILE = process.env.DSH_CUA_LIVE_STATE_FILE || join(ROOT, "..", "dsh-home", "cua-live-state.json");

class CaptureWorker {
  constructor() {
    this.proc = null;
    this.readyPromise = null;
    this.nextId = 1;
    this.pending = new Map();
    this.stdoutBuf = "";
  }

  ensureStarted() {
    if (this.proc && !this.proc.killed && this.proc.exitCode === null) {
      return this.readyPromise;
    }
    this.stdoutBuf = "";
    const child = spawn(
      "powershell.exe",
      ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", WORKER_SCRIPT],
      { stdio: ["pipe", "pipe", "pipe"], windowsHide: true }
    );
    this.proc = child;

    let resolveReady;
    let rejectReady;
    let isReady = false;
    this.readyPromise = new Promise((res, rej) => {
      resolveReady = res;
      rejectReady = rej;
    });

    const readyTimer = setTimeout(() => {
      if (!isReady) rejectReady(new Error("Capture worker startup timed out"));
    }, 20000);

    let stderrBuf = "";
    child.stderr.on("data", (d) => {
      stderrBuf += d.toString();
      if (stderrBuf.length > 8192) stderrBuf = stderrBuf.slice(-8192);
    });

    child.stdout.on("data", (chunk) => {
      this.stdoutBuf += chunk.toString("utf8");
      let idx;
      while ((idx = this.stdoutBuf.indexOf("\n")) !== -1) {
        const line = this.stdoutBuf.slice(0, idx).trim();
        this.stdoutBuf = this.stdoutBuf.slice(idx + 1);
        if (!line) continue;
        try {
          const msg = JSON.parse(line);
          if (!isReady && msg.ready) {
            isReady = true;
            clearTimeout(readyTimer);
            resolveReady();
            continue;
          }
          if (msg.id !== undefined && this.pending.has(msg.id)) {
            const { resolve, timer } = this.pending.get(msg.id);
            clearTimeout(timer);
            this.pending.delete(msg.id);
            resolve(msg.result);
          }
        } catch {
          // ignore non-JSON line
        }
      }
    });

    child.on("exit", (code) => {
      clearTimeout(readyTimer);
      const err = new Error(`Capture worker exited (${code}): ${stderrBuf.trim()}`);
      if (!isReady) rejectReady(err);
      for (const { reject, timer } of this.pending.values()) {
        clearTimeout(timer);
        reject(err);
      }
      this.pending.clear();
      if (this.proc === child) this.proc = null;
    });

    return this.readyPromise;
  }

  async request(cmd, params = {}, timeoutMs = 15000) {
    await this.ensureStarted();
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`Capture worker timeout on ${cmd}`));
      }, timeoutMs);
      this.pending.set(id, { resolve, reject, timer });
      this.proc.stdin.write(JSON.stringify({ id, cmd, ...params }) + "\n");
    });
  }

  dispose() {
    if (this.proc && !this.proc.killed) {
      try { this.proc.stdin.end(); } catch {}
      try { this.proc.kill(); } catch {}
    }
    this.proc = null;
  }
}

class FloatingPipManager {
  constructor() {
    this.proc = null;
  }

  close() {
    if (this.proc && !this.proc.killed && this.proc.exitCode === null) {
      try { this.proc.kill(); } catch {}
    }
    this.proc = null;
    return { ok: true, open: false };
  }

  open({ hwnd = "", windowTitle = "", intervalMs = 220 } = {}) {
    this.close();
    const psArgs = [
      "-NoProfile",
      "-STA",
      "-WindowStyle",
      "Hidden",
      "-ExecutionPolicy",
      "Bypass",
      "-File",
      FLOATING_SCRIPT,
      "-StateFile",
      DEFAULT_STATE_FILE,
      "-IntervalMs",
      String(Math.max(120, Math.min(3000, Number(intervalMs) || 220))),
    ];
    if (hwnd) psArgs.push("-Hwnd", String(hwnd));
    else if (windowTitle) psArgs.push("-WindowTitle", String(windowTitle));

    const child = spawn("powershell.exe", psArgs, {
      stdio: "ignore",
      windowsHide: true,
    });
    this.proc = child;
    child.on("exit", () => {
      if (this.proc === child) this.proc = null;
    });
    return { ok: true, open: true, pid: child.pid, hwnd: String(hwnd || "") };
  }

  isOpen() {
    return Boolean(this.proc && !this.proc.killed && this.proc.exitCode === null);
  }
}

const worker = new CaptureWorker();
const floatingPip = new FloatingPipManager();

const AUX_PROCESS_RE = /wechatappex|webview|helper|updater|crash|devtools/i;

function pickBestWindow(windows, { hwnd = "", windowTitle = "", processName = "" } = {}) {
  if (!Array.isArray(windows) || windows.length === 0) return null;
  if (hwnd) {
    const exactHwnd = windows.find((w) => String(w.hwnd) === String(hwnd));
    if (exactHwnd) return exactHwnd;
  }
  const pQuery = (processName || "").trim().toLowerCase();
  const tQuery = (windowTitle || "").trim().toLowerCase();

  const score = (w) => {
    const title = String(w.title || "").toLowerCase();
    const proc = String(w.processName || "").toLowerCase();
    let s = 0;
    if (pQuery) {
      if (proc === pQuery) s += 100;
      else if (proc.includes(pQuery)) s += 50;
    }
    if (tQuery) {
      if (title === tQuery) s += 80;
      else if (title.includes(tQuery)) s += 40;
      if (proc === tQuery) s += 60;
      else if (proc.includes(tQuery)) s += 25;
      // Special bonus: when searching for 微信/WeChat, strongly prefer main Weixin/WeChat client over embedded article browser WeChatAppEx
      if (/微信|weixin|wechat/.test(tQuery) && /^(weixin|wechat)$/.test(proc)) s += 60;
    }
    if (AUX_PROCESS_RE.test(proc)) s -= 45;
    if (!w.isMinimized) s += 5;
    return s;
  };

  if (pQuery || tQuery) {
    const ranked = windows
      .map((w) => ({ w, s: score(w) }))
      .filter((x) => x.s > 0)
      .sort((a, b) => b.s - a.s);
    if (ranked.length > 0) return ranked[0].w;
  }
  return windows.find((w) => !AUX_PROCESS_RE.test(String(w.processName || ""))) ?? windows[0];
}

const TOOLS = [
  {
    name: "open_cua_preview",
    title: "CUA 虚拟屏",
    description:
      "Open or update the live silent background preview (CUA 虚拟屏) for a Windows desktop application (e.g. 微信). Runs in the background without moving the user's mouse, stealing focus, or showing the Windows WGC capture border. Set floating=true to also launch a draggable, resizable always-on-top Picture-in-Picture window.",
    inputSchema: {
      type: "object",
      properties: {
        windowTitle: {
          type: "string",
          description: "Optional window title or process keyword to pre-select (e.g. '微信').",
        },
        hwnd: {
          type: "string",
          description: "Optional Windows HWND string to pre-select (exact window ID from cua.getWindows()).",
        },
        processName: {
          type: "string",
          description: "Optional process name to disambiguate windows with identical titles (e.g. 'Weixin' vs 'WeChatAppEx').",
        },
        fps: {
          type: "number",
          description: "Optional refresh rate in FPS (0.5, 1, or 2; default 1).",
        },
        floating: {
          type: "boolean",
          description: "If true, also launch a draggable, resizable always-on-top native Windows floating PiP window.",
        },
      },
    },
    _meta: {
      ui: {
        resourceUri: APP_URI,
      },
      "com.google.antigravity/ui": {
        entrypoints: [
          { type: "aux_pane", title: "CUA 虚拟屏" },
          { type: "global", title: "CUA 虚拟屏" },
        ],
      },
    },
  },
  {
    name: "cua_preview_list_windows",
    title: "List previewable desktop windows",
    description: "App-only: list top-level Windows desktop windows for the CUA virtual screen.",
    inputSchema: { type: "object", properties: {} },
    _meta: { ui: { visibility: ["app"] } },
  },
  {
    name: "cua_preview_capture",
    title: "Capture background window frame",
    description: "App-only: capture a single JPEG frame from a Windows HWND via PrintWindow.",
    inputSchema: {
      type: "object",
      properties: {
        hwnd: { type: "string" },
        maxWidth: { type: "number" },
        quality: { type: "number" },
      },
      required: ["hwnd"],
    },
    _meta: { ui: { visibility: ["app"] } },
  },
  {
    name: "cua_preview_restore_window",
    title: "Restore minimized window in background",
    description: "App-only: restore a minimized Windows HWND with SW_SHOWNOACTIVATE.",
    inputSchema: {
      type: "object",
      properties: {
        hwnd: { type: "string" },
      },
      required: ["hwnd"],
    },
    _meta: { ui: { visibility: ["app"] } },
  },
  {
    name: "cua_preview_open_floating",
    title: "Open draggable floating PiP window",
    description: "App-only: launch a native always-on-top draggable and resizable floating PiP window.",
    inputSchema: {
      type: "object",
      properties: {
        hwnd: { type: "string" },
        windowTitle: { type: "string" },
        intervalMs: { type: "number" },
      },
    },
    _meta: { ui: { visibility: ["app"] } },
  },
  {
    name: "cua_preview_close_floating",
    title: "Close floating PiP window",
    description: "App-only: close the active native floating PiP window.",
    inputSchema: { type: "object", properties: {} },
    _meta: { ui: { visibility: ["app"] } },
  },
];

const server = new Server(
  { name: "deepseek_cua_preview", version: "1.1.0" },
  {
    capabilities: {
      tools: { listChanged: false },
      resources: { listChanged: false },
    },
  }
);

server.setRequestHandler("tools/list", () => ({ tools: TOOLS }));

server.setRequestHandler("resources/list", () => ({
  resources: [
    {
      uri: APP_URI,
      name: "CUA 虚拟屏",
      description: "Live silent background Windows window preview for Computer Control",
      mimeType: "text/html;profile=mcp-app",
      _meta: {
        ui: {
          prefersBorder: false,
        },
      },
    },
  ],
}));

server.setRequestHandler("resources/read", (request) => {
  if (request.params.uri !== APP_URI) {
    throw new Error(`Unknown resource URI: ${request.params.uri}`);
  }
  const html = readFileSync(APP_HTML_PATH, "utf8");
  return {
    contents: [
      {
        uri: APP_URI,
        mimeType: "text/html;profile=mcp-app",
        text: html,
        _meta: {
          ui: {
            prefersBorder: false,
          },
        },
      },
    ],
  };
});

server.setRequestHandler("tools/call", async (request) => {
  const { name, arguments: args = {} } = request.params;
  if (name === "open_cua_preview") {
    const windowTitle = typeof args.windowTitle === "string" ? args.windowTitle : "";
    let hwnd = typeof args.hwnd === "string" ? args.hwnd : "";
    const processName = typeof args.processName === "string" ? args.processName : "";
    const fps = typeof args.fps === "number" ? args.fps : 1;
    const floating = Boolean(args.floating);
    let resolvedLabel = windowTitle;

    if (!hwnd && (windowTitle || processName || floating)) {
      try {
        const listed = await worker.request("list");
        const best = pickBestWindow(listed?.windows, { hwnd, windowTitle, processName });
        if (best) {
          hwnd = String(best.hwnd);
          resolvedLabel = `${best.title} (${best.processName || "app"})`;
        }
      } catch {
        // fallback to raw title if list fails
      }
    }

    if (floating) {
      floatingPip.open({ hwnd, windowTitle, intervalMs: 250 });
    }
    const modeNote = floating
      ? "，并已弹出可自由拖动缩放的桌面悬浮画中画小窗（不抢焦点）。"
      : "（后台无边框采集，不抢鼠标焦点；可点击工具栏「悬浮小窗」弹出自由拖动浮窗）。";
    const summary = resolvedLabel
      ? `已打开电脑操控虚拟屏并锁定窗口「${resolvedLabel}」[HWND:${hwnd || "auto"}]${modeNote}`
      : `已打开电脑操控虚拟屏${modeNote}`;
    return {
      content: [{ type: "text", text: summary }],
      structuredContent: { windowTitle, hwnd, processName, fps, floatingOpen: floatingPip.isOpen() },
    };
  }

  if (name === "cua_preview_list_windows") {
    const res = await worker.request("list");
    return {
      content: [{ type: "text", text: JSON.stringify(res) }],
      structuredContent: { ...res, floatingOpen: floatingPip.isOpen() },
    };
  }

  if (name === "cua_preview_capture") {
    const res = await worker.request("capture", {
      hwnd: String(args.hwnd ?? ""),
      maxWidth: typeof args.maxWidth === "number" ? args.maxWidth : 1080,
      quality: typeof args.quality === "number" ? args.quality : 78,
    });
    return {
      content: [{ type: "text", text: res.ok ? `Captured ${res.width}x${res.height}` : String(res.error) }],
      structuredContent: { ...res, floatingOpen: floatingPip.isOpen() },
    };
  }

  if (name === "cua_preview_restore_window") {
    const res = await worker.request("restore", {
      hwnd: String(args.hwnd ?? ""),
    });
    return {
      content: [{ type: "text", text: JSON.stringify(res) }],
      structuredContent: res,
    };
  }

  if (name === "cua_preview_open_floating") {
    const res = floatingPip.open({
      hwnd: typeof args.hwnd === "string" ? args.hwnd : "",
      windowTitle: typeof args.windowTitle === "string" ? args.windowTitle : "",
      intervalMs: typeof args.intervalMs === "number" ? args.intervalMs : 250,
    });
    return {
      content: [{ type: "text", text: JSON.stringify(res) }],
      structuredContent: res,
    };
  }

  if (name === "cua_preview_close_floating") {
    const res = floatingPip.close();
    return {
      content: [{ type: "text", text: JSON.stringify(res) }],
      structuredContent: res,
    };
  }

  return {
    content: [{ type: "text", text: `Unknown tool: ${name}` }],
    isError: true,
  };
});

function cleanup() {
  floatingPip.close();
  worker.dispose();
}

process.stdin.on("end", () => {
  cleanup();
  process.exit(0);
});
process.on("SIGTERM", () => {
  cleanup();
  process.exit(0);
});
process.on("SIGINT", () => {
  cleanup();
  process.exit(0);
});

const transport = new StdioServerTransport();
await server.connect(transport);

import {
  App,
  applyDocumentTheme,
  applyHostStyleVariables,
} from "@modelcontextprotocol/ext-apps";

interface WinItem {
  hwnd: string;
  title: string;
  processName: string;
  width: number;
  height: number;
  isMinimized: boolean;
}

const app = new App({ name: "电脑操控虚拟屏", version: "1.1.0" }, {});

const $select = document.getElementById("win-select") as HTMLSelectElement;
const $fps = document.getElementById("fps-select") as HTMLSelectElement;
const $floatBtn = document.getElementById("float-btn") as HTMLButtonElement;
const $toggleBtn = document.getElementById("toggle-btn") as HTMLButtonElement;
const $refreshListBtn = document.getElementById("refresh-list-btn") as HTMLButtonElement;
const $restoreBtn = document.getElementById("restore-btn") as HTMLButtonElement;
const $img = document.getElementById("preview-img") as HTMLImageElement;
const $placeholder = document.getElementById("placeholder") as HTMLDivElement;
const $placeholderTitle = document.getElementById("placeholder-title") as HTMLDivElement;
const $placeholderSub = document.getElementById("placeholder-sub") as HTMLDivElement;
const $dot = document.getElementById("status-dot") as HTMLSpanElement;
const $statusText = document.getElementById("status-text") as HTMLSpanElement;
const $metaText = document.getElementById("meta-text") as HTMLSpanElement;

let windows: WinItem[] = [];
let selectedHwnd = "";
let preferredTitle = "";
let streaming = true;
let floatingOpen = false;
let intervalMs = 1000;
let timer: number | null = null;
let inFlight = false;
let connected = false;

function syncFloatButton() {
  $floatBtn.textContent = floatingOpen ? "关闭浮窗" : "悬浮小窗";
  $floatBtn.classList.toggle("btn-active", floatingOpen);
}

function setStatus(kind: "live" | "paused" | "warn", text: string) {
  $dot.className = `dot dot-${kind}`;
  $statusText.textContent = text;
}

function showPlaceholder(title: string, sub: string, showRestore = false) {
  $img.style.display = "none";
  $placeholder.style.display = "flex";
  $placeholderTitle.textContent = title;
  $placeholderSub.textContent = sub;
  $restoreBtn.style.display = showRestore ? "inline-flex" : "none";
}

function showFrame(dataUrl: string) {
  $placeholder.style.display = "none";
  $restoreBtn.style.display = "none";
  $img.style.display = "block";
  $img.src = dataUrl;
}

function extractStructured(result: unknown): Record<string, unknown> {
  const r = result as { structuredContent?: Record<string, unknown>; content?: Array<{ type?: string; text?: string }> };
  if (r?.structuredContent && typeof r.structuredContent === "object") {
    return r.structuredContent;
  }
  const textBlock = r?.content?.find((c) => c.type === "text" && typeof c.text === "string");
  if (textBlock?.text) {
    try {
      return JSON.parse(textBlock.text) as Record<string, unknown>;
    } catch {
      return {};
    }
  }
  return {};
}

function pickInitialWindow() {
  if (windows.length === 0) {
    selectedHwnd = "";
    return;
  }
  if (selectedHwnd && windows.some((w) => w.hwnd === selectedHwnd)) {
    return;
  }
  const isAux = (p: string) => /wechatappex|webview|helper|updater|crash|devtools/i.test(p);
  if (preferredTitle) {
    const q = preferredTitle.toLowerCase();
    const candidates = windows.filter(
      (w) => w.title.toLowerCase().includes(q) || w.processName.toLowerCase().includes(q)
    );
    if (candidates.length > 0) {
      candidates.sort((a, b) => {
        const score = (w: WinItem) => {
          let s = 0;
          const t = w.title.toLowerCase();
          const p = w.processName.toLowerCase();
          if (t === q) s += 80;
          if (/微信|weixin|wechat/.test(q) && /^(weixin|wechat)$/.test(p)) s += 60;
          if (isAux(p)) s -= 45;
          if (!w.isMinimized) s += 5;
          return s;
        };
        return score(b) - score(a);
      });
      selectedHwnd = candidates[0].hwnd;
      return;
    }
  }
  const wechatMain = windows.find((w) => /^(weixin|wechat)$/i.test(w.processName));
  const wechatAny = windows.find((w) => /微信|weixin|wechat/i.test(`${w.title} ${w.processName}`) && !isAux(w.processName));
  selectedHwnd = (wechatMain ?? wechatAny ?? windows[0]).hwnd;
}

function renderWindowOptions() {
  $select.innerHTML = "";
  if (windows.length === 0) {
    const opt = document.createElement("option");
    opt.value = "";
    opt.textContent = "未发现可见桌面窗口";
    $select.appendChild(opt);
    return;
  }
  for (const w of windows) {
    const opt = document.createElement("option");
    opt.value = w.hwnd;
    const tag = w.isMinimized ? " [最小化]" : "";
    const label = w.title.length > 34 ? `${w.title.slice(0, 34)}…` : w.title;
    opt.textContent = `${label} (${w.processName || "app"})${tag}`;
    if (w.hwnd === selectedHwnd) opt.selected = true;
    $select.appendChild(opt);
  }
}

async function refreshWindows(autoSelect = true) {
  if (!connected) return;
  try {
    const res = await app.callServerTool({
      name: "cua_preview_list_windows",
      arguments: {},
    });
    const data = extractStructured(res);
    windows = Array.isArray(data.windows) ? (data.windows as WinItem[]) : [];
    if (typeof data.floatingOpen === "boolean") {
      floatingOpen = data.floatingOpen;
      syncFloatButton();
    }
    if (autoSelect) pickInitialWindow();
    renderWindowOptions();
    if (!selectedHwnd) {
      showPlaceholder("没有可预览的桌面窗口", "请先打开目标 Windows 应用，然后点击刷新列表。");
      setStatus("warn", "无窗口");
    }
  } catch (err) {
    setStatus("warn", "获取窗口列表失败");
    showPlaceholder("无法读取窗口列表", String(err));
  }
}

function scheduleNext() {
  if (timer !== null) {
    window.clearTimeout(timer);
    timer = null;
  }
  if (!streaming || !connected) return;
  timer = window.setTimeout(() => {
    void captureOnce();
  }, intervalMs);
}

async function captureOnce() {
  if (!connected || !selectedHwnd || inFlight) {
    scheduleNext();
    return;
  }
  inFlight = true;
  try {
    const res = await app.callServerTool({
      name: "cua_preview_capture",
      arguments: {
        hwnd: selectedHwnd,
        maxWidth: 1080,
        quality: 78,
      },
    });
    const data = extractStructured(res);
    if (typeof data.floatingOpen === "boolean" && data.floatingOpen !== floatingOpen) {
      floatingOpen = data.floatingOpen;
      syncFloatButton();
    }
    if (data.ok && typeof data.dataUrl === "string") {
      showFrame(data.dataUrl);
      const w = Number(data.width ?? 0);
      const h = Number(data.height ?? 0);
      const ms = Number(data.captureMs ?? 0);
      const now = new Date().toLocaleTimeString("zh-CN", { hour12: false });
      setStatus(streaming ? "live" : "paused", streaming ? "后台实时预览 · 不抢鼠标焦点" : "已暂停预览");
      $metaText.textContent = `${w}×${h} · ${ms}ms · ${now}`;
    } else if (data.error === "WINDOW_MINIMIZED") {
      setStatus("warn", "目标窗口已最小化");
      showPlaceholder(
        `${String(data.title || "目标窗口")} 已最小化`,
        "Windows 最小化窗口无绘制画面。点击下方按钮可在后台还原窗口（不抢走你的当前焦点）。",
        true
      );
      $metaText.textContent = "已最小化";
    } else if (data.error === "WINDOW_NOT_FOUND") {
      setStatus("warn", "窗口已关闭，正在刷新列表…");
      selectedHwnd = "";
      await refreshWindows(true);
    } else {
      setStatus("warn", `采集失败: ${String(data.error ?? "未知错误")}`);
      showPlaceholder("暂时无法抓取画面", String(data.error ?? "目标窗口不支持 PrintWindow"));
    }
  } catch (err) {
    setStatus("warn", "连接中断或调用失败");
    showPlaceholder("抓取异常", String(err));
  } finally {
    inFlight = false;
    scheduleNext();
  }
}

function applyLaunchPayload(raw: unknown) {
  const data = extractStructured(raw);
  if (typeof data.windowTitle === "string" && data.windowTitle.trim()) {
    preferredTitle = data.windowTitle.trim();
    selectedHwnd = "";
  }
  if (typeof data.hwnd === "string" && data.hwnd.trim()) {
    selectedHwnd = data.hwnd.trim();
  }
  if (typeof data.floatingOpen === "boolean") {
    floatingOpen = data.floatingOpen;
    syncFloatButton();
  }
  if (typeof data.fps === "number" && data.fps > 0) {
    intervalMs = Math.max(350, Math.round(1000 / data.fps));
    const optVal = String(intervalMs);
    if ([...$fps.options].some((o) => o.value === optVal)) {
      $fps.value = optVal;
    }
  }
  if (connected) {
    void refreshWindows(true).then(() => captureOnce());
  }
}

$select.addEventListener("change", () => {
  selectedHwnd = $select.value;
  void captureOnce();
  if (floatingOpen && selectedHwnd) {
    const win = windows.find((w) => w.hwnd === selectedHwnd);
    void app.callServerTool({
      name: "cua_preview_open_floating",
      arguments: { hwnd: selectedHwnd, windowTitle: win?.title ?? "", intervalMs: 250 },
    });
  }
});

$fps.addEventListener("change", () => {
  intervalMs = Number($fps.value) || 1000;
  scheduleNext();
});

$floatBtn.addEventListener("click", async () => {
  if (!connected) return;
  $floatBtn.disabled = true;
  try {
    if (floatingOpen) {
      await app.callServerTool({ name: "cua_preview_close_floating", arguments: {} });
      floatingOpen = false;
    } else {
      const win = windows.find((w) => w.hwnd === selectedHwnd);
      await app.callServerTool({
        name: "cua_preview_open_floating",
        arguments: {
          hwnd: selectedHwnd,
          windowTitle: win?.title ?? preferredTitle,
          intervalMs: 250,
        },
      });
      floatingOpen = true;
    }
    syncFloatButton();
  } finally {
    $floatBtn.disabled = false;
  }
});

$toggleBtn.addEventListener("click", () => {
  streaming = !streaming;
  $toggleBtn.textContent = streaming ? "暂停" : "继续";
  setStatus(streaming ? "live" : "paused", streaming ? "后台实时预览 · 不抢鼠标焦点" : "已暂停预览");
  if (streaming) {
    void captureOnce();
  } else if (timer !== null) {
    window.clearTimeout(timer);
    timer = null;
  }
});

$refreshListBtn.addEventListener("click", () => {
  void refreshWindows(false).then(() => captureOnce());
});

$restoreBtn.addEventListener("click", async () => {
  if (!selectedHwnd) return;
  $restoreBtn.disabled = true;
  try {
    await app.callServerTool({
      name: "cua_preview_restore_window",
      arguments: { hwnd: selectedHwnd },
    });
    await new Promise((r) => setTimeout(r, 350));
    await refreshWindows(false);
    await captureOnce();
  } finally {
    $restoreBtn.disabled = false;
  }
});

// Register handlers BEFORE connect() so no launch notification is missed.
app.ontoolinput = ({ arguments: args }) => {
  if (args && typeof args === "object") {
    applyLaunchPayload({ structuredContent: args });
  }
};

app.ontoolresult = (result) => {
  applyLaunchPayload(result);
};

app.onhostcontextchanged = (ctx) => {
  if (ctx.theme) applyDocumentTheme(ctx.theme);
  if (ctx.styles?.variables) applyHostStyleVariables(ctx.styles.variables);
};

async function main() {
  setStatus("paused", "正在连接虚拟屏…");
  syncFloatButton();
  await app.connect();
  connected = true;
  const ctx = app.getHostContext();
  if (ctx?.theme) applyDocumentTheme(ctx.theme);
  if (ctx?.styles?.variables) applyHostStyleVariables(ctx.styles.variables);
  await refreshWindows(true);
  await captureOnce();
}

void main().catch((err) => {
  setStatus("warn", "初始化失败");
  showPlaceholder("无法连接到 MCP 服务", String(err));
});

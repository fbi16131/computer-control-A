import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import * as esbuild from "esbuild";

const root = dirname(fileURLToPath(import.meta.url));
const distDir = join(root, "dist");
mkdirSync(distDir, { recursive: true });

const built = await esbuild.build({
  entryPoints: [join(root, "ui", "app.ts")],
  bundle: true,
  format: "esm",
  minify: true,
  write: false,
  target: ["es2022"],
});

const jsCode = built.outputFiles[0].text.replace(/<\/script/gi, "<\\/script");

const html = `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>DeepSeek CUA 虚拟屏</title>
  <style>
    * { box-sizing: border-box; }
    html, body {
      margin: 0;
      padding: 0;
      height: 100%;
      width: 100%;
      overflow: hidden;
      background: var(--color-background-primary, #111318);
      color: var(--color-text-primary, #e6e8ec);
      font-family: var(--font-sans, "Segoe UI", "Microsoft YaHei UI", system-ui, sans-serif);
      font-size: 13px;
    }
    .shell {
      display: flex;
      flex-direction: column;
      height: 100%;
      width: 100%;
    }
    .toolbar {
      display: flex;
      align-items: center;
      gap: 6px;
      padding: 8px 10px;
      border-bottom: 1px solid var(--color-border-secondary, rgba(128,128,128,0.22));
      background: var(--color-background-secondary, #181b22);
      flex-wrap: wrap;
    }
    .toolbar select, .toolbar button {
      height: 28px;
      border-radius: 6px;
      border: 1px solid var(--color-border-primary, rgba(128,128,128,0.32));
      background: var(--color-background-primary, #111318);
      color: var(--color-text-primary, #e6e8ec);
      font-size: 12px;
      padding: 0 8px;
      outline: none;
    }
    .toolbar select#win-select {
      flex: 1 1 180px;
      min-width: 120px;
    }
    .toolbar button {
      cursor: pointer;
      display: inline-flex;
      align-items: center;
      justify-content: center;
      padding: 0 10px;
      font-weight: 500;
    }
    .toolbar button:hover {
      background: var(--color-background-tertiary, rgba(128,128,128,0.16));
    }
    .stage {
      flex: 1;
      min-height: 0;
      display: flex;
      align-items: center;
      justify-content: center;
      padding: 10px;
      position: relative;
      overflow: hidden;
      background:
        radial-gradient(circle at 50% 0%, rgba(82, 105, 225, 0.08), transparent 60%),
        var(--color-background-primary, #0e1015);
    }
    #preview-img {
      display: none;
      max-width: 100%;
      max-height: 100%;
      object-fit: contain;
      border-radius: 8px;
      box-shadow: 0 8px 28px rgba(0, 0, 0, 0.32);
      border: 1px solid var(--color-border-secondary, rgba(128,128,128,0.22));
      background: #000;
    }
    .placeholder {
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      text-align: center;
      gap: 8px;
      max-width: 320px;
      padding: 20px;
      border-radius: 10px;
      border: 1px dashed var(--color-border-primary, rgba(128,128,128,0.35));
      background: var(--color-background-secondary, rgba(255,255,255,0.03));
    }
    .placeholder-title {
      font-weight: 600;
      font-size: 14px;
    }
    .placeholder-sub {
      font-size: 12px;
      line-height: 1.5;
      color: var(--color-text-secondary, #9aa0aa);
    }
    .restore-btn {
      display: none;
      margin-top: 6px;
      height: 30px;
      padding: 0 14px;
      border-radius: 6px;
      border: none;
      background: #3b82f6;
      color: #fff;
      font-size: 12px;
      font-weight: 600;
      cursor: pointer;
    }
    .restore-btn:hover { background: #2563eb; }
    .restore-btn:disabled { opacity: 0.6; cursor: wait; }
    .footer {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
      padding: 6px 10px;
      border-top: 1px solid var(--color-border-secondary, rgba(128,128,128,0.22));
      background: var(--color-background-secondary, #181b22);
      font-size: 11px;
      color: var(--color-text-secondary, #9aa0aa);
    }
    .status-group {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      min-width: 0;
      white-space: nowrap;
      overflow: hidden;
      text-overflow: ellipsis;
    }
    .dot {
      width: 8px;
      height: 8px;
      border-radius: 50%;
      flex-shrink: 0;
    }
    .dot-live { background: #22c55e; box-shadow: 0 0 8px rgba(34,197,94,0.65); }
    .dot-paused { background: #94a3b8; }
    .dot-warn { background: #f59e0b; }
    .meta {
      flex-shrink: 0;
      font-variant-numeric: tabular-nums;
    }
  </style>
</head>
<body>
  <div class="shell">
    <div class="toolbar">
      <select id="win-select" title="选择要监控的桌面窗口"></select>
      <select id="fps-select" title="刷新频率">
        <option value="500">2 FPS</option>
        <option value="1000" selected>1 FPS</option>
        <option value="2000">0.5 FPS</option>
      </select>
      <button id="toggle-btn" type="button">暂停</button>
      <button id="refresh-list-btn" type="button" title="刷新窗口列表">刷新</button>
    </div>
    <div id="stage" class="stage">
      <img id="preview-img" alt="CUA 虚拟屏画面" />
      <div id="placeholder" class="placeholder">
        <div id="placeholder-title" class="placeholder-title">正在初始化虚拟屏…</div>
        <div id="placeholder-sub" class="placeholder-sub">使用 Windows 后台无边框采集，不会干扰你的鼠标或抢走焦点。</div>
        <button id="restore-btn" class="restore-btn" type="button">后台还原该窗口</button>
      </div>
    </div>
    <div class="footer">
      <div class="status-group">
        <span id="status-dot" class="dot dot-paused"></span>
        <span id="status-text">初始化中</span>
      </div>
      <div id="meta-text" class="meta">—</div>
    </div>
  </div>
  <script type="module">${jsCode}</script>
</body>
</html>
`;

const outPath = join(distDir, "app.html");
writeFileSync(outPath, html, "utf8");
console.log(`Built ${outPath} (${Buffer.byteLength(html, "utf8")} bytes)`);

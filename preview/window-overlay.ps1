param(
    [string]$StateFile = "",
    [int]$ParentPid = 0
)

$ErrorActionPreference = "Stop"

Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing, System.Web.Extensions -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Web.Script.Serialization;
using System.Windows.Forms;

public static class OverlayNative {
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr hWnd, uint uCmd);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
    [DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);
    [DllImport("gdi32.dll")] public static extern IntPtr CreateCompatibleDC(IntPtr hDC);
    [DllImport("gdi32.dll")] public static extern bool DeleteDC(IntPtr hdc);
    [DllImport("gdi32.dll")] public static extern IntPtr SelectObject(IntPtr hDC, IntPtr hObject);
    [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr hObject);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool UpdateLayeredWindow(IntPtr hwnd, IntPtr hdcDst, ref POINT pptDst, ref SIZE psize, IntPtr hdcSrc, ref POINT pptSrc, int crKey, ref BLENDFUNCTION pblend, int dwFlags);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out RECT pvAttribute, int cbAttribute);

    public const uint GW_HWNDPREV = 3;
    public const uint SWP_NOACTIVATE = 0x0010;
    public const uint SWP_SHOWWINDOW = 0x0040;
    public const uint SWP_HIDEWINDOW = 0x0080;
    public const uint SWP_NOMOVE = 0x0002;
    public const uint SWP_NOSIZE = 0x0001;
    public const int ULW_ALPHA = 2;
    public const byte AC_SRC_OVER = 0;
    public const byte AC_SRC_ALPHA = 1;

    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int x, y; public POINT(int x, int y) { this.x = x; this.y = y; } }
    [StructLayout(LayoutKind.Sequential)] public struct SIZE { public int cx, cy; public SIZE(int cx, int cy) { this.cx = cx; this.cy = cy; } }
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    public struct BLENDFUNCTION {
        public byte BlendOp;
        public byte BlendFlags;
        public byte SourceConstantAlpha;
        public byte AlphaFormat;
    }

    public static bool GetVisibleBounds(IntPtr hwnd, out RECT rect) {
        // DWMWA_EXTENDED_FRAME_BOUNDS = 9 gives exact visual window bounds without invisible Win10/11 shadow margins
        try {
            if (DwmGetWindowAttribute(hwnd, 9, out rect, Marshal.SizeOf(typeof(RECT))) == 0) {
                if (rect.Right > rect.Left && rect.Bottom > rect.Top) return true;
            }
        } catch { }
        return GetWindowRect(hwnd, out rect) && rect.Right > rect.Left && rect.Bottom > rect.Top;
    }
}

public class CuaWindowOverlayForm : Form {
    private readonly string _stateFile;
    private readonly int _parentPid;
    private readonly JavaScriptSerializer _ser = new JavaScriptSerializer();
    private readonly System.Windows.Forms.Timer _tickTimer;

    private DateTime _lastWriteUtc = DateTime.MinValue;
    private long _lastSeq = -1;
    private IntPtr _targetHwnd = IntPtr.Zero;
    private string _targetWindowId = "";
    private DateTime _lastActivityUtc = DateTime.MinValue;
    private DateTime _borderExpireUtc = DateTime.MinValue;
    private DateTime _pillExpireUtc = DateTime.MinValue;

    private bool _hasPointer = false;
    private DateTime _lastPointerUtc = DateTime.MinValue;
    private float _curX = 0f, _curY = 0f;
    private float _tgtX = 0f, _tgtY = 0f;
    private DateTime _rippleStartUtc = DateTime.MinValue;
    private float _rippleX = 0f, _rippleY = 0f;
    private bool _isDrag = false;
    private float _dragFromX = 0f, _dragFromY = 0f, _dragToX = 0f, _dragToY = 0f;
    private DateTime _dragStartUtc = DateTime.MinValue;
    private int _dragDurationMs = 350;
    private string _pillText = "电脑操控 · 正在操作";

    private bool _isShown = false;
    private int _lastX = 0, _lastY = 0, _lastW = 0, _lastH = 0;
    private int _parentCheckCounter = 0;

    protected override bool ShowWithoutActivation { get { return true; } }

    protected override CreateParams CreateParams {
        get {
            CreateParams cp = base.CreateParams;
            // WS_EX_LAYERED (0x80000) | WS_EX_TRANSPARENT (0x20, click-through!) | WS_EX_TOOLWINDOW (0x80) | WS_EX_NOACTIVATE (0x08000000)
            cp.ExStyle |= 0x00080000 | 0x00000020 | 0x00000080 | 0x08000000;
            return cp;
        }
    }

    public CuaWindowOverlayForm(string stateFile, int parentPid) {
        _stateFile = stateFile ?? "";
        _parentPid = parentPid;

        this.FormBorderStyle = FormBorderStyle.None;
        this.ShowInTaskbar = false;
        this.StartPosition = FormStartPosition.Manual;
        this.Location = new Point(-32000, -32000);
        this.Size = new Size(1, 1);

        _tickTimer = new System.Windows.Forms.Timer();
        _tickTimer.Interval = 33; // ~30 FPS smooth animations
        _tickTimer.Tick += OnTick;
        _tickTimer.Start();
    }

    private bool IsParentAlive() {
        if (_parentPid <= 0) return true;
        try {
            using (var p = Process.GetProcessById(_parentPid)) {
                return !p.HasExited;
            }
        } catch {
            return false;
        }
    }

    private void PollState() {
        if (string.IsNullOrWhiteSpace(_stateFile)) return;
        try {
            if (!File.Exists(_stateFile)) return;
            DateTime lw = File.GetLastWriteTimeUtc(_stateFile);
            if (lw <= _lastWriteUtc) return;
            string raw = File.ReadAllText(_stateFile, Encoding.UTF8);
            if (string.IsNullOrWhiteSpace(raw)) return;
            var obj = _ser.DeserializeObject(raw) as Dictionary<string, object>;
            if (obj == null) return;
            _lastWriteUtc = lw;

            long seq = obj.ContainsKey("seq") && obj["seq"] != null ? Convert.ToInt64(obj["seq"]) : 0;
            if (seq == _lastSeq) return;
            _lastSeq = seq;

            // Ignore stale state files older than 12 seconds on fresh launch
            if (obj.ContainsKey("ts") && obj["ts"] != null) {
                long tsMs = Convert.ToInt64(obj["ts"]);
                long nowMs = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                if (nowMs - tsMs > 12000) return;
            }

            string winId = obj.ContainsKey("windowId") && obj["windowId"] != null ? Convert.ToString(obj["windowId"]) : "";
            long parsed;
            if (!string.IsNullOrWhiteSpace(winId) && long.TryParse(winId, out parsed) && parsed > 0) {
                IntPtr h = new IntPtr(parsed);
                if (OverlayNative.IsWindow(h)) {
                    if (h != _targetHwnd) {
                        _targetHwnd = h;
                        _targetWindowId = winId;
                        _hasPointer = false;
                    }
                }
            }

            DateTime now = DateTime.UtcNow;
            _lastActivityUtc = now;
            _borderExpireUtc = now.AddSeconds(25);
            _pillExpireUtc = now.AddSeconds(10);

            string method = obj.ContainsKey("method") && obj["method"] != null ? Convert.ToString(obj["method"]) : "";
            if (obj.ContainsKey("pointer") && obj["pointer"] is Dictionary<string, object>) {
                var ptr = (Dictionary<string, object>)obj["pointer"];
                float px = Convert.ToSingle(ptr["x"]);
                float py = Convert.ToSingle(ptr["y"]);
                if (!_hasPointer) {
                    _curX = px;
                    _curY = py;
                }
                _tgtX = px;
                _tgtY = py;
                _hasPointer = true;
                _lastPointerUtc = now;
                _isDrag = false;
                _pillText = "电脑操控 · 正在操作";

                if (ptr.ContainsKey("gesture") && ptr["gesture"] is Dictionary<string, object>) {
                    var g = (Dictionary<string, object>)ptr["gesture"];
                    string gKind = g.ContainsKey("kind") && g["kind"] != null ? Convert.ToString(g["kind"]) : "move";
                    if (gKind == "click") {
                        _rippleX = px;
                        _rippleY = py;
                        _rippleStartUtc = now;
                    } else if (gKind == "drag") {
                        _isDrag = true;
                        _dragFromX = px;
                        _dragFromY = py;
                        _dragToX = g.ContainsKey("toX") ? Convert.ToSingle(g["toX"]) : px;
                        _dragToY = g.ContainsKey("toY") ? Convert.ToSingle(g["toY"]) : py;
                        _dragDurationMs = g.ContainsKey("durationMs") ? Math.Max(150, Convert.ToInt32(g["durationMs"])) : 350;
                        _dragStartUtc = now;
                        _tgtX = _dragToX;
                        _tgtY = _dragToY;
                    }
                }
            } else if (obj.ContainsKey("keyAction") && obj["keyAction"] is Dictionary<string, object>) {
                var ka = (Dictionary<string, object>)obj["keyAction"];
                string kKind = ka.ContainsKey("kind") && ka["kind"] != null ? Convert.ToString(ka["kind"]) : "";
                _pillText = kKind == "text" ? "电脑操控 · 正在输入文字" : "电脑操控 · 正在操作";
            } else if (method == "screenshot") {
                _pillText = "电脑操控 · 正在观察界面";
            } else {
                _pillText = "电脑操控 · 正在操作";
            }
        } catch { }
    }

    private void HideOverlay() {
        if (_isShown && this.IsHandleCreated) {
            OverlayNative.SetWindowPos(this.Handle, IntPtr.Zero, 0, 0, 0, 0,
                OverlayNative.SWP_HIDEWINDOW | OverlayNative.SWP_NOACTIVATE | OverlayNative.SWP_NOMOVE | OverlayNative.SWP_NOSIZE);
            _isShown = false;
        }
    }

    private void OnTick(object sender, EventArgs e) {
        _parentCheckCounter++;
        if (_parentCheckCounter >= 60) {
            _parentCheckCounter = 0;
            if (!IsParentAlive()) {
                _tickTimer.Stop();
                this.Close();
                return;
            }
        }

        PollState();

        DateTime now = DateTime.UtcNow;
        if (_targetHwnd == IntPtr.Zero || now > _borderExpireUtc ||
            !OverlayNative.IsWindow(_targetHwnd) ||
            !OverlayNative.IsWindowVisible(_targetHwnd) ||
            OverlayNative.IsIconic(_targetHwnd)) {
            HideOverlay();
            return;
        }

        OverlayNative.RECT visRect;
        if (!OverlayNative.GetVisibleBounds(_targetHwnd, out visRect)) {
            HideOverlay();
            return;
        }

        int w = visRect.Right - visRect.Left;
        int h = visRect.Bottom - visRect.Top;
        if (w < 80 || h < 80) {
            HideOverlay();
            return;
        }

        // Convert window-rect coords vs DWM visible bounds offset for exact pointer alignment
        OverlayNative.RECT fullRect;
        OverlayNative.GetWindowRect(_targetHwnd, out fullRect);
        float offsetX = fullRect.Left - visRect.Left;
        float offsetY = fullRect.Top - visRect.Top;

        // Smooth pointer interpolation
        if (_hasPointer) {
            _curX += (_tgtX - _curX) * 0.35f;
            _curY += (_tgtY - _curY) * 0.35f;
            if ((now - _lastPointerUtc).TotalSeconds > 20) _hasPointer = false;
        }

        // Fade out gently during final 1.2s of border lifetime
        double remainSec = (_borderExpireUtc - now).TotalSeconds;
        float borderAlpha = remainSec < 1.2 ? Math.Max(0f, (float)(remainSec / 1.2)) : 1f;
        double pillRemain = (_pillExpireUtc - now).TotalSeconds;
        float pillAlpha = pillRemain <= 0 ? 0f : (pillRemain < 0.8 ? (float)(pillRemain / 0.8) : 1f) * borderAlpha;

        RenderLayered(visRect.Left, visRect.Top, w, h, offsetX, offsetY, borderAlpha, pillAlpha, now);
    }

    private GraphicsPath CreateRoundedRect(RectangleF bounds, float radius) {
        float d = radius * 2f;
        var path = new GraphicsPath();
        path.AddArc(bounds.X, bounds.Y, d, d, 180, 90);
        path.AddArc(bounds.Right - d, bounds.Y, d, d, 270, 90);
        path.AddArc(bounds.Right - d, bounds.Bottom - d, d, d, 0, 90);
        path.AddArc(bounds.X, bounds.Bottom - d, d, d, 90, 90);
        path.CloseFigure();
        return path;
    }

    private void RenderLayered(int x, int y, int w, int h, float offsetX, float offsetY, float borderAlpha, float pillAlpha, DateTime now) {
        if (!this.IsHandleCreated) return;

        using (var bmp = new Bitmap(w, h, PixelFormat.Format32bppPArgb)) {
            using (var g = Graphics.FromImage(bmp)) {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
                g.Clear(Color.Transparent);

                // 1. Soft inward cobalt blue glow along all 4 edges (just like DeepSeek Harness!)
                int glowDepth = Math.Min(26, Math.Min(w, h) / 6);
                int aEdge = (int)(135 * borderAlpha);
                if (glowDepth > 4 && aEdge > 2) {
                    Color cGlow = Color.FromArgb(aEdge, 58, 128, 250);
                    Color cZero = Color.FromArgb(0, 58, 128, 250);

                    // Top edge
                    using (var bTop = new LinearGradientBrush(new Rectangle(0, 0, w, glowDepth), cGlow, cZero, LinearGradientMode.Vertical))
                        g.FillRectangle(bTop, 0, 0, w, glowDepth);
                    // Bottom edge
                    using (var bBot = new LinearGradientBrush(new Rectangle(0, h - glowDepth, w, glowDepth), cZero, cGlow, LinearGradientMode.Vertical))
                        g.FillRectangle(bBot, 0, h - glowDepth, w, glowDepth);
                    // Left edge
                    using (var bLeft = new LinearGradientBrush(new Rectangle(0, 0, glowDepth, h), cGlow, cZero, LinearGradientMode.Horizontal))
                        g.FillRectangle(bLeft, 0, 0, glowDepth, h);
                    // Right edge
                    using (var bRight = new LinearGradientBrush(new Rectangle(w - glowDepth, 0, glowDepth, h), cZero, cGlow, LinearGradientMode.Horizontal))
                        g.FillRectangle(bRight, w - glowDepth, 0, glowDepth, h);
                }

                // 2. Crisp cobalt perimeter stroke (with subtle cyan highlight)
                using (var pOuter = CreateRoundedRect(new RectangleF(1.5f, 1.5f, w - 3f, h - 3f), 8f))
                using (var penOuter = new Pen(Color.FromArgb((int)(230 * borderAlpha), 74, 134, 247), 2.5f)) {
                    g.DrawPath(penOuter, pOuter);
                }

                // 3. Bottom floating cobalt pill ("电脑操控 · 正在操作")
                if (pillAlpha > 0.02f && w >= 220) {
                    string label = w >= 340 ? _pillText : "正在操作";
                    using (var font = new Font("Microsoft YaHei UI", 9.5f, FontStyle.Bold)) {
                        SizeF ts = g.MeasureString(label, font);
                        float pw = ts.Width + 34f;
                        float ph = 30f;
                        float px = (w - pw) / 2f;
                        float py = h - ph - 14f;
                        var pillRect = new RectangleF(px, py, pw, ph);

                        using (var shadowPath = CreateRoundedRect(new RectangleF(px - 2, py + 2, pw + 4, ph + 4), 16f))
                        using (var shadowBrush = new SolidBrush(Color.FromArgb((int)(70 * pillAlpha), 15, 35, 90))) {
                            g.FillPath(shadowBrush, shadowPath);
                        }
                        using (var pillPath = CreateRoundedRect(pillRect, 15f))
                        using (var pillBrush = new LinearGradientBrush(pillRect,
                            Color.FromArgb((int)(238 * pillAlpha), 56, 132, 248),
                            Color.FromArgb((int)(238 * pillAlpha), 78, 110, 238),
                            LinearGradientMode.Horizontal))
                        using (var pillPen = new Pen(Color.FromArgb((int)(180 * pillAlpha), 147, 197, 253), 1.2f))
                        using (var dotBrush = new SolidBrush(Color.FromArgb((int)(255 * pillAlpha), 165, 243, 252)))
                        using (var textBrush = new SolidBrush(Color.FromArgb((int)(255 * pillAlpha), 255, 255, 255))) {
                            g.FillPath(pillBrush, pillPath);
                            g.DrawPath(pillPen, pillPath);
                            g.FillEllipse(dotBrush, px + 12f, py + (ph - 7f) / 2f, 7f, 7f);
                            g.DrawString(label, font, textBrush, px + 24f, py + (ph - ts.Height) / 2f);
                        }
                    }
                }

                // 4. Desktop virtual cursor + click ripple + drag trail
                if (_hasPointer) {
                    double pAge = (now - _lastPointerUtc).TotalSeconds;
                    float pAlpha = (pAge > 17 ? Math.Max(0f, (float)(20 - pAge) / 3f) : 1f) * borderAlpha;
                    int pa = Math.Max(0, Math.Min(255, (int)(255 * pAlpha)));

                    if (_isDrag && (now - _dragStartUtc).TotalMilliseconds < _dragDurationMs + 500) {
                        using (var dp = new Pen(Color.FromArgb((int)(210 * pAlpha), 81, 207, 219), 2.5f)) {
                            dp.DashStyle = DashStyle.Dash;
                            g.DrawLine(dp, _dragFromX + offsetX, _dragFromY + offsetY, _dragToX + offsetX, _dragToY + offsetY);
                        }
                    }

                    double rMs = (now - _rippleStartUtc).TotalMilliseconds;
                    if (rMs >= 0 && rMs < 650) {
                        float t = (float)(rMs / 650.0);
                        float rad = 8f + 34f * t;
                        int ra = Math.Max(0, (int)(230 * (1f - t) * borderAlpha));
                        float rx = _rippleX + offsetX;
                        float ry = _rippleY + offsetY;
                        using (var rp = new Pen(Color.FromArgb(ra, 81, 207, 219), 2.8f))
                            g.DrawEllipse(rp, rx - rad, ry - rad, rad * 2, rad * 2);
                    }

                    float sx = _curX + offsetX;
                    float sy = _curY + offsetY;
                    PointF[] arrow = new PointF[] {
                        new PointF(sx, sy),
                        new PointF(sx, sy + 22f),
                        new PointF(sx + 5.8f, sy + 16.8f),
                        new PointF(sx + 10.4f, sy + 25.4f),
                        new PointF(sx + 13.8f, sy + 23.6f),
                        new PointF(sx + 9.2f, sy + 15.0f),
                        new PointF(sx + 16.6f, sy + 15.0f)
                    };
                    using (var glow = new SolidBrush(Color.FromArgb(pa / 3, 81, 207, 219)))
                        g.FillEllipse(glow, sx - 11, sy - 11, 22, 22);
                    using (var fill = new SolidBrush(Color.FromArgb(pa, 56, 128, 248)))
                    using (var pen = new Pen(Color.FromArgb(pa, 255, 255, 255), 2f)) {
                        pen.LineJoin = LineJoin.Round;
                        g.FillPolygon(fill, arrow);
                        g.DrawPolygon(pen, arrow);
                    }
                }
            }

            // Blit 32-bit ARGB bitmap to layered window
            IntPtr screenDc = OverlayNative.GetDC(IntPtr.Zero);
            IntPtr memDc = OverlayNative.CreateCompatibleDC(screenDc);
            IntPtr hBitmap = IntPtr.Zero;
            IntPtr oldBitmap = IntPtr.Zero;
            try {
                hBitmap = bmp.GetHbitmap(Color.FromArgb(0));
                oldBitmap = OverlayNative.SelectObject(memDc, hBitmap);

                var size = new OverlayNative.SIZE(w, h);
                var ptSrc = new OverlayNative.POINT(0, 0);
                var ptDst = new OverlayNative.POINT(x, y);
                var blend = new OverlayNative.BLENDFUNCTION {
                    BlendOp = OverlayNative.AC_SRC_OVER,
                    BlendFlags = 0,
                    SourceConstantAlpha = 255,
                    AlphaFormat = OverlayNative.AC_SRC_ALPHA
                };
                OverlayNative.UpdateLayeredWindow(this.Handle, screenDc, ref ptDst, ref size, memDc, ref ptSrc, 0, ref blend, OverlayNative.ULW_ALPHA);
            } finally {
                OverlayNative.ReleaseDC(IntPtr.Zero, screenDc);
                if (hBitmap != IntPtr.Zero) {
                    OverlayNative.SelectObject(memDc, oldBitmap);
                    OverlayNative.DeleteObject(hBitmap);
                }
                OverlayNative.DeleteDC(memDc);
            }
        }

        // Position overlay directly ABOVE target window in Z-order (never covers windows above target!)
        IntPtr prevHwnd = OverlayNative.GetWindow(_targetHwnd, OverlayNative.GW_HWNDPREV);
        if (prevHwnd == this.Handle) prevHwnd = OverlayNative.GetWindow(this.Handle, OverlayNative.GW_HWNDPREV);
        IntPtr insertAfter = (prevHwnd == IntPtr.Zero) ? IntPtr.Zero : prevHwnd; // HWND_TOP = 0 if target is topmost
        uint flags = OverlayNative.SWP_NOACTIVATE | OverlayNative.SWP_NOMOVE | OverlayNative.SWP_NOSIZE;
        if (!_isShown) {
            flags |= OverlayNative.SWP_SHOWWINDOW;
            _isShown = true;
        }
        OverlayNative.SetWindowPos(this.Handle, insertAfter, x, y, w, h, flags);
        _lastX = x; _lastY = y; _lastW = w; _lastH = h;
    }
}
"@

try { [OverlayNative]::SetProcessDpiAwarenessContext([IntPtr](-4)) | Out-Null } catch { }
[System.Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object CuaWindowOverlayForm($StateFile, $ParentPid)
[System.Windows.Forms.Application]::Run($form)

param(
    [string]$Hwnd = "",
    [string]$WindowTitle = "",
    [string]$StateFile = "",
    [int]$IntervalMs = 220,
    [bool]$AutoFollow = $true
)

$ErrorActionPreference = "Stop"

Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing, System.Web.Extensions -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

public static class PipNative {
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdcBlt, uint nFlags);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
    [DllImport("user32.dll")] public static extern int GetWindowTextLength(IntPtr hWnd);
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out int pvAttribute, int cbAttribute);
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

    public static string GetTitle(IntPtr hWnd) {
        int len = GetWindowTextLength(hWnd);
        if (len <= 0) return "";
        var sb = new StringBuilder(len + 1);
        GetWindowText(hWnd, sb, sb.Capacity);
        return sb.ToString();
    }

    public static bool IsCloaked(IntPtr hWnd) {
        int cloaked = 0;
        try {
            if (DwmGetWindowAttribute(hWnd, 14, out cloaked, Marshal.SizeOf(typeof(int))) == 0)
                return cloaked != 0;
        } catch { }
        return false;
    }

    public static IntPtr FindWindowByQuery(string query) {
        if (string.IsNullOrWhiteSpace(query)) return IntPtr.Zero;
        string q = query.Trim().ToLowerInvariant();
        IntPtr exact = IntPtr.Zero;
        IntPtr partial = IntPtr.Zero;
        EnumWindows((hWnd, lParam) => {
            if (!IsWindowVisible(hWnd) || IsCloaked(hWnd)) return true;
            string t = GetTitle(hWnd);
            if (string.IsNullOrWhiteSpace(t)) return true;
            string tl = t.ToLowerInvariant();
            if (tl == q) { exact = hWnd; return false; }
            if (partial == IntPtr.Zero && tl.Contains(q)) partial = hWnd;
            return true;
        }, IntPtr.Zero);
        return exact != IntPtr.Zero ? exact : partial;
    }
}

public class FloatingPipForm : Form {
    private IntPtr _targetHwnd;
    private string _targetQuery;
    private string _targetTitle = "电脑操控虚拟屏";
    private string _stateFile;
    private int _intervalMs;
    private volatile bool _running = true;
    private volatile bool _paused = false;
    private volatile bool _autoFollow = true;
    private volatile bool _targetMinimized = false;
    private volatile bool _targetLost = false;
    private bool _sizedToAspect = false;

    private readonly object _frameLock = new object();
    private Bitmap _currentFrame = null;
    private Thread _workerThread;

    // Live CUA event / virtual cursor state
    private readonly object _animLock = new object();
    private long _lastSeq = -1;
    private DateTime _lastStateWriteUtc = DateTime.MinValue;
    private DateTime _lastActivityUtc = DateTime.MinValue;
    private DateTime _lastPointerUtc = DateTime.MinValue;
    private bool _hasPointer = false;
    private float _curX = 0f, _curY = 0f;
    private float _tgtX = 0f, _tgtY = 0f;
    private string _pointerWindowId = "";
    private bool _isDrag = false;
    private float _dragFromX = 0f, _dragFromY = 0f, _dragToX = 0f, _dragToY = 0f;
    private DateTime _dragStartUtc = DateTime.MinValue;
    private int _dragDurationMs = 350;
    private DateTime _rippleStartUtc = DateTime.MinValue;
    private float _rippleX = 0f, _rippleY = 0f;
    private string _actionBadge = "";
    private DateTime _badgeExpireUtc = DateTime.MinValue;

    // Drag / Resize state (manual so we never steal foreground focus)
    private bool _dragging = false;
    private bool _resizing = false;
    private Point _dragStartScreen;
    private Point _formStartLoc;
    private Size _formStartSize;

    // Hover overlay UI
    private Panel _topBar;
    private Label _titleLabel;
    private Button _btnFollow;
    private Button _btnRestore;
    private Button _btnOpacity;
    private Button _btnPause;
    private Button _btnClose;
    private System.Windows.Forms.Timer _uiTimer;
    private int _opacityIdx = 0;
    private readonly double[] _opacities = new double[] { 0.98, 0.85, 0.65 };

    protected override bool ShowWithoutActivation { get { return true; } }

    protected override CreateParams CreateParams {
        get {
            CreateParams cp = base.CreateParams;
            // WS_EX_TOPMOST (0x8) | WS_EX_TOOLWINDOW (0x80) | WS_EX_NOACTIVATE (0x08000000)
            cp.ExStyle |= 0x00000008 | 0x00000080 | 0x08000000;
            return cp;
        }
    }

    public FloatingPipForm(IntPtr hwnd, string query, string stateFile, int intervalMs, bool autoFollow) {
        _targetHwnd = hwnd;
        _targetQuery = query ?? "";
        _stateFile = stateFile ?? "";
        _intervalMs = Math.Max(120, Math.Min(3000, intervalMs));
        _autoFollow = autoFollow;

        if (_targetHwnd == IntPtr.Zero && !string.IsNullOrWhiteSpace(_targetQuery)) {
            _targetHwnd = PipNative.FindWindowByQuery(_targetQuery);
        }
        if (_targetHwnd != IntPtr.Zero && PipNative.IsWindow(_targetHwnd)) {
            string t = PipNative.GetTitle(_targetHwnd);
            if (!string.IsNullOrWhiteSpace(t)) _targetTitle = t;
        }

        this.FormBorderStyle = FormBorderStyle.None;
        this.StartPosition = FormStartPosition.Manual;
        this.TopMost = true;
        this.ShowInTaskbar = false;
        this.DoubleBuffered = true;
        this.BackColor = Color.FromArgb(18, 20, 26);
        this.Opacity = _opacities[0];
        this.MinimumSize = new Size(260, 170);
        this.MaximumSize = new Size(1080, 820);
        this.Size = new Size(460, 310);

        Rectangle wa = Screen.PrimaryScreen.WorkingArea;
        this.Location = new Point(wa.Right - this.Width - 28, wa.Bottom - this.Height - 48);

        BuildOverlay();

        this.MouseDown += OnStageMouseDown;
        this.MouseMove += OnStageMouseMove;
        this.MouseUp += OnStageMouseUp;
        this.DoubleClick += (s, e) => {
            if (_targetMinimized && _targetHwnd != IntPtr.Zero && PipNative.IsWindow(_targetHwnd)) {
                PipNative.ShowWindow(_targetHwnd, 4); // SW_SHOWNOACTIVATE
            }
        };

        // 30 FPS UI animation & hover tick
        _uiTimer = new System.Windows.Forms.Timer();
        _uiTimer.Interval = 33;
        _uiTimer.Tick += OnUiTick;
        _uiTimer.Start();

        this.HandleCreated += (s, e) => {
            try {
                int cornerPref = 2; // DWMWCP_ROUND
                PipNative.DwmSetWindowAttribute(this.Handle, 33, ref cornerPref, sizeof(int));
            } catch { }
        };

        this.FormClosing += (s, e) => {
            _running = false;
            try { _uiTimer.Stop(); } catch { }
            lock (_frameLock) {
                if (_currentFrame != null) { _currentFrame.Dispose(); _currentFrame = null; }
            }
        };

        _workerThread = new Thread(CaptureLoop);
        _workerThread.IsBackground = true;
        _workerThread.Start();
    }

    private Button MakeBarBtn(string text, int width, Color bg) {
        var b = new Button();
        b.Text = text;
        b.Width = width;
        b.Height = 24;
        b.FlatStyle = FlatStyle.Flat;
        b.FlatAppearance.BorderSize = 0;
        b.BackColor = bg;
        b.ForeColor = Color.White;
        b.Font = new Font("Microsoft YaHei UI", 8.5f, FontStyle.Regular);
        b.Cursor = Cursors.Hand;
        b.TabStop = false;
        b.Margin = new Padding(2, 3, 2, 3);
        return b;
    }

    private void BuildOverlay() {
        _topBar = new Panel();
        _topBar.Height = 32;
        _topBar.Dock = DockStyle.Top;
        _topBar.BackColor = Color.FromArgb(228, 20, 24, 32);
        _topBar.Padding = new Padding(8, 2, 6, 2);
        _topBar.Visible = true;

        var rightFlow = new FlowLayoutPanel();
        rightFlow.Dock = DockStyle.Right;
        rightFlow.AutoSize = true;
        rightFlow.FlowDirection = FlowDirection.LeftToRight;
        rightFlow.WrapContents = false;
        rightFlow.BackColor = Color.Transparent;

        _btnFollow = MakeBarBtn(_autoFollow ? "跟窗" : "锁定", 44, _autoFollow ? Color.FromArgb(37, 99, 235) : Color.FromArgb(71, 85, 105));
        _btnFollow.Click += (s, e) => {
            _autoFollow = !_autoFollow;
            _btnFollow.Text = _autoFollow ? "跟窗" : "锁定";
            _btnFollow.BackColor = _autoFollow ? Color.FromArgb(37, 99, 235) : Color.FromArgb(71, 85, 105);
        };

        _btnRestore = MakeBarBtn("还原", 44, Color.FromArgb(16, 185, 129));
        _btnRestore.Visible = false;
        _btnRestore.Click += (s, e) => {
            if (_targetHwnd != IntPtr.Zero && PipNative.IsWindow(_targetHwnd)) {
                PipNative.ShowWindow(_targetHwnd, 4);
            }
        };

        _btnPause = MakeBarBtn("暂停", 44, Color.FromArgb(55, 62, 76));
        _btnPause.Click += (s, e) => {
            _paused = !_paused;
            _btnPause.Text = _paused ? "继续" : "暂停";
            UpdateTitleBar();
        };

        _btnOpacity = MakeBarBtn("透明", 44, Color.FromArgb(55, 62, 76));
        _btnOpacity.Click += (s, e) => {
            _opacityIdx = (_opacityIdx + 1) % _opacities.Length;
            this.Opacity = _opacities[_opacityIdx];
        };

        _btnClose = MakeBarBtn("×", 28, Color.FromArgb(185, 58, 58));
        _btnClose.Font = new Font("Segoe UI", 10f, FontStyle.Bold);
        _btnClose.Click += (s, e) => this.Close();

        rightFlow.Controls.Add(_btnRestore);
        rightFlow.Controls.Add(_btnFollow);
        rightFlow.Controls.Add(_btnPause);
        rightFlow.Controls.Add(_btnOpacity);
        rightFlow.Controls.Add(_btnClose);

        _titleLabel = new Label();
        _titleLabel.Dock = DockStyle.Fill;
        _titleLabel.TextAlign = ContentAlignment.MiddleLeft;
        _titleLabel.ForeColor = Color.FromArgb(236, 240, 248);
        _titleLabel.Font = new Font("Microsoft YaHei UI", 8.5f, FontStyle.Bold);
        _titleLabel.AutoEllipsis = true;
        _titleLabel.Text = "● " + _targetTitle;
        _titleLabel.MouseDown += OnTitleMouseDown;
        _titleLabel.MouseMove += OnStageMouseMove;
        _titleLabel.MouseUp += OnStageMouseUp;

        _topBar.Controls.Add(_titleLabel);
        _topBar.Controls.Add(rightFlow);
        this.Controls.Add(_topBar);
    }

    private void OnUiTick(object sender, EventArgs e) {
        bool inside = this.Bounds.Contains(Cursor.Position) || _dragging || _resizing || _targetMinimized || _targetLost;
        if (_topBar.Visible != inside) _topBar.Visible = inside;

        bool needRepaint = false;
        DateTime now = DateTime.UtcNow;
        lock (_animLock) {
            if (_hasPointer) {
                float dx = _tgtX - _curX;
                float dy = _tgtY - _curY;
                if (Math.Abs(dx) > 0.6f || Math.Abs(dy) > 0.6f) {
                    _curX += dx * 0.34f;
                    _curY += dy * 0.34f;
                    needRepaint = true;
                } else {
                    _curX = _tgtX;
                    _curY = _tgtY;
                }
                if ((now - _rippleStartUtc).TotalMilliseconds < 650) needRepaint = true;
                if (_isDrag && (now - _dragStartUtc).TotalMilliseconds < _dragDurationMs + 500) needRepaint = true;
                if ((now - _lastPointerUtc).TotalSeconds > 25) {
                    _hasPointer = false;
                    needRepaint = true;
                }
            }
            if (!string.IsNullOrEmpty(_actionBadge) && now > _badgeExpireUtc) {
                _actionBadge = "";
                needRepaint = true;
            }
        }
        if (needRepaint && !this.IsDisposed) this.Invalidate();
    }

    private void PollStateFile(JavaScriptSerializer ser) {
        if (string.IsNullOrWhiteSpace(_stateFile)) return;
        try {
            if (!File.Exists(_stateFile)) return;
            DateTime lw = File.GetLastWriteTimeUtc(_stateFile);
            if (lw <= _lastStateWriteUtc) return;
            string raw = File.ReadAllText(_stateFile, Encoding.UTF8);
            if (string.IsNullOrWhiteSpace(raw)) return;
            var obj = ser.DeserializeObject(raw) as Dictionary<string, object>;
            if (obj == null) return;
            _lastStateWriteUtc = lw;

            long seq = obj.ContainsKey("seq") && obj["seq"] != null ? Convert.ToInt64(obj["seq"]) : 0;
            if (seq == _lastSeq) return;
            _lastSeq = seq;

            DateTime now = DateTime.UtcNow;
            string winId = obj.ContainsKey("windowId") && obj["windowId"] != null ? Convert.ToString(obj["windowId"]) : "";
            string method = obj.ContainsKey("method") && obj["method"] != null ? Convert.ToString(obj["method"]) : "";

            // Auto-follow the exact HWND CUA is operating on
            if (_autoFollow && !string.IsNullOrWhiteSpace(winId)) {
                long parsedHwnd;
                if (long.TryParse(winId, out parsedHwnd) && parsedHwnd > 0) {
                    IntPtr nextHwnd = new IntPtr(parsedHwnd);
                    if (nextHwnd != _targetHwnd && PipNative.IsWindow(nextHwnd)) {
                        _targetHwnd = nextHwnd;
                        _sizedToAspect = false;
                        string nt = PipNative.GetTitle(nextHwnd);
                        if (!string.IsNullOrWhiteSpace(nt)) _targetTitle = nt;
                        UpdateTitleBar();
                    }
                }
            }

            lock (_animLock) {
                _lastActivityUtc = now;

                if (obj.ContainsKey("pointer") && obj["pointer"] is Dictionary<string, object>) {
                    var ptr = (Dictionary<string, object>)obj["pointer"];
                    float px = Convert.ToSingle(ptr["x"]);
                    float py = Convert.ToSingle(ptr["y"]);
                    if (!_hasPointer || _pointerWindowId != winId) {
                        _curX = px;
                        _curY = py;
                    }
                    _pointerWindowId = winId;
                    _tgtX = px;
                    _tgtY = py;
                    _hasPointer = true;
                    _lastPointerUtc = now;
                    _isDrag = false;

                    if (ptr.ContainsKey("gesture") && ptr["gesture"] is Dictionary<string, object>) {
                        var g = (Dictionary<string, object>)ptr["gesture"];
                        string gKind = g.ContainsKey("kind") && g["kind"] != null ? Convert.ToString(g["kind"]) : "move";
                        if (gKind == "click") {
                            _rippleX = px;
                            _rippleY = py;
                            _rippleStartUtc = now;
                            _actionBadge = "🖱 点击";
                            _badgeExpireUtc = now.AddMilliseconds(1800);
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
                            _actionBadge = "🖱 拖拽";
                            _badgeExpireUtc = now.AddMilliseconds(2000);
                        } else {
                            _actionBadge = "🖱 移动";
                            _badgeExpireUtc = now.AddMilliseconds(1400);
                        }
                    }
                } else if (obj.ContainsKey("keyAction") && obj["keyAction"] is Dictionary<string, object>) {
                    var ka = (Dictionary<string, object>)obj["keyAction"];
                    string kKind = ka.ContainsKey("kind") && ka["kind"] != null ? Convert.ToString(ka["kind"]) : "";
                    if (kKind == "text") {
                        _actionBadge = "⌨ 正在输入文字…";
                    } else if (kKind == "key") {
                        string kName = ka.ContainsKey("key") && ka["key"] != null ? Convert.ToString(ka["key"]) : "";
                        _actionBadge = "⌨ 按键 " + kName;
                    }
                    _badgeExpireUtc = now.AddMilliseconds(2200);
                } else if (!string.IsNullOrWhiteSpace(method)) {
                    if (method == "screenshot") _actionBadge = "📷 截屏观察";
                    else if (method == "getState") _actionBadge = "🔍 读取界面结构";
                    else if (method == "show" || method == "activate") _actionBadge = "🪟 唤醒窗口";
                    if (!string.IsNullOrEmpty(_actionBadge)) _badgeExpireUtc = now.AddMilliseconds(1400);
                }
            }
            SafeInvalidate();
        } catch { }
    }

    private void UpdateTitleBar() {
        if (this.IsDisposed || !this.IsHandleCreated) return;
        try {
            this.BeginInvoke((Action)(() => {
                if (this.IsDisposed) return;
                string prefix = _targetLost ? "○ " : (_targetMinimized ? "◐ " : (_paused ? "❚❚ " : "● "));
                _titleLabel.Text = prefix + _targetTitle + (_targetMinimized ? " (已最小化)" : "");
                _btnRestore.Visible = _targetMinimized;
            }));
        } catch { }
    }

    private bool InResizeGrip(Point pt) {
        return pt.X >= this.ClientSize.Width - 20 && pt.Y >= this.ClientSize.Height - 20;
    }

    private void OnTitleMouseDown(object sender, MouseEventArgs e) {
        if (e.Button != MouseButtons.Left) return;
        _dragging = true;
        _dragStartScreen = Cursor.Position;
        _formStartLoc = this.Location;
    }

    private void OnStageMouseDown(object sender, MouseEventArgs e) {
        if (e.Button != MouseButtons.Left) return;
        _dragStartScreen = Cursor.Position;
        if (InResizeGrip(e.Location)) {
            _resizing = true;
            _formStartSize = this.Size;
        } else {
            _dragging = true;
            _formStartLoc = this.Location;
        }
    }

    private void OnStageMouseMove(object sender, MouseEventArgs e) {
        if (_dragging) {
            Point cur = Cursor.Position;
            this.Location = new Point(
                _formStartLoc.X + (cur.X - _dragStartScreen.X),
                _formStartLoc.Y + (cur.Y - _dragStartScreen.Y)
            );
        } else if (_resizing) {
            Point cur = Cursor.Position;
            int nw = Math.Max(this.MinimumSize.Width, Math.Min(this.MaximumSize.Width, _formStartSize.Width + (cur.X - _dragStartScreen.X)));
            int nh = Math.Max(this.MinimumSize.Height, Math.Min(this.MaximumSize.Height, _formStartSize.Height + (cur.Y - _dragStartScreen.Y)));
            this.Size = new Size(nw, nh);
            this.Invalidate();
        } else {
            this.Cursor = InResizeGrip(e.Location) ? Cursors.SizeNWSE : Cursors.SizeAll;
        }
    }

    private void OnStageMouseUp(object sender, MouseEventArgs e) {
        _dragging = false;
        _resizing = false;
    }

    private void CaptureLoop() {
        var ser = new JavaScriptSerializer();
        int ticks = 0;
        while (_running) {
            PollStateFile(ser);
            ticks++;
            // Adaptive frame rate: ~12 FPS (every 80ms) while active, ~4 FPS (every 240ms) when idle > 15s
            bool isHot;
            lock (_animLock) { isHot = (DateTime.UtcNow - _lastActivityUtc).TotalSeconds < 15; }
            int stride = isHot ? 1 : 3;
            if (_paused || (ticks % stride != 0)) {
                Thread.Sleep(80);
                continue;
            }
            try {
                if (_targetHwnd == IntPtr.Zero || !PipNative.IsWindow(_targetHwnd)) {
                    if (!string.IsNullOrWhiteSpace(_targetQuery)) {
                        _targetHwnd = PipNative.FindWindowByQuery(_targetQuery);
                    }
                    if (_targetHwnd == IntPtr.Zero || !PipNative.IsWindow(_targetHwnd)) {
                        _targetLost = true;
                        _targetMinimized = false;
                        UpdateTitleBar();
                        SafeInvalidate();
                        Thread.Sleep(75);
                        continue;
                    }
                }
                _targetLost = false;

                string latestTitle = PipNative.GetTitle(_targetHwnd);
                if (!string.IsNullOrWhiteSpace(latestTitle) && latestTitle != _targetTitle) {
                    _targetTitle = latestTitle;
                    UpdateTitleBar();
                }

                if (PipNative.IsIconic(_targetHwnd)) {
                    bool changed = !_targetMinimized;
                    _targetMinimized = true;
                    if (changed) {
                        UpdateTitleBar();
                        SafeInvalidate();
                    }
                    Thread.Sleep(75);
                    continue;
                }

                if (_targetMinimized) {
                    _targetMinimized = false;
                    UpdateTitleBar();
                }

                PipNative.RECT r;
                PipNative.GetWindowRect(_targetHwnd, out r);
                int w = r.Right - r.Left;
                int h = r.Bottom - r.Top;
                if (w > 20 && h > 20) {
                    var bmp = new Bitmap(w, h, PixelFormat.Format32bppPArgb);
                    bool ok = false;
                    using (var g = Graphics.FromImage(bmp)) {
                        IntPtr hdc = g.GetHdc();
                        ok = PipNative.PrintWindow(_targetHwnd, hdc, 2);
                        if (!ok) ok = PipNative.PrintWindow(_targetHwnd, hdc, 0);
                        g.ReleaseHdc(hdc);
                    }
                    if (ok) {
                        lock (_frameLock) {
                            if (_currentFrame != null) _currentFrame.Dispose();
                            _currentFrame = bmp;
                        }
                        if (!_sizedToAspect) {
                            _sizedToAspect = true;
                            int targetW = this.Width > 260 ? this.Width : 460;
                            int targetH = Math.Max(180, Math.Min(640, (int)Math.Round((double)h * targetW / w)));
                            try {
                                this.BeginInvoke((Action)(() => {
                                    if (this.IsDisposed) return;
                                    this.Size = new Size(targetW, targetH);
                                    Rectangle wa = Screen.PrimaryScreen.WorkingArea;
                                    int nx = Math.Min(this.Location.X, wa.Right - targetW - 12);
                                    int ny = Math.Min(this.Location.Y, wa.Bottom - targetH - 12);
                                    this.Location = new Point(Math.Max(wa.Left + 8, nx), Math.Max(wa.Top + 8, ny));
                                    UpdateTitleBar();
                                }));
                            } catch { }
                        }
                        SafeInvalidate();
                    } else {
                        bmp.Dispose();
                    }
                }
            } catch { }
            Thread.Sleep(75);
        }
    }

    private void SafeInvalidate() {
        if (this.IsDisposed || !this.IsHandleCreated) return;
        try {
            this.BeginInvoke((Action)(() => {
                if (!this.IsDisposed) this.Invalidate();
            }));
        } catch { }
    }

    private void DrawVirtualCursor(Graphics g, float sx, float sy, float alpha) {
        int a = Math.Max(0, Math.Min(255, (int)(255 * alpha)));
        // Sleek pointer polygon (cobalt blue fill + crisp white border + soft glow)
        PointF[] arrow = new PointF[] {
            new PointF(sx, sy),
            new PointF(sx, sy + 18f),
            new PointF(sx + 4.8f, sy + 13.8f),
            new PointF(sx + 8.6f, sy + 20.8f),
            new PointF(sx + 11.4f, sy + 19.3f),
            new PointF(sx + 7.6f, sy + 12.4f),
            new PointF(sx + 13.6f, sy + 12.4f)
        };
        using (var glow = new SolidBrush(Color.FromArgb(a / 3, 81, 207, 219))) {
            g.FillEllipse(glow, sx - 9, sy - 9, 18, 18);
        }
        using (var fill = new SolidBrush(Color.FromArgb(a, 66, 118, 245)))
        using (var pen = new Pen(Color.FromArgb(a, 255, 255, 255), 1.8f)) {
            pen.LineJoin = LineJoin.Round;
            g.FillPolygon(fill, arrow);
            g.DrawPolygon(pen, arrow);
        }
    }

    protected override void OnPaint(PaintEventArgs e) {
        base.OnPaint(e);
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.InterpolationMode = InterpolationMode.HighQualityBilinear;

        Rectangle rect = this.ClientRectangle;

        Bitmap frameCopy = null;
        lock (_frameLock) {
            if (_currentFrame != null) frameCopy = (Bitmap)_currentFrame.Clone();
        }

        float scale = 1f;
        int dx = 0, dy = 0;
        bool hasFrame = (frameCopy != null && !_targetMinimized && !_targetLost);

        if (hasFrame) {
            try {
                scale = Math.Min((float)rect.Width / frameCopy.Width, (float)rect.Height / frameCopy.Height);
                int dw = Math.Max(1, (int)Math.Round(frameCopy.Width * scale));
                int dh = Math.Max(1, (int)Math.Round(frameCopy.Height * scale));
                dx = (rect.Width - dw) / 2;
                dy = (rect.Height - dh) / 2;
                g.DrawImage(frameCopy, dx, dy, dw, dh);
            } finally {
                frameCopy.Dispose();
            }
        } else {
            string msg = _targetLost
                ? "未找到目标窗口，等待重新出现..."
                : (_targetMinimized ? _targetTitle + " 已最小化\n\n点击右上角「还原」或双击此处\n即可在后台无感恢复画面" : "正在连接后台窗口...");
            using (var font = new Font("Microsoft YaHei UI", 10f))
            using (var brush = new SolidBrush(Color.FromArgb(200, 210, 224))) {
                var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
                g.DrawString(msg, font, brush, new RectangleF(16, 36, rect.Width - 32, rect.Height - 52), sf);
            }
        }

        // Draw virtual cursor, click ripple, drag path & action pill
        DateTime now = DateTime.UtcNow;
        bool activeGlow = false;
        string badgeToDraw = "";
        lock (_animLock) {
            activeGlow = (now - _lastActivityUtc).TotalSeconds < 15;
            if (!string.IsNullOrEmpty(_actionBadge) && now <= _badgeExpireUtc) {
                badgeToDraw = _actionBadge;
            }
            string curTargetId = _targetHwnd != IntPtr.Zero ? _targetHwnd.ToInt64().ToString() : "";
            if (hasFrame && _hasPointer && (string.IsNullOrEmpty(_pointerWindowId) || _pointerWindowId == curTargetId)) {
                double ageSec = (now - _lastPointerUtc).TotalSeconds;
                float alpha = ageSec > 22 ? Math.Max(0f, (float)(25 - ageSec) / 3f) : 1f;

                if (_isDrag && (now - _dragStartUtc).TotalMilliseconds < _dragDurationMs + 500) {
                    float fx = dx + _dragFromX * scale;
                    float fy = dy + _dragFromY * scale;
                    float tx = dx + _dragToX * scale;
                    float ty = dy + _dragToY * scale;
                    using (var dp = new Pen(Color.FromArgb(200, 81, 207, 219), 2.2f)) {
                        dp.DashStyle = DashStyle.Dash;
                        g.DrawLine(dp, fx, fy, tx, ty);
                    }
                }

                double rippleMs = (now - _rippleStartUtc).TotalMilliseconds;
                if (rippleMs >= 0 && rippleMs < 650) {
                    float t = (float)(rippleMs / 650.0);
                    float radius = 6f + 26f * t;
                    int ra = Math.Max(0, (int)(220 * (1f - t)));
                    float rx = dx + _rippleX * scale;
                    float ry = dy + _rippleY * scale;
                    using (var rp = new Pen(Color.FromArgb(ra, 81, 207, 219), 2.5f)) {
                        g.DrawEllipse(rp, rx - radius, ry - radius, radius * 2, radius * 2);
                    }
                    if (t < 0.6f) {
                        float r2 = 4f + 16f * (t / 0.6f);
                        using (var rp2 = new Pen(Color.FromArgb(ra, 82, 105, 225), 2f)) {
                            g.DrawEllipse(rp2, rx - r2, ry - r2, r2 * 2, r2 * 2);
                        }
                    }
                }

                float sx = dx + _curX * scale;
                float sy = dy + _curY * scale;
                DrawVirtualCursor(g, sx, sy, alpha);
            }
        }

        if (!string.IsNullOrEmpty(badgeToDraw)) {
            using (var font = new Font("Microsoft YaHei UI", 8.5f, FontStyle.Bold)) {
                SizeF sz = g.MeasureString(badgeToDraw, font);
                float pw = sz.Width + 18;
                float ph = 24;
                float px = (rect.Width - pw) / 2f;
                float py = rect.Height - ph - 12;
                using (var bg = new SolidBrush(Color.FromArgb(210, 22, 30, 48)))
                using (var bd = new Pen(Color.FromArgb(200, 81, 207, 219), 1.2f))
                using (var fg = new SolidBrush(Color.White)) {
                    g.FillRectangle(bg, px, py, pw, ph);
                    g.DrawRectangle(bd, px, py, pw, ph);
                    g.DrawString(badgeToDraw, font, fg, px + 9, py + 4);
                }
            }
        }

        // Glowing cobalt border while operating (mimics dsh-cua-animations)
        if (activeGlow) {
            using (var outerPen = new Pen(Color.FromArgb(225, 82, 105, 225), 3f))
            using (var innerPen = new Pen(Color.FromArgb(140, 81, 207, 219), 1.2f)) {
                g.DrawRectangle(outerPen, 1.5f, 1.5f, rect.Width - 3f, rect.Height - 3f);
                g.DrawRectangle(innerPen, 3.5f, 3.5f, rect.Width - 7f, rect.Height - 7f);
            }
        } else {
            using (var pen = new Pen(Color.FromArgb(150, 82, 130, 235), 2f)) {
                g.DrawRectangle(pen, 1, 1, rect.Width - 2, rect.Height - 2);
            }
        }

        // Bottom-right resize grip
        using (var gripPen = new Pen(Color.FromArgb(165, 200, 215, 235), 1.5f)) {
            int r = rect.Right - 4;
            int b = rect.Bottom - 4;
            g.DrawLine(gripPen, r - 10, b, r, b - 10);
            g.DrawLine(gripPen, r - 5, b, r, b - 5);
        }
    }
}
"@

try { [PipNative]::SetProcessDpiAwarenessContext([IntPtr](-4)) | Out-Null } catch { }
[System.Windows.Forms.Application]::EnableVisualStyles()

$hwndVal = [IntPtr]::Zero
if (-not [string]::IsNullOrWhiteSpace($Hwnd)) {
    try { $hwndVal = [IntPtr]([long]$Hwnd) } catch { }
}

$form = New-Object FloatingPipForm($hwndVal, $WindowTitle, $StateFile, $IntervalMs, $AutoFollow)
[System.Windows.Forms.Application]::Run($form)

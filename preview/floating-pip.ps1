param(
    [string]$Hwnd = "",
    [string]$WindowTitle = "",
    [int]$IntervalMs = 250
)

$ErrorActionPreference = "Stop"

Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @"
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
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
    private int _intervalMs;
    private volatile bool _running = true;
    private volatile bool _paused = false;
    private volatile bool _targetMinimized = false;
    private volatile bool _targetLost = false;
    private bool _sizedToAspect = false;

    private readonly object _frameLock = new object();
    private Bitmap _currentFrame = null;
    private Thread _workerThread;

    // Drag / Resize state (manual so we never steal foreground focus)
    private bool _dragging = false;
    private bool _resizing = false;
    private Point _dragStartScreen;
    private Point _formStartLoc;
    private Size _formStartSize;

    // Hover overlay UI
    private Panel _topBar;
    private Label _titleLabel;
    private Button _btnRestore;
    private Button _btnOpacity;
    private Button _btnPause;
    private Button _btnClose;
    private System.Windows.Forms.Timer _hoverTimer;
    private int _opacityIdx = 0;
    private readonly double[] _opacities = new double[] { 0.98, 0.85, 0.65 };

    protected override bool ShowWithoutActivation {
        get { return true; }
    }

    protected override CreateParams CreateParams {
        get {
            CreateParams cp = base.CreateParams;
            // WS_EX_TOPMOST (0x8) | WS_EX_TOOLWINDOW (0x80) | WS_EX_NOACTIVATE (0x08000000)
            cp.ExStyle |= 0x00000008 | 0x00000080 | 0x08000000;
            return cp;
        }
    }

    public FloatingPipForm(IntPtr hwnd, string query, int intervalMs) {
        _targetHwnd = hwnd;
        _targetQuery = query ?? "";
        _intervalMs = Math.Max(120, Math.Min(3000, intervalMs));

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
        this.Size = new Size(440, 310);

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

        _hoverTimer = new System.Windows.Forms.Timer();
        _hoverTimer.Interval = 120;
        _hoverTimer.Tick += (s, e) => {
            bool inside = this.Bounds.Contains(Cursor.Position) || _dragging || _resizing || _targetMinimized || _targetLost;
            if (_topBar.Visible != inside) _topBar.Visible = inside;
        };
        _hoverTimer.Start();

        this.HandleCreated += (s, e) => {
            try {
                int cornerPref = 2; // DWMWCP_ROUND (Windows 11 rounded corners)
                PipNative.DwmSetWindowAttribute(this.Handle, 33, ref cornerPref, sizeof(int));
            } catch { }
        };

        this.FormClosing += (s, e) => {
            _running = false;
            try { _hoverTimer.Stop(); } catch { }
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
        _topBar.BackColor = Color.FromArgb(225, 22, 25, 33);
        _topBar.Padding = new Padding(8, 2, 6, 2);
        _topBar.Visible = true;

        var rightFlow = new FlowLayoutPanel();
        rightFlow.Dock = DockStyle.Right;
        rightFlow.AutoSize = true;
        rightFlow.FlowDirection = FlowDirection.LeftToRight;
        rightFlow.WrapContents = false;
        rightFlow.BackColor = Color.Transparent;

        _btnRestore = MakeBarBtn("还原", 44, Color.FromArgb(59, 130, 246));
        _btnRestore.Click += (s, e) => {
            if (_targetHwnd != IntPtr.Zero && PipNative.IsWindow(_targetHwnd)) {
                PipNative.ShowWindow(_targetHwnd, 4); // SW_SHOWNOACTIVATE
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
        while (_running) {
            if (_paused) {
                Thread.Sleep(150);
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
                        Thread.Sleep(600);
                        continue;
                    }
                }
                _targetLost = false;

                string latestTitle = PipNative.GetTitle(_targetHwnd);
                if (!string.IsNullOrWhiteSpace(latestTitle) && latestTitle != _targetTitle) {
                    _targetTitle = latestTitle;
                }

                if (PipNative.IsIconic(_targetHwnd)) {
                    bool changed = !_targetMinimized;
                    _targetMinimized = true;
                    if (changed) {
                        UpdateTitleBar();
                        SafeInvalidate();
                    }
                    Thread.Sleep(400);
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
                            int targetW = 460;
                            int targetH = Math.Max(180, Math.Min(640, (int)Math.Round((double)h * targetW / w)));
                            try {
                                this.BeginInvoke((Action)(() => {
                                    if (this.IsDisposed) return;
                                    Rectangle wa = Screen.PrimaryScreen.WorkingArea;
                                    this.Size = new Size(targetW, targetH);
                                    this.Location = new Point(wa.Right - targetW - 28, wa.Bottom - targetH - 48);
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
            Thread.Sleep(_intervalMs);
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

    protected override void OnPaint(PaintEventArgs e) {
        base.OnPaint(e);
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.InterpolationMode = InterpolationMode.HighQualityBilinear;

        Rectangle rect = this.ClientRectangle;

        Bitmap frameCopy = null;
        lock (_frameLock) {
            if (_currentFrame != null) {
                frameCopy = (Bitmap)_currentFrame.Clone();
            }
        }

        if (frameCopy != null && !_targetMinimized && !_targetLost) {
            try {
                float scale = Math.Min((float)rect.Width / frameCopy.Width, (float)rect.Height / frameCopy.Height);
                int dw = Math.Max(1, (int)Math.Round(frameCopy.Width * scale));
                int dh = Math.Max(1, (int)Math.Round(frameCopy.Height * scale));
                int dx = (rect.Width - dw) / 2;
                int dy = (rect.Height - dh) / 2;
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

        // Subtle crisp outer border + bottom-right resize grip
        using (var pen = new Pen(Color.FromArgb(170, 82, 130, 235), 2f)) {
            g.DrawRectangle(pen, 1, 1, rect.Width - 2, rect.Height - 2);
        }
        using (var gripPen = new Pen(Color.FromArgb(150, 200, 210, 230), 1.5f)) {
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

$form = New-Object FloatingPipForm($hwndVal, $WindowTitle, $IntervalMs)
[System.Windows.Forms.Application]::Run($form)

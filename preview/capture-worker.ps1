$ErrorActionPreference = 'Stop'
[Console]::InputEncoding  = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

Add-Type -ReferencedAssemblies System.Drawing, System.Web.Extensions -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

public static class CuaPreviewNative {
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdcBlt, uint nFlags);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
    [DllImport("user32.dll")] public static extern int GetWindowTextLength(IntPtr hWnd);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out int pvAttribute, int cbAttribute);
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

    private static ImageCodecInfo _jpegCodec;

    public static void Init() {
        try { SetProcessDpiAwarenessContext(new IntPtr(-4)); } catch { }
        foreach (var c in ImageCodecInfo.GetImageEncoders()) {
            if (c.MimeType == "image/jpeg") { _jpegCodec = c; break; }
        }
    }

    private static string GetTitle(IntPtr hWnd) {
        int len = GetWindowTextLength(hWnd);
        if (len <= 0) return "";
        var sb = new StringBuilder(len + 1);
        GetWindowText(hWnd, sb, sb.Capacity);
        return sb.ToString();
    }

    private static bool IsCloaked(IntPtr hWnd) {
        int cloaked = 0;
        try {
            if (DwmGetWindowAttribute(hWnd, 14, out cloaked, Marshal.SizeOf(typeof(int))) == 0) {
                return cloaked != 0;
            }
        } catch { }
        return false;
    }

    public static List<Dictionary<string, object>> ListWindows() {
        var result = new List<Dictionary<string, object>>();
        EnumWindows((hWnd, lParam) => {
            if (!IsWindowVisible(hWnd)) return true;
            if (IsCloaked(hWnd)) return true;
            string title = GetTitle(hWnd);
            if (string.IsNullOrWhiteSpace(title)) return true;

            bool minimized = IsIconic(hWnd);
            RECT r;
            GetWindowRect(hWnd, out r);
            int w = r.Right - r.Left;
            int h = r.Bottom - r.Top;
            if (!minimized && (w < 80 || h < 80)) return true;

            uint pid = 0;
            GetWindowThreadProcessId(hWnd, out pid);
            string procName = "";
            try {
                using (var p = Process.GetProcessById((int)pid)) {
                    procName = p.ProcessName;
                }
            } catch { }

            if (procName.Equals("TextInputHost", StringComparison.OrdinalIgnoreCase)) return true;

            result.Add(new Dictionary<string, object> {
                { "hwnd", hWnd.ToInt64().ToString() },
                { "title", title },
                { "processName", procName },
                { "width", w },
                { "height", h },
                { "isMinimized", minimized }
            });
            return true;
        }, IntPtr.Zero);
        return result;
    }

    public static Dictionary<string, object> RestoreWindow(long hwndVal) {
        IntPtr hwnd = new IntPtr(hwndVal);
        if (!IsWindow(hwnd)) {
            return new Dictionary<string, object> { { "ok", false }, { "error", "WINDOW_NOT_FOUND" } };
        }
        // SW_SHOWNOACTIVATE = 4: restore without stealing foreground focus
        ShowWindow(hwnd, 4);
        return new Dictionary<string, object> {
            { "ok", true },
            { "isMinimized", IsIconic(hwnd) }
        };
    }

    public static Dictionary<string, object> CaptureWindow(long hwndVal, int maxWidth, long quality) {
        var sw = Stopwatch.StartNew();
        IntPtr hwnd = new IntPtr(hwndVal);
        if (!IsWindow(hwnd)) {
            return new Dictionary<string, object> { { "ok", false }, { "error", "WINDOW_NOT_FOUND" } };
        }
        string title = GetTitle(hwnd);
        if (IsIconic(hwnd)) {
            return new Dictionary<string, object> {
                { "ok", false },
                { "error", "WINDOW_MINIMIZED" },
                { "title", title },
                { "isMinimized", true }
            };
        }
        RECT r;
        GetWindowRect(hwnd, out r);
        int w = r.Right - r.Left;
        int h = r.Bottom - r.Top;
        if (w <= 0 || h <= 0) {
            return new Dictionary<string, object> { { "ok", false }, { "error", "INVALID_SIZE" }, { "title", title } };
        }

        using (var src = new Bitmap(w, h, PixelFormat.Format32bppArgb)) {
            using (var g = Graphics.FromImage(src)) {
                IntPtr hdc = g.GetHdc();
                bool ok = PrintWindow(hwnd, hdc, 2); // PW_RENDERFULLCONTENT
                if (!ok) ok = PrintWindow(hwnd, hdc, 0);
                g.ReleaseHdc(hdc);
                if (!ok) {
                    return new Dictionary<string, object> { { "ok", false }, { "error", "PRINTWINDOW_FAILED" }, { "title", title } };
                }
            }

            int outW = w;
            int outH = h;
            Bitmap target = src;
            Bitmap resized = null;
            try {
                if (maxWidth > 0 && w > maxWidth) {
                    outW = maxWidth;
                    outH = Math.Max(1, (int)Math.Round((double)h * maxWidth / w));
                    resized = new Bitmap(outW, outH, PixelFormat.Format24bppRgb);
                    using (var rg = Graphics.FromImage(resized)) {
                        rg.InterpolationMode = InterpolationMode.HighQualityBicubic;
                        rg.PixelOffsetMode = PixelOffsetMode.HighQuality;
                        rg.DrawImage(src, 0, 0, outW, outH);
                    }
                    target = resized;
                }

                using (var ms = new MemoryStream()) {
                    if (_jpegCodec != null) {
                        using (var ep = new EncoderParameters(1)) {
                            ep.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, Math.Max(30, Math.Min(95, quality)));
                            target.Save(ms, _jpegCodec, ep);
                        }
                    } else {
                        target.Save(ms, ImageFormat.Jpeg);
                    }
                    sw.Stop();
                    return new Dictionary<string, object> {
                        { "ok", true },
                        { "title", title },
                        { "width", w },
                        { "height", h },
                        { "outWidth", outW },
                        { "outHeight", outH },
                        { "captureMs", sw.ElapsedMilliseconds },
                        { "dataUrl", "data:image/jpeg;base64," + Convert.ToBase64String(ms.ToArray()) }
                    };
                }
            } finally {
                if (resized != null) resized.Dispose();
            }
        }
    }
}
"@

[CuaPreviewNative]::Init()
$ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$ser.MaxJsonLength = 33554432

[Console]::Out.WriteLine('{"ready":true}')
[Console]::Out.Flush()

while ($null -ne ($line = [Console]::In.ReadLine())) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    try {
        $req = $ser.DeserializeObject($line)
        $id = $req["id"]
        $cmd = [string]$req["cmd"]
        $payload = $null
        if ($cmd -eq "list") {
            $payload = @{ ok = $true; windows = [CuaPreviewNative]::ListWindows() }
        } elseif ($cmd -eq "capture") {
            $hwnd = [long]$req["hwnd"]
            $maxW = if ($req.ContainsKey("maxWidth") -and $null -ne $req["maxWidth"]) { [int]$req["maxWidth"] } else { 1024 }
            $qual = if ($req.ContainsKey("quality") -and $null -ne $req["quality"]) { [long]$req["quality"] } else { 78 }
            $payload = [CuaPreviewNative]::CaptureWindow($hwnd, $maxW, $qual)
        } elseif ($cmd -eq "restore") {
            $hwnd = [long]$req["hwnd"]
            $payload = [CuaPreviewNative]::RestoreWindow($hwnd)
        } else {
            $payload = @{ ok = $false; error = "UNKNOWN_CMD" }
        }
        $resp = @{ id = $id; result = $payload }
        [Console]::Out.WriteLine($ser.Serialize($resp))
        [Console]::Out.Flush()
    } catch {
        $errResp = @{ id = $id; result = @{ ok = $false; error = $_.Exception.Message } }
        [Console]::Out.WriteLine($ser.Serialize($errResp))
        [Console]::Out.Flush()
    }
}

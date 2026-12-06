// Ventanas: el modo de Enlace en que cada ventana del PC es una ventana del iPad.
//
// El iPad abre una transmision de la pantalla virtual que hace de lienzo. Aqui
// se acomodan, sin taparse, solo las ventanas que el iPad abrio; cada ventana
// del iPad muestra su recorte del lienzo. Las demas siguen en el monitor del PC.
//
// MoonlightWeb pasa los mensajes del canal "windows" (id 8) por la tuberia
// \\.\pipe\EnlaceVentanas: una linea JSON por mensaje, en los dos sentidos.
// Todo lo que toca ventanas corre en el hilo de la interfaz (los ganchos de
// WinEvent necesitan su bucle de mensajes).
//
// Compilar: windows\instalar.ps1 (csc de .NET Framework 4, C# 5).
// Prueba sin tocar nada: EnlacePC.exe --ventanas (la lista, en JSON).
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

static class Ventanas {
  // ---- Win32 ----
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; public int W { get { return R - L; } } public int H { get { return B - T; } } }
  [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
  [StructLayout(LayoutKind.Sequential)] struct PLACEMENT { public int Size, Flags, Show; public POINT Min, Max; public RECT Normal; }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct MONITORINFOEX { public int Size; public RECT Monitor, Work; public int Flags; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Device; }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct DISPLAY_DEVICE { public int cb; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Str; public int Flags; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Id; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Key; }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct SHFILEINFO { public IntPtr hIcon; public int iIcon; public uint attr; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string name; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 80)] public string type; }
  delegate bool EnumProc(IntPtr h, IntPtr l);
  delegate bool MonitorProc(IntPtr m, IntPtr dc, IntPtr r, IntPtr l);
  delegate void WinEventProc(IntPtr hook, uint ev, IntPtr h, int obj, int child, uint thread, uint time);

  [DllImport("user32")] static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32")] static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr clip, MonitorProc f, IntPtr l);
  [DllImport("user32", CharSet = CharSet.Unicode)] static extern bool GetMonitorInfo(IntPtr m, ref MONITORINFOEX i);
  [DllImport("user32", CharSet = CharSet.Unicode)] static extern bool EnumDisplayDevices(string dev, int i, ref DISPLAY_DEVICE d, int f);
  [DllImport("user32")] static extern IntPtr MonitorFromWindow(IntPtr h, int f);
  [DllImport("user32")] static extern bool IsWindow(IntPtr h);
  [DllImport("user32")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32")] static extern bool IsIconic(IntPtr h);
  [DllImport("user32")] static extern bool IsZoomed(IntPtr h);
  [DllImport("user32")] static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32")] static extern IntPtr GetShellWindow();
  [DllImport("user32")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
  [DllImport("user32")] static extern IntPtr GetAncestor(IntPtr h, uint flags);
  [DllImport("user32", CharSet = CharSet.Unicode)] static extern int GetWindowTextLength(IntPtr h);
  [DllImport("user32", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32", EntryPoint = "GetWindowLongW")] static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32")] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32")] static extern bool GetWindowPlacement(IntPtr h, ref PLACEMENT p);
  [DllImport("user32")] static extern bool SetWindowPlacement(IntPtr h, ref PLACEMENT p);
  [DllImport("user32")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hh, uint f);
  [DllImport("user32")] static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
  [DllImport("user32")] static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32")] static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32")] static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, IntPtr l, uint f, uint ms, out IntPtr r);
  [DllImport("user32", EntryPoint = "GetClassLongPtrW")] static extern IntPtr GetClassLongPtr(IntPtr h, int i);
  [DllImport("user32")] static extern bool PrintWindow(IntPtr h, IntPtr dc, uint f);
  [DllImport("user32")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
  [DllImport("user32")] static extern IntPtr SetWinEventHook(uint min, uint max, IntPtr mod, WinEventProc f, uint pid, uint tid, uint flags);
  [DllImport("user32")] static extern bool UnhookWinEvent(IntPtr hook);
  [DllImport("user32")] static extern bool DestroyIcon(IntPtr h);
  [DllImport("kernel32")] static extern uint GetCurrentThreadId();
  [DllImport("kernel32")] static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
  [DllImport("kernel32")] static extern bool CloseHandle(IntPtr h);
  [DllImport("kernel32", CharSet = CharSet.Unicode)] static extern bool QueryFullProcessImageName(IntPtr p, int f, StringBuilder s, ref int n);
  [DllImport("dwmapi")] static extern int DwmGetWindowAttribute(IntPtr h, int a, out RECT r, int size);
  [DllImport("dwmapi")] static extern int DwmGetWindowAttribute(IntPtr h, int a, out int v, int size);
  [DllImport("shell32", CharSet = CharSet.Unicode)] static extern IntPtr SHGetFileInfo(string path, uint attr, ref SHFILEINFO i, int size, uint flags);
  [DllImport("shell32")] static extern int SHGetImageList(int list, ref Guid riid, out IImageList ppv);

  [ComImport, Guid("46EB5926-582E-4017-9FDF-E8998DAA0950"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IImageList {
    [PreserveSig] int Add(IntPtr a, IntPtr b, out int i);
    [PreserveSig] int ReplaceIcon(int i, IntPtr icon, out int o);
    [PreserveSig] int SetOverlayImage(int a, int b);
    [PreserveSig] int Replace(int i, IntPtr a, IntPtr b);
    [PreserveSig] int AddMasked(IntPtr a, int c, out int i);
    [PreserveSig] int Draw(IntPtr p);
    [PreserveSig] int Remove(int i);
    [PreserveSig] int GetIcon(int i, int flags, out IntPtr icon);
  }

  const int GWL_STYLE = -16, GWL_EXSTYLE = -20;
  const int WS_POPUP = unchecked((int)0x80000000), WS_CHILD = 0x40000000;
  const int WS_EX_TOOLWINDOW = 0x80, WS_EX_APPWINDOW = 0x40000, WS_EX_NOACTIVATE = 0x08000000;
  const uint GW_OWNER = 4, GA_ROOT = 2, GA_ROOTOWNER = 3;
  const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOZORDER = 0x4, SWP_NOACTIVATE = 0x10, SWP_ASYNC = 0x4000;
  const int SW_RESTORE = 9, SW_SHOWNOACTIVATE = 4;
  const int DWMWA_EXTENDED_FRAME_BOUNDS = 9, DWMWA_CLOAKED = 14;
  static readonly IntPtr PerMonitorV2 = new IntPtr(-4);

  // ---- Estado ----
  /// Una ventana del PC que el iPad tiene abierta.
  class Abierta {
    public IntPtr H; public uint Pid; public PLACEMENT Orig; public bool Hidden; public int W, Hgt; public string Last = "";
  }
  /// El modo ventanas: hay un iPad conectado por la tuberia y dijo hola.
  public static volatile bool Activo;
  static Control ui;
  static readonly Dictionary<long, Abierta> abiertas = new Dictionary<long, Abierta>();
  static readonly List<long> orden = new List<long>();
  static int escala = 200;
  static bool listoEnviado;
  static string ultimoLayout = "";
  static DateTime lanzadoHasta = DateTime.MinValue;
  static readonly HashSet<long> anunciadas = new HashSet<long>();
  static readonly Dictionary<long, PLACEMENT> trasladadas = new Dictionary<long, PLACEMENT>();
  static readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = 8 << 20 };
  static readonly System.Windows.Forms.Timer layoutTimer = new System.Windows.Forms.Timer();
  static readonly Dictionary<string, string> iconos = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
  static WinEventProc hookProc; // vivo mientras haya gancho
  static readonly List<IntPtr> ganchos = new List<IntPtr>();
  const int Gap = 10;
  /// El tamano del lienzo que pide el iPad: ningun iPad tiene esa pantalla,
  /// asi se sabe ya al aparecer la pantalla virtual que es el modo ventanas.
  public const int LienzoW = 3840, LienzoH = 2160;

  static void Log(string s) { P.Log("ventanas: " + s); }

  // ---- Tuberia ----
  static readonly object sendLock = new object();
  static BlockingCollection<string> salida;

  public static void Start(Control owner) {
    ui = owner;
    layoutTimer.Interval = 33;
    // En el contexto por monitor, como Tick: si no, el lienzo sale en pixeles
    // virtualizados (3360x1890 a 175 %) y los marcos en fisicos, y el iPad
    // recortaba de mas.
    layoutTimer.Tick += (o, e) => {
      layoutTimer.Stop();
      if (!Activo) return;
      var old = SetThreadDpiAwarenessContext(PerMonitorV2);
      try { Layout(false); } finally { SetThreadDpiAwarenessContext(old); }
    };
    hookProc = OnWinEvent;
    var t = new Thread(Serve) { IsBackground = true, Name = "EnlaceVentanas" };
    t.Start();
  }

  static void Serve() {
    while (true) {
      NamedPipeServerStream pipe = null;
      BlockingCollection<string> q = null;
      try {
        var sec = new PipeSecurity();
        sec.AddAccessRule(new PipeAccessRule(WindowsIdentity.GetCurrent().User, PipeAccessRights.FullControl, AccessControlType.Allow));
        sec.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null), PipeAccessRights.ReadWrite, AccessControlType.Allow));
        sec.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null), PipeAccessRights.ReadWrite, AccessControlType.Allow));
        pipe = new NamedPipeServerStream("EnlaceVentanas", PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous, 1 << 16, 1 << 16, sec);
        pipe.WaitForConnection();
        q = new BlockingCollection<string>(4096);
        lock (sendLock) salida = q;
        var p = pipe;
        var writer = new Thread(() => {
          try { foreach (var s in q.GetConsumingEnumerable()) { var b = Encoding.UTF8.GetBytes(s + "\n"); p.Write(b, 0, b.Length); p.Flush(); } } catch {}
        }) { IsBackground = true };
        writer.Start();
        var reader = new StreamReader(pipe, new UTF8Encoding(false));
        string line;
        while ((line = reader.ReadLine()) != null) {
          if (line.Length == 0) continue;
          var l = line;
          ui.BeginInvoke((Action)(() => Handle(l)));
        }
      } catch (Exception e) { Log("tuberia: " + e.Message); Thread.Sleep(500); }
      finally {
        lock (sendLock) { if (salida == q) salida = null; }
        if (q != null) q.CompleteAdding();
        try { if (pipe != null) pipe.Dispose(); } catch {}
        try { ui.BeginInvoke((Action)End); } catch {}
      }
    }
  }

  static void Send(Dictionary<string, object> m) {
    m["type"] = "win";
    string s = json.Serialize(m);
    lock (sendLock) { if (salida != null && !salida.IsAddingCompleted) salida.TryAdd(s); }
  }

  static Dictionary<string, object> Msg(string op) { var d = new Dictionary<string, object>(); d["op"] = op; return d; }

  // ---- Mensajes del iPad ----
  static void Handle(string line) {
    Dictionary<string, object> m;
    try { m = json.Deserialize<Dictionary<string, object>>(line); } catch { return; }
    string op = Str(m, "op");
    var old = SetThreadDpiAwarenessContext(PerMonitorV2);
    try {
      switch (op) {
        case "hello": Hello(m); break;
        case "list": List(Bool(m, "thumbs")); break;
        case "thumb": Thumb(Long(m, "id")); break;
        case "apps": Apps(); break;
        case "open": Open(Long(m, "id"), Int(m, "w"), Int(m, "h")); break;
        case "resize": Resize(Long(m, "id"), Int(m, "w"), Int(m, "h")); break;
        case "show": Show(Long(m, "id"), Bool(m, "visible")); break;
        case "focus": Focus(Long(m, "id")); break;
        case "close": Close(Long(m, "id")); break;
        case "quit": { long id = Long(m, "id"); if (IsWindow((IntPtr)id)) PostMessage((IntPtr)id, 0x0010, IntPtr.Zero, IntPtr.Zero); break; }
        case "launch": Launch(Str(m, "path")); break;
        case "bye": End(); break;
      }
    } catch (Exception e) { Log(op + ": " + e.Message); var r = Msg("error"); r["about"] = op; r["message"] = e.Message; Send(r); }
    finally { SetThreadDpiAwarenessContext(old); }
  }

  static string Str(Dictionary<string, object> m, string k) { object v; return m.TryGetValue(k, out v) && v != null ? v.ToString() : ""; }
  static long Long(Dictionary<string, object> m, string k) { object v; if (!m.TryGetValue(k, out v) || v == null) return 0; try { return Convert.ToInt64(v); } catch { return 0; } }
  static int Int(Dictionary<string, object> m, string k) { return (int)Math.Max(int.MinValue, Math.Min(int.MaxValue, Long(m, k))); }
  static bool Bool(Dictionary<string, object> m, string k) { object v; return m.TryGetValue(k, out v) && v is bool && (bool)v; }

  static void Hello(Dictionary<string, object> m) {
    int s = Int(m, "scale");
    escala = s >= 100 && s <= 300 ? s : 200;
    Activo = true;
    Enganchar(true);
    listoEnviado = false;
    ultimoLayout = "";
    Log("iPad conectado en modo ventanas, escala " + escala + "%");
    Devolver(); // lo que el traslado automatico ya habia movido
    Ready();
  }

  /// Avisa del lienzo cuando la pantalla virtual ya esta.
  static void Ready() {
    if (!Activo || listoEnviado) return;
    MONITORINFOEX mi;
    if (!Lienzo(out mi)) return;
    P.EscalaVentanas(escala);
    listoEnviado = true;
    var r = Msg("ready");
    r["canvas"] = new[] { mi.Monitor.W, mi.Monitor.H };
    r["work"] = new[] { mi.Work.L - mi.Monitor.L, mi.Work.T - mi.Monitor.T, mi.Work.W, mi.Work.H };
    r["scale"] = escala;
    Send(r);
    Log("lienzo " + mi.Monitor.W + "x" + mi.Monitor.H);
  }

  /// Cada segundo, desde el temporizador de EnlacePC.
  public static void Tick() {
    if (!Activo) return;
    var old = SetThreadDpiAwarenessContext(PerMonitorV2);
    try { Ready(); if (listoEnviado) Layout(false); } finally { SetThreadDpiAwarenessContext(old); }
  }

  /// El iPad se fue: cada ventana vuelve a donde estaba.
  static void End() {
    if (!Activo && abiertas.Count == 0) return;
    var old = SetThreadDpiAwarenessContext(PerMonitorV2);
    try {
      foreach (var a in abiertas.Values) Restore(a);
      abiertas.Clear(); orden.Clear(); anunciadas.Clear();
    } finally { SetThreadDpiAwarenessContext(old); }
    if (Activo) Log("iPad desconectado: ventanas devueltas");
    Activo = false;
    Enganchar(false);
    listoEnviado = false;
  }

  /// Los avisos de ventanas de todo el sistema, solo con el iPad en modo
  /// ventanas: incluyen cada movimiento del cursor, y sin el iPad sobran.
  static void Enganchar(bool on) {
    if (on == (ganchos.Count > 0)) return;
    if (!on) {
      foreach (var g in ganchos) UnhookWinEvent(g);
      ganchos.Clear();
      return;
    }
    ganchos.Add(SetWinEventHook(0x0003, 0x0017, IntPtr.Zero, hookProc, 0, 0, 0)); // primer plano, menus, minimizar
    ganchos.Add(SetWinEventHook(0x8000, 0x800C, IntPtr.Zero, hookProc, 0, 0, 0)); // crear, mostrar, ocultar, mover, titulo
    ganchos.RemoveAll(g => g == IntPtr.Zero);
  }

  // ---- Ventanas ----
  static bool Cloaked(IntPtr h) { int c; return DwmGetWindowAttribute(h, DWMWA_CLOAKED, out c, 4) == 0 && c != 0; }

  /// Una ventana de aplicacion, como las que salen en Alt+Tab.
  static bool IsApp(IntPtr h) {
    if (h == GetShellWindow() || !IsWindowVisible(h) || GetWindowTextLength(h) == 0) return false;
    // Solo ventanas de primer nivel: las hijas (la "Chrome Legacy Window" de
    // Chrome, controles de otros programas) tambien avisan al mostrarse.
    if (GetAncestor(h, GA_ROOT) != h || (GetWindowLong(h, GWL_STYLE) & WS_CHILD) != 0) return false;
    int ex = GetWindowLong(h, GWL_EXSTYLE);
    if ((ex & WS_EX_TOOLWINDOW) != 0 && (ex & WS_EX_APPWINDOW) == 0) return false;
    if ((ex & WS_EX_APPWINDOW) == 0 && GetWindow(h, GW_OWNER) != IntPtr.Zero) return false;
    if ((ex & WS_EX_NOACTIVATE) != 0 && (ex & WS_EX_APPWINDOW) == 0) return false;
    if (Cloaked(h)) return false;
    return !Shell(h);
  }

  /// El escritorio y la barra de tareas (y lo que cuelga de ellos): son del
  /// mismo proceso que el Explorador, pero no son suyos.
  static bool Shell(IntPtr h) {
    if (h == GetShellWindow()) return true;
    foreach (var w in new[] { h, GetAncestor(h, GA_ROOTOWNER) }) {
      var c = Class(w);
      if (c == "Progman" || c == "WorkerW" || c == "Shell_TrayWnd" || c == "Shell_SecondaryTrayWnd" || c == "NotifyIconOverflowWindow" ||
          c.StartsWith("EdgeUiInput")) return true;
    }
    return false;
  }

  static string Title(IntPtr h) { int n = GetWindowTextLength(h); var s = new StringBuilder(n + 2); GetWindowText(h, s, s.Capacity); return s.ToString(); }
  static string Class(IntPtr h) { var s = new StringBuilder(128); GetClassName(h, s, s.Capacity); return s.ToString(); }

  static string ExePath(uint pid) {
    IntPtr p = OpenProcess(0x1000, false, pid);
    if (p == IntPtr.Zero) return "";
    try { var s = new StringBuilder(1024); int n = s.Capacity; return QueryFullProcessImageName(p, 0, s, ref n) ? s.ToString() : ""; } finally { CloseHandle(p); }
  }

  static string AppName(string exe, IntPtr h) {
    if (exe.Length > 0) {
      try {
        var v = FileVersionInfo.GetVersionInfo(exe);
        if (!string.IsNullOrEmpty(v.FileDescription) && v.FileDescription.Trim().Length > 1) return v.FileDescription.Trim();
        if (!string.IsNullOrEmpty(v.ProductName)) return v.ProductName.Trim();
      } catch {}
      return Path.GetFileNameWithoutExtension(exe);
    }
    return Title(h);
  }

  /// El marco visible (sin los bordes invisibles de Windows 10 y 11).
  static RECT Frame(IntPtr h) {
    RECT r;
    if (DwmGetWindowAttribute(h, DWMWA_EXTENDED_FRAME_BOUNDS, out r, Marshal.SizeOf(typeof(RECT))) == 0 && r.W > 0) return r;
    GetWindowRect(h, out r);
    return r;
  }

  static bool IsMoonlight(string device) {
    for (int i = 0; ; i++) {
      var d = new DISPLAY_DEVICE { cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE)) };
      if (!EnumDisplayDevices(device, i, ref d, 1)) return false;
      if ((d.Id ?? "").IndexOf("MTT1337", StringComparison.OrdinalIgnoreCase) >= 0) return true;
    }
  }

  /// La pantalla virtual de MoonlightWeb: el lienzo.
  static bool Lienzo(out MONITORINFOEX found) {
    var f = new MONITORINFOEX(); bool ok = false;
    EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (m, dc, r, l) => {
      var i = new MONITORINFOEX { Size = Marshal.SizeOf(typeof(MONITORINFOEX)) };
      if (GetMonitorInfo(m, ref i) && IsMoonlight(i.Device)) { f = i; ok = true; return false; }
      return true;
    }, IntPtr.Zero);
    found = f;
    return ok;
  }

  /// El monitor del PC donde vuelve una ventana que no estaba en otro: el principal.
  static bool Principal(out MONITORINFOEX found) {
    var f = new MONITORINFOEX(); bool ok = false;
    EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (m, dc, r, l) => {
      var i = new MONITORINFOEX { Size = Marshal.SizeOf(typeof(MONITORINFOEX)) };
      if (GetMonitorInfo(m, ref i) && !IsMoonlight(i.Device) && (!ok || (i.Flags & 1) != 0)) { f = i; ok = true; }
      return true;
    }, IntPtr.Zero);
    found = f;
    return ok;
  }

  static bool OnRect(RECT a, RECT b) { return a.L < b.R && b.L < a.R && a.T < b.B && b.T < a.B; }

  static Dictionary<string, object> Info(IntPtr h) {
    uint pid; GetWindowThreadProcessId(h, out pid);
    string exe = ExePath(pid);
    var d = new Dictionary<string, object>();
    d["id"] = (long)h;
    d["title"] = Title(h);
    d["app"] = AppName(exe, h);
    d["exe"] = Path.GetFileName(exe);
    d["icon"] = Icon(exe, h);
    d["open"] = abiertas.ContainsKey((long)h);
    d["minimized"] = IsIconic(h);
    return d;
  }

  /// Todas las ventanas de aplicacion: una por mensaje (el canal tiene limite
  /// de tamano por mensaje), y al final "listend".
  static void List(bool thumbs) {
    var hs = new List<IntPtr>();
    EnumWindows((h, l) => { if (IsApp(h)) hs.Add(h); return true; }, IntPtr.Zero);
    int n = 0;
    foreach (var h in hs) {
      var w = Msg("window"); w["window"] = Info(h); w["index"] = n++;
      Send(w);
    }
    var e = Msg("listend"); e["count"] = n; Send(e);
    if (thumbs) foreach (var h in hs) Thumb((long)h);
  }

  /// Una miniatura JPEG de hasta 480 px. Las minimizadas no tienen imagen.
  static void Thumb(long id) {
    var h = (IntPtr)id;
    if (!IsWindow(h) || IsIconic(h)) return;
    RECT r; GetWindowRect(h, out r);
    if (r.W < 8 || r.H < 8 || r.W > 8192 || r.H > 8192) return;
    try {
      using (var full = new Bitmap(r.W, r.H, PixelFormat.Format32bppArgb)) {
        using (var g = Graphics.FromImage(full)) {
          IntPtr dc = g.GetHdc();
          bool ok = PrintWindow(h, dc, 2);
          g.ReleaseHdc(dc);
          if (!ok) return;
        }
        RECT f = Frame(h);
        var crop = new Rectangle(Math.Max(0, f.L - r.L), Math.Max(0, f.T - r.T), Math.Min(f.W, r.W), Math.Min(f.H, r.H));
        if (crop.Width < 8 || crop.Height < 8) crop = new Rectangle(0, 0, r.W, r.H);
        double k = Math.Min(1.0, 480.0 / Math.Max(crop.Width, crop.Height));
        int tw = Math.Max(1, (int)(crop.Width * k)), th = Math.Max(1, (int)(crop.Height * k));
        using (var small = new Bitmap(tw, th, PixelFormat.Format24bppRgb)) {
          using (var g = Graphics.FromImage(small)) {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.DrawImage(full, new Rectangle(0, 0, tw, th), crop, GraphicsUnit.Pixel);
          }
          var m = Msg("thumb"); m["id"] = id; m["w"] = crop.Width; m["h"] = crop.Height; m["jpeg"] = Jpeg(small, 72);
          Send(m);
        }
      }
    } catch (Exception e) { Log("miniatura: " + e.Message); }
  }

  static string Jpeg(Bitmap b, long q) {
    var codec = ImageCodecInfo.GetImageEncoders().First(c => c.FormatID == ImageFormat.Jpeg.Guid);
    var p = new EncoderParameters(1); p.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, q);
    using (var s = new MemoryStream()) { b.Save(s, codec, p); return Convert.ToBase64String(s.ToArray()); }
  }

  /// El icono grande del programa (o del acceso directo), PNG de 64 px.
  static string Icon(string path, IntPtr h) {
    string key = path.Length > 0 ? path : "hwnd:" + Class(h);
    string cached;
    if (iconos.TryGetValue(key, out cached)) return cached;
    // En disco: los iconos de un programa no cambian (y extraerlos es lo lento).
    string file = null;
    if (path.Length > 0) {
      try {
        long stamp = File.Exists(path) ? File.GetLastWriteTimeUtc(path).Ticks : 0;
        using (var sha = System.Security.Cryptography.SHA1.Create())
          file = Path.Combine(IconDir, BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(path.ToLowerInvariant() + "|" + stamp))).Replace("-", "") + ".png");
        if (File.Exists(file)) { cached = Convert.ToBase64String(File.ReadAllBytes(file)); iconos[key] = cached; return cached; }
      } catch { file = null; }
    }
    IntPtr hi = IntPtr.Zero; bool destroy = true;
    if (path.Length > 0 && !path.EndsWith("ApplicationFrameHost.exe", StringComparison.OrdinalIgnoreCase)) hi = ShellIcon(path);
    if (hi == IntPtr.Zero && h != IntPtr.Zero) {
      IntPtr r;
      if (SendMessageTimeout(h, 0x7F, (IntPtr)1, IntPtr.Zero, 2, 150, out r) != IntPtr.Zero && r != IntPtr.Zero) hi = r;
      if (hi == IntPtr.Zero) hi = GetClassLongPtr(h, -14);
      destroy = false;
    }
    string png = "";
    if (hi != IntPtr.Zero) {
      try {
        using (var ic = System.Drawing.Icon.FromHandle(hi))
        using (var src = ic.ToBitmap())
        using (var b = new Bitmap(64, 64, PixelFormat.Format32bppArgb)) {
          using (var g = Graphics.FromImage(b)) {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            // Un icono de 256 con el dibujo en la esquina (tamaño real 48): se recorta lo vacio.
            var used = Used(src);
            g.DrawImage(src, new Rectangle(0, 0, 64, 64), used, GraphicsUnit.Pixel);
          }
          using (var s = new MemoryStream()) { b.Save(s, ImageFormat.Png); png = Convert.ToBase64String(s.ToArray()); }
        }
      } catch {}
      if (destroy) DestroyIcon(hi);
    }
    iconos[key] = png;
    if (file != null && png.Length > 0) { try { Directory.CreateDirectory(IconDir); File.WriteAllBytes(file, Convert.FromBase64String(png)); } catch {} }
    return png;
  }

  static readonly string IconDir = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "iconos");

  /// La parte con dibujo de un icono, cuadrada.
  static Rectangle Used(Bitmap b) {
    int w = b.Width, h = b.Height, x1 = w, y1 = h, x2 = -1, y2 = -1;
    var d = b.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
    try {
      var px = new int[w * h]; Marshal.Copy(d.Scan0, px, 0, px.Length);
      for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) if (((px[y * w + x] >> 24) & 0xff) > 8) { if (x < x1) x1 = x; if (x > x2) x2 = x; if (y < y1) y1 = y; if (y > y2) y2 = y; }
    } finally { b.UnlockBits(d); }
    if (x2 < 0) return new Rectangle(0, 0, w, h);
    int side = Math.Max(x2 - x1 + 1, y2 - y1 + 1);
    int cx = (x1 + x2 + 1) / 2, cy = (y1 + y2 + 1) / 2;
    int sx = Math.Max(0, Math.Min(w - side, cx - side / 2)), sy = Math.Max(0, Math.Min(h - side, cy - side / 2));
    return new Rectangle(sx, sy, Math.Min(side, w), Math.Min(side, h));
  }

  static IntPtr ShellIcon(string path) {
    var i = new SHFILEINFO();
    if (SHGetFileInfo(path, 0, ref i, Marshal.SizeOf(typeof(SHFILEINFO)), 0x4000) == IntPtr.Zero) return IntPtr.Zero; // SYSICONINDEX
    var iid = new Guid("46EB5926-582E-4017-9FDF-E8998DAA0950");
    foreach (int list in new[] { 4, 2 }) { // jumbo (256), extra grande (48)
      IImageList il;
      if (SHGetImageList(list, ref iid, out il) != 0 || il == null) continue;
      IntPtr hi;
      if (il.GetIcon(i.iIcon, 1, out hi) == 0 && hi != IntPtr.Zero) return hi;
    }
    return IntPtr.Zero;
  }

  /// Los accesos directos del menu Inicio, por lotes de 4 con su icono
  /// (unos 30 KB por mensaje: el canal tiene limite por mensaje).
  static void Apps() {
    var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    var list = new List<KeyValuePair<string, string>>();
    foreach (var root in new[] { Environment.GetFolderPath(Environment.SpecialFolder.CommonStartMenu), Environment.GetFolderPath(Environment.SpecialFolder.StartMenu) }) {
      if (string.IsNullOrEmpty(root) || !Directory.Exists(root)) continue;
      foreach (var f in Lnks(root, 0)) {
        string name = Path.GetFileNameWithoutExtension(f);
        string low = name.ToLowerInvariant();
        if (Junk.Any(j => low.Contains(j))) continue;
        if (!seen.Add(name)) continue;
        list.Add(new KeyValuePair<string, string>(name, f));
      }
    }
    list.Sort((a, b) => string.Compare(a.Key, b.Key, StringComparison.CurrentCultureIgnoreCase));
    var batch = new List<object>();
    for (int i = 0; i < list.Count; i++) {
      var a = new Dictionary<string, object>();
      a["name"] = list[i].Key; a["path"] = list[i].Value; a["icon"] = Icon(list[i].Value, IntPtr.Zero);
      batch.Add(a);
      if (batch.Count == 4 || i == list.Count - 1) { var m = Msg("apps"); m["apps"] = batch.ToArray(); m["done"] = i == list.Count - 1; Send(m); batch = new List<object>(); }
    }
    if (list.Count == 0) { var m = Msg("apps"); m["apps"] = new object[0]; m["done"] = true; Send(m); }
  }

  static readonly string[] Junk = { "uninstall", "desinstal", "readme", "léame", "help", "ayuda", "website", "documentation", "release notes", "manual", "license", "licencia", "reset", "sample", "tutorial", "what's new", "novedades", "getting started", "user guide" };

  /// Los .lnk de una carpeta y sus subcarpetas; una carpeta sin permiso se salta.
  static IEnumerable<string> Lnks(string dir, int depth) {
    string[] files = new string[0], dirs = new string[0];
    try { files = Directory.GetFiles(dir, "*.lnk"); } catch {}
    try { if (depth < 4) dirs = Directory.GetDirectories(dir); } catch {}
    foreach (var f in files) yield return f;
    foreach (var d in dirs) foreach (var f in Lnks(d, depth + 1)) yield return f;
  }

  static void Launch(string path) {
    // Solo accesos directos del menu Inicio: nada que el iPad invente.
    string full;
    try { full = Path.GetFullPath(path); } catch { return; }
    bool inStart = false;
    foreach (var root in new[] { Environment.GetFolderPath(Environment.SpecialFolder.CommonStartMenu), Environment.GetFolderPath(Environment.SpecialFolder.StartMenu) })
      if (!string.IsNullOrEmpty(root) && full.StartsWith(root.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase)) inStart = true;
    if (!inStart || !full.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase) || !File.Exists(full)) { Log("lanzar: ruta no permitida"); return; }
    lanzadoHasta = DateTime.UtcNow.AddSeconds(25);
    Process.Start(new ProcessStartInfo(full) { UseShellExecute = true });
    Log("lanzada " + Path.GetFileNameWithoutExtension(full));
  }

  // ---- Lienzo ----
  static RECT WorkRel(MONITORINFOEX mi) { return new RECT { L = mi.Work.L - mi.Monitor.L, T = mi.Work.T - mi.Monitor.T, R = mi.Work.R - mi.Monitor.L, B = mi.Work.B - mi.Monitor.T }; }

  /// Un sitio libre de w x h en el lienzo (coordenadas del lienzo), sin tocar
  /// las demas abiertas visibles.
  static bool Hueco(RECT work, int w, int h, long except, out int x, out int y) {
    var taken = new List<RECT>();
    MONITORINFOEX mi; Lienzo(out mi);
    foreach (var kv in abiertas) {
      if (kv.Key == except || kv.Value.Hidden) continue;
      RECT f = Frame(kv.Value.H);
      taken.Add(new RECT { L = f.L - mi.Monitor.L - Gap, T = f.T - mi.Monitor.T - Gap, R = f.R - mi.Monitor.L + Gap, B = f.B - mi.Monitor.T + Gap });
    }
    var xs = new List<int> { work.L }; var ys = new List<int> { work.T };
    foreach (var t in taken) { xs.Add(t.R); ys.Add(t.B); }
    xs.Sort(); ys.Sort();
    foreach (int cy in ys) foreach (int cx in xs) {
      var c = new RECT { L = cx, T = cy, R = cx + w, B = cy + h };
      if (c.R > work.R || c.B > work.B || c.L < work.L || c.T < work.T) continue;
      bool free = true;
      foreach (var t in taken) if (OnRect(c, t)) { free = false; break; }
      if (free) { x = cx; y = cy; return true; }
    }
    x = work.L; y = work.T;
    return false;
  }

  /// Saca del lienzo las abiertas que el iPad no esta mostrando, para hacer sitio.
  static void Desalojar(long except) {
    foreach (var kv in abiertas) if (kv.Key != except && kv.Value.Hidden && OnCanvas(kv.Value.H)) Restore(kv.Value, true);
  }

  static bool OnCanvas(IntPtr h) {
    MONITORINFOEX mi;
    return Lienzo(out mi) && OnRect(Frame(h), mi.Monitor);
  }

  /// Coloca la ventana en el lienzo con su marco visible de w x h.
  static void Put(Abierta a, int w, int h) {
    MONITORINFOEX mi;
    if (!Lienzo(out mi)) throw new Exception("La pantalla virtual aun no esta lista.");
    RECT work = WorkRel(mi);
    w = Math.Max(160, Math.Min(w, work.W)); h = Math.Max(120, Math.Min(h, work.H));
    if (IsIconic(a.H) || IsZoomed(a.H)) ShowWindow(a.H, SW_RESTORE);
    int x, y;
    if (!Hueco(work, w, h, (long)a.H, out x, out y)) {
      Desalojar((long)a.H);
      if (!Hueco(work, w, h, (long)a.H, out x, out y)) {
        // No cabe entera: se reduce lo justo; el iPad la amplia.
        for (double k = 0.9; k >= 0.5; k -= 0.1) {
          int sw = (int)(w * k), sh = (int)(h * k);
          if (Hueco(work, sw, sh, (long)a.H, out x, out y)) { w = sw; h = sh; break; }
        }
      }
    }
    // Primero al lienzo (Windows reescala la ventana si cambia de DPI), luego el tamaño.
    RECT wr = new RECT(); GetWindowRect(a.H, out wr);
    SetWindowPos(a.H, IntPtr.Zero, mi.Monitor.L + x, mi.Monitor.T + y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    Size(a, mi, x, y, w, h);
    a.W = w; a.Hgt = h; a.Hidden = false;
  }

  /// Ajusta el marco visible a x, y, w, h teniendo en cuenta los bordes invisibles.
  static void Size(Abierta a, MONITORINFOEX mi, int x, int y, int w, int h) {
    RECT wr, f;
    GetWindowRect(a.H, out wr); f = Frame(a.H);
    int l = f.L - wr.L, t = f.T - wr.T, r = wr.R - f.R, b = wr.B - f.B;
    if (l < 0 || l > 32) l = 0; if (t < 0 || t > 32) t = 0; if (r < 0 || r > 32) r = 0; if (b < 0 || b > 32) b = 0;
    SetWindowPos(a.H, IntPtr.Zero, mi.Monitor.L + x - l, mi.Monitor.T + y - t, w + l + r, h + t + b, SWP_NOZORDER | SWP_NOACTIVATE);
  }

  static void Open(long id, int w, int h) {
    var hw = (IntPtr)id;
    // Una que no es de primer nivel (una hija de otro programa) no se mueve nunca.
    if (!IsWindow(hw) || GetAncestor(hw, GA_ROOT) != hw) { var g = Msg("gone"); g["id"] = id; Send(g); return; }
    Abierta a;
    if (!abiertas.TryGetValue(id, out a)) {
      a = new Abierta { H = hw };
      GetWindowThreadProcessId(hw, out a.Pid);
      a.Orig = new PLACEMENT { Size = Marshal.SizeOf(typeof(PLACEMENT)) };
      PLACEMENT moved;
      // Si el traslado automatico la habia pasado a la pantalla virtual, vuelve a la de antes.
      if (trasladadas.TryGetValue(id, out moved)) a.Orig = moved; else GetWindowPlacement(hw, ref a.Orig);
      abiertas[id] = a; orden.Add(id);
    }
    if (w <= 0 || h <= 0) { RECT f = Frame(hw); w = f.W; h = f.H; }
    Put(a, w, h);
    Focus(id);
    Layout(true);
    Log("abierta " + Title(hw) + " " + w + "x" + h);
  }

  static void Resize(long id, int w, int h) {
    Abierta a;
    if (!abiertas.TryGetValue(id, out a) || !IsWindow(a.H) || w <= 0 || h <= 0) return;
    MONITORINFOEX mi;
    if (!Lienzo(out mi)) return;
    RECT work = WorkRel(mi);
    w = Math.Max(160, Math.Min(w, work.W)); h = Math.Max(120, Math.Min(h, work.H));
    if (a.Hidden || !OnCanvas(a.H)) { Put(a, w, h); Layout(true); return; }
    // Crece o encoge en su sitio si cabe; si no, busca otro.
    RECT f = Frame(a.H);
    int x = f.L - mi.Monitor.L, y = f.T - mi.Monitor.T;
    var want = new RECT { L = x, T = y, R = x + w, B = y + h };
    bool fits = want.R <= work.R && want.B <= work.B;
    if (fits) foreach (var kv in abiertas) {
      if (kv.Key == id || kv.Value.Hidden) continue;
      RECT o = Frame(kv.Value.H);
      var rel = new RECT { L = o.L - mi.Monitor.L - Gap, T = o.T - mi.Monitor.T - Gap, R = o.R - mi.Monitor.L + Gap, B = o.B - mi.Monitor.T + Gap };
      if (OnRect(want, rel)) { fits = false; break; }
    }
    if (fits) { Size(a, mi, x, y, w, h); a.W = w; a.Hgt = h; } else Put(a, w, h);
    Layout(true);
  }

  static void Show(long id, bool visible) {
    Abierta a;
    if (!abiertas.TryGetValue(id, out a)) return;
    if (!visible) { a.Hidden = true; return; } // se queda en el lienzo mientras haya sitio
    if (!IsWindow(a.H)) return;
    if (a.Hidden && (!OnCanvas(a.H) || IsIconic(a.H))) Put(a, a.W, a.Hgt);
    a.Hidden = false;
    Layout(true);
  }

  static void Close(long id) {
    Abierta a;
    if (!abiertas.TryGetValue(id, out a)) return;
    Restore(a);
    abiertas.Remove(id); orden.Remove(id); anunciadas.Remove(id);
    Layout(true);
  }

  /// Vuelve a su sitio de antes. @keep: sigue abierta en el iPad (solo hace sitio).
  static void Restore(Abierta a, bool keep = false) {
    if (!IsWindow(a.H)) return;
    var p = a.Orig;
    MONITORINFOEX mi;
    // Una que antes estaba en la pantalla virtual (o sin sitio guardado) va al monitor principal.
    if (p.Normal.W <= 0 || (Lienzo(out mi) && OnRect(p.Normal, mi.Monitor))) {
      MONITORINFOEX pm;
      if (!Principal(out pm)) return;
      RECT f = Frame(a.H);
      int w = Math.Min(f.W, pm.Work.W), h = Math.Min(f.H, pm.Work.H);
      SetWindowPos(a.H, IntPtr.Zero, pm.Work.L + (pm.Work.W - w) / 2, pm.Work.T + (pm.Work.H - h) / 2, w, h, SWP_NOZORDER | SWP_NOACTIVATE);
    } else {
      p.Flags |= 4; // WPF_ASYNCWINDOWPLACEMENT
      if (p.Show == 2 || p.Show == 6 || p.Show == 7) p.Show = SW_SHOWNOACTIVATE; // no se minimiza al volver
      SetWindowPlacement(a.H, ref p);
    }
    if (keep) a.Hidden = true;
  }

  static void Focus(long id) {
    var h = (IntPtr)id;
    if (!IsWindow(h) || GetForegroundWindow() == h) return;
    uint me = GetCurrentThreadId(), pid, fg = GetWindowThreadProcessId(GetForegroundWindow(), out pid);
    bool att = fg != 0 && fg != me && AttachThreadInput(me, fg, true);
    try { BringWindowToTop(h); SetForegroundWindow(h); } finally { if (att) AttachThreadInput(me, fg, false); }
  }

  // ---- Lo que el iPad dibuja ----
  /// Las ventanas emergentes de una abierta (menus, listas, dialogos):
  /// visibles, del mismo proceso y no son otra abierta.
  static List<object> Popups(Abierta a, MONITORINFOEX mi, HashSet<IntPtr> claimed) {
    var list = new List<object>();
    EnumWindows((h, l) => {
      if (h == a.H || claimed.Contains(h) || abiertas.ContainsKey((long)h) || !IsWindowVisible(h) || Cloaked(h)) return true;
      uint pid; GetWindowThreadProcessId(h, out pid);
      IntPtr root = GetAncestor(h, GA_ROOTOWNER);
      // Del mismo proceso sin dueño solo cuentan los menus y listas sueltos
      // (WS_POPUP), nunca el escritorio ni la barra de tareas del Explorador.
      bool mine = root == a.H || (pid == a.Pid && !IsApp(h) && (GetWindowLong(h, GWL_STYLE) & WS_POPUP) != 0 && !Shell(h));
      if (!mine) return true;
      RECT f = Frame(h);
      if (f.W < 2 || f.H < 2 || !OnRect(f, mi.Monitor)) return true;
      // Algo del tamaño de toda la pantalla no es un menu de esta ventana,
      // ni las tiras invisibles que el Explorador deja en los bordes.
      if (root != a.H && ((f.W >= mi.Monitor.W && f.H >= mi.Monitor.H) || f.W < 8 || f.H < 8)) return true;
      claimed.Add(h);
      list.Add(new[] { f.L - mi.Monitor.L, f.T - mi.Monitor.T, f.W, f.H });
      return true;
    }, IntPtr.Zero);
    list.Reverse(); // de abajo arriba
    return list;
  }

  static void Later() { if (Activo && !layoutTimer.Enabled) layoutTimer.Start(); }

  /// Donde esta cada abierta en el lienzo y sus emergentes. Solo si cambio.
  static void Layout(bool force) {
    MONITORINFOEX mi;
    if (!Activo || !Lienzo(out mi)) return;
    var items = new List<object>();
    var gone = new List<long>();
    var claimed = new HashSet<IntPtr>();
    foreach (var id in orden) {
      var a = abiertas[id];
      if (!IsWindow(a.H)) { gone.Add(id); continue; }
      RECT f = Frame(a.H);
      var d = new Dictionary<string, object>();
      d["id"] = id;
      d["title"] = Title(a.H);
      d["rect"] = new[] { f.L - mi.Monitor.L, f.T - mi.Monitor.T, f.W, f.H };
      d["visible"] = !a.Hidden && !IsIconic(a.H) && OnRect(f, mi.Monitor) && IsWindowVisible(a.H);
      d["popups"] = Popups(a, mi, claimed);
      d["focused"] = GetForegroundWindow() == a.H;
      items.Add(d);
    }
    foreach (var id in gone) { abiertas.Remove(id); orden.Remove(id); anunciadas.Remove(id); var g = Msg("gone"); g["id"] = id; Send(g); }
    var m = Msg("layout");
    m["canvas"] = new[] { mi.Monitor.W, mi.Monitor.H };
    m["items"] = items;
    string s = json.Serialize(m);
    if (!force && s == ultimoLayout) return;
    ultimoLayout = s;
    Send(m);
  }

  static void OnWinEvent(IntPtr hook, uint ev, IntPtr h, int obj, int child, uint thread, uint time) {
    if (!Activo || obj != 0 || child != 0 || h == IntPtr.Zero) return;
    if (ev == 0x8002 || ev == 0x0003) Appeared(h); // mostrar, primer plano
    Later();
  }

  /// Una ventana nueva: si es de un programa abierto en el iPad o recien lanzado
  /// desde alli, el iPad la abre; si cayo en el lienzo sin ser de nadie, vuelve
  /// al monitor del PC para no tapar las abiertas.
  static void Appeared(IntPtr h) {
    var old = SetThreadDpiAwarenessContext(PerMonitorV2);
    try {
      if (!IsApp(h) || abiertas.ContainsKey((long)h) || anunciadas.Contains((long)h)) return;
      uint pid; GetWindowThreadProcessId(h, out pid);
      bool ours = DateTime.UtcNow < lanzadoHasta;
      foreach (var a in abiertas.Values) if (a.Pid == pid) ours = true;
      if (ours) {
        anunciadas.Add((long)h);
        if (DateTime.UtcNow < lanzadoHasta) lanzadoHasta = DateTime.MinValue;
        var m = Msg("appeared"); m["window"] = Info(h); Send(m);
        return;
      }
      MONITORINFOEX mi, pm;
      if (Lienzo(out mi) && OnRect(Frame(h), mi.Monitor) && Principal(out pm)) {
        RECT f = Frame(h);
        int w = Math.Min(f.W, pm.Work.W), hh = Math.Min(f.H, pm.Work.H);
        SetWindowPos(h, IntPtr.Zero, pm.Work.L + (pm.Work.W - w) / 2, pm.Work.T + (pm.Work.H - hh) / 2, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_ASYNC);
      }
    } finally { SetThreadDpiAwarenessContext(old); }
  }

  // ---- Con el traslado automatico de EnlacePC ----
  /// El traslado de "todas las ventanas a la pantalla virtual" (modo escritorio)
  /// anota de donde salio cada una, por si resulta ser el modo ventanas.
  public static void Anotar(IntPtr h) {
    var p = new PLACEMENT { Size = Marshal.SizeOf(typeof(PLACEMENT)) };
    if (GetWindowPlacement(h, ref p)) trasladadas[(long)h] = p;
  }

  /// En el modo ventanas, lo que el traslado movio vuelve a su monitor.
  static void Devolver() {
    if (trasladadas.Count == 0) return;
    int n = 0;
    foreach (var kv in trasladadas) {
      var h = (IntPtr)kv.Key;
      if (!IsWindow(h) || abiertas.ContainsKey(kv.Key)) continue;
      var p = kv.Value; p.Flags |= 4;
      if (p.Show == 2 || p.Show == 6 || p.Show == 7) p.Show = SW_SHOWNOACTIVATE;
      if (SetWindowPlacement(h, ref p)) n++;
    }
    Log(n + " ventanas devueltas a su monitor tras el traslado automatico");
  }

  /// Al terminar el modo escritorio ya no hace falta.
  public static void OlvidarTraslado() { trasladadas.Clear(); }

  /// La pantalla virtual mide lo que pide el modo ventanas: el traslado
  /// automatico no debe llevar nada a ella.
  public static bool EsLienzo() {
    if (Activo) return true;
    var old = SetThreadDpiAwarenessContext(PerMonitorV2);
    try { MONITORINFOEX mi; return Lienzo(out mi) && mi.Monitor.W == LienzoW && mi.Monitor.H == LienzoH; }
    finally { SetThreadDpiAwarenessContext(old); }
  }

  // ---- Prueba ----
  public static string Dump(bool icons) {
    var old = SetThreadDpiAwarenessContext(PerMonitorV2);
    try {
      var hs = new List<object>();
      EnumWindows((h, l) => { if (IsApp(h)) { var d = Info(h); if (!icons) d["icon"] = ((string)d["icon"]).Length + " bytes b64"; RECT f = Frame(h); d["frame"] = new[] { f.L, f.T, f.W, f.H }; hs.Add(d); } return true; }, IntPtr.Zero);
      MONITORINFOEX mi; bool c = Lienzo(out mi);
      var r = new Dictionary<string, object>(); r["lienzo"] = c ? (object)new[] { mi.Monitor.L, mi.Monitor.T, mi.Monitor.W, mi.Monitor.H } : null; r["ventanas"] = hs;
      return json.Serialize(r);
    } finally { SetThreadDpiAwarenessContext(old); }
  }
}

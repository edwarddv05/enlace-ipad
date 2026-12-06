// EnlacePC: lo que Enlace necesita en Windows, en un solo programa que se
// inicia con la sesion. Junta tres que iban por separado:
//  - Escala (antes EscalaPantalla.exe): Ctrl+Alt+Shift+F13/F14 cambian la escala
//    de Windows solo en la pantalla virtual de MoonlightWeb; recuerda la elegida
//    y ordena los iconos del escritorio.
//  - Latido (antes Latido60.exe): mientras hay pantalla virtual, un pixel casi
//    negro cambia 60 veces por segundo para que el video no baje de fps con el
//    escritorio quieto (el mouse iba a tirones al volver a moverlo).
//  - Ventanas (antes MoverVentanas.ps1): al aparecer la pantalla virtual, las
//    ventanas abiertas pasan a ella.
//  - Ventanas (EnlaceVentanas.cs): el modo en que cada ventana del PC es una
//    ventana del iPad.
// Compilar: windows\instalar.ps1 (csc de .NET Framework 4, C# 5).
// Uso: EnlacePC.exe | --estado | --listar | 150 (fija la escala)
using System; using System.Diagnostics; using System.Drawing; using System.Collections.Generic; using System.IO; using System.Runtime.InteropServices; using System.Threading; using System.Windows.Forms;

static class P {
  [StructLayout(LayoutKind.Sequential)] struct LUID { public uint Lo; public int Hi; }
  [StructLayout(LayoutKind.Sequential)] struct Hdr { public int type; public int size; public LUID id; public uint pid; }
  [StructLayout(LayoutKind.Sequential)] struct GetDpi { public Hdr h; public int min, cur, max; }
  [StructLayout(LayoutKind.Sequential)] struct SetDpi { public Hdr h; public int rel; }
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] struct Name { public Hdr h; public uint flags, tech; public ushort man, prod; public uint conn;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=64)] public string friendly; [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string path; }
  [StructLayout(LayoutKind.Sequential)] struct PathInfo { public LUID sLuid; public uint sId, sMode, sFlags; public LUID tLuid; public uint tId, tMode, tech, rot, scal, rn, rd, scan; public int avail; public uint tFlags; public uint flags; }
  [StructLayout(LayoutKind.Sequential, Size=64)] struct Mode { public uint a; }
  [DllImport("user32")] static extern int GetDisplayConfigBufferSizes(uint f, out uint p, out uint m);
  [DllImport("user32")] static extern int QueryDisplayConfig(uint f, ref uint p, [In,Out] PathInfo[] pa, ref uint m, [In,Out] Mode[] ma, IntPtr t);
  [DllImport("user32")] static extern int DisplayConfigGetDeviceInfo(ref GetDpi r);
  [DllImport("user32", CharSet=CharSet.Unicode)] static extern int DisplayConfigGetDeviceInfo(ref Name r);
  [DllImport("user32")] static extern int DisplayConfigSetDeviceInfo(ref SetDpi r);
  [DllImport("user32")] static extern bool RegisterHotKey(IntPtr h, int id, uint m, uint vk);
  [DllImport("user32")] static extern bool SetProcessDPIAware();
  static readonly int[] V = {100,125,150,175,200,225,250,300,350,400,450,500};
  static readonly string LogPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "enlace-pc.log");
  internal static void Log(string s) { try { if (File.Exists(LogPath) && new FileInfo(LogPath).Length > 100000) File.Delete(LogPath); File.AppendAllText(LogPath, DateTime.Now.ToString("s") + " " + s + "\r\n"); } catch {} Console.WriteLine(s); }
  static void Each(Action<PathInfo, Name, GetDpi> f) {
    uint n, m; if (GetDisplayConfigBufferSizes(2, out n, out m) != 0) return;
    var p = new PathInfo[n]; var mo = new Mode[m];
    if (QueryDisplayConfig(2, ref n, p, ref m, mo, IntPtr.Zero) != 0) return;
    for (int i = 0; i < n; i++) {
      var nm = new Name(); nm.h.type = 2; nm.h.size = Marshal.SizeOf(typeof(Name)); nm.h.id = p[i].tLuid; nm.h.pid = p[i].tId;
      if (DisplayConfigGetDeviceInfo(ref nm) != 0) continue;
      var g = new GetDpi(); g.h.type = -3; g.h.size = Marshal.SizeOf(typeof(GetDpi)); g.h.id = p[i].sLuid; g.h.pid = p[i].sId;
      if (DisplayConfigGetDeviceInfo(ref g) != 0) continue;
      f(p[i], nm, g);
    }
  }
  static string At(GetDpi g, int rel) { int k = rel - g.min; return k >= 0 && k < V.Length ? V[k] + "%" : "?"; }
  // Windows guarda una posicion de iconos por escala y a veces los deja en el otro monitor:
  // si la mayoria quedo fuera de la pantalla transmitida, los trae conservando su orden.
  [DllImport("user32")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
  [DllImport("user32", CharSet=CharSet.Unicode)] static extern IntPtr FindWindowEx(IntPtr p, IntPtr a, string c, string n);
  [DllImport("user32")] static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, IntPtr l, uint f, uint ms, out IntPtr r);
  [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
  [DllImport("user32")] static extern bool GetWindowRect(IntPtr h, out RC r);
  [DllImport("user32")] static extern int GetSystemMetrics(int i);
  [DllImport("user32")] static extern bool SystemParametersInfo(uint a, uint b, ref RC r, uint f);
  [DllImport("kernel32")] static extern IntPtr OpenProcess(uint a, bool i, uint p);
  [DllImport("kernel32")] static extern bool CloseHandle(IntPtr h);
  [DllImport("kernel32")] static extern IntPtr VirtualAllocEx(IntPtr p, IntPtr a, IntPtr s, uint t, uint f);
  [DllImport("kernel32")] static extern bool VirtualFreeEx(IntPtr p, IntPtr a, IntPtr s, uint t);
  [DllImport("kernel32")] static extern bool ReadProcessMemory(IntPtr p, IntPtr a, byte[] b, IntPtr n, out IntPtr r);
  [DllImport("kernel32")] static extern bool WriteProcessMemory(IntPtr p, IntPtr a, byte[] b, IntPtr n, out IntPtr r);
  [StructLayout(LayoutKind.Sequential)] struct RC { public int l, t, r, b; }
  static long Msg(IntPtr h, uint m, int w, IntPtr l) { IntPtr r; return SendMessageTimeout(h, m, (IntPtr)w, l, 2, 2000, out r) == IntPtr.Zero ? -1 : (long)r; }
  class Lv : IDisposable {
    public IntPtr h, proc, mem; public RC L; public int n; IntPtr old, io; byte[] b = new byte[8];
    public Lv() {
      old = SetThreadDpiAwarenessContext((IntPtr)(-4));
      IntPtr dv = FindWindowEx(FindWindowEx(IntPtr.Zero, IntPtr.Zero, "Progman", null), IntPtr.Zero, "SHELLDLL_DefView", null);
      for (IntPtr w = FindWindowEx(IntPtr.Zero, IntPtr.Zero, "WorkerW", null); dv == IntPtr.Zero && w != IntPtr.Zero; w = FindWindowEx(IntPtr.Zero, w, "WorkerW", null)) dv = FindWindowEx(w, IntPtr.Zero, "SHELLDLL_DefView", null);
      if (dv != IntPtr.Zero) h = FindWindowEx(dv, IntPtr.Zero, "SysListView32", null); if (h == IntPtr.Zero) return;
      GetWindowRect(h, out L); n = (int)Msg(h, 0x1004, 0, IntPtr.Zero); if (n > 2000) n = 0;
      uint pid; GetWindowThreadProcessId(h, out pid); proc = OpenProcess(0x38, false, pid); if (proc != IntPtr.Zero) mem = VirtualAllocEx(proc, IntPtr.Zero, (IntPtr)4096, 0x3000, 4);
    }
    public bool Ok { get { return mem != IntPtr.Zero && n > 0; } }
    public bool Single { get { return L.l == 0 && L.t == 0 && L.r == GetSystemMetrics(0) && L.b == GetSystemMetrics(1); } }
    public bool Get(int i, out int x, out int y) { x = y = 0; if (Msg(h, 0x1010, i, mem) != 1 || !ReadProcessMemory(proc, mem, b, (IntPtr)8, out io)) return false; x = BitConverter.ToInt32(b, 0); y = BitConverter.ToInt32(b, 4); return true; }
    public bool Put(int i, int x, int y) { Buffer.BlockCopy(BitConverter.GetBytes(x), 0, b, 0, 4); Buffer.BlockCopy(BitConverter.GetBytes(y), 0, b, 4, 4); if (!WriteProcessMemory(proc, mem, b, (IntPtr)8, out io)) return false; Msg(h, 0x1031, i, mem); return true; }
    public string Text(int i) {
      var t = new byte[88]; long p = (long)mem + 256; Buffer.BlockCopy(BitConverter.GetBytes(p), 0, t, 24, 8); Buffer.BlockCopy(BitConverter.GetBytes(260), 0, t, 32, 4);
      if (!WriteProcessMemory(proc, mem, t, (IntPtr)88, out io)) return null; long k = Msg(h, 0x1073, i, mem); if (k < 0 || k > 260) return null;
      var o = new byte[520]; return ReadProcessMemory(proc, (IntPtr)p, o, (IntPtr)520, out io) ? System.Text.Encoding.Unicode.GetString(o, 0, (int)k * 2) : null;
    }
    public void Dispose() { if (mem != IntPtr.Zero) VirtualFreeEx(proc, mem, IntPtr.Zero, 0x8000); if (proc != IntPtr.Zero) CloseHandle(proc); SetThreadDpiAwarenessContext(old); }
  }
  // El orden del PC con una sola pantalla: Explorer lo rehace a partir de lo que se mueve en la virtual.
  static readonly string PcPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "iconos_pc.txt");
  static string Key(Lv v) { return v.L.r + "x" + v.L.b + " " + (Msg(v.h, 0x1033, 0, IntPtr.Zero)); }
  static void SavePc() {
    try { using (var v = new Lv()) {
      if (!v.Ok || !v.Single) return; var o = new List<string>(); o.Add(Key(v));
      for (int i = 0; i < v.n; i++) { int x, y; string t = v.Text(i); if (t == null || !v.Get(i, out x, out y)) return; o.Add(x + "\t" + y + "\t" + t); }
      string s = string.Join("\n", o.ToArray()); if (Find().on) return;
      if (!File.Exists(PcPath) || File.ReadAllText(PcPath) != s) { File.WriteAllText(PcPath + ".tmp", s); File.Delete(PcPath); File.Move(PcPath + ".tmp", PcPath); }
    } } catch (Exception e) { Log("iconos: " + e.Message); }
  }
  static void RestorePc() {
    try { using (var v = new Lv()) {
      if (!v.Ok || !v.Single || !File.Exists(PcPath)) return; var f = File.ReadAllText(PcPath).Split('\n'); if (f[0] != Key(v)) { Log("iconos: el PC cambio de pantalla, no se restauran"); return; }
      var want = new Dictionary<string, Queue<string[]>>(); for (int i = 1; i < f.Length; i++) { var q = f[i].Split('\t'); if (!want.ContainsKey(q[2])) want[q[2]] = new Queue<string[]>(); want[q[2]].Enqueue(q); }
      int moved = 0;
      for (int i = 0; i < v.n; i++) { int x, y; string t = v.Text(i); if (t == null || !want.ContainsKey(t) || want[t].Count == 0 || !v.Get(i, out x, out y)) continue; var q = want[t].Dequeue(); int a = int.Parse(q[0]), b = int.Parse(q[1]); if (a != x || b != y) { v.Put(i, a, b); moved++; } }
      if (moved > 0) Log("iconos del PC: " + moved + " devueltos a su sitio");
    } } catch (Exception e) { Log("iconos: " + e.Message); }
  }
  static void Icons() {
    try { using (var l = new Lv()) {
      var v = Find(); if (!v.on || !l.Ok) return;
      int W = GetSystemMetrics(0), H = GetSystemMetrics(1), n = l.n; var work = new RC(); SystemParametersInfo(0x30, 0, ref work, 0); RC L = l.L;
      if (L.r - L.l <= W && L.b - L.t <= H) return; // una sola pantalla
      var pos = new List<int[]>(); int outside = 0;
      for (int i = 0; i < n; i++) { int x, y; if (!l.Get(i, out x, out y)) return; x += L.l; y += L.t; pos.Add(new[] { i, x, y }); if (x < 0 || y < 0 || x >= W || y >= H) outside++; }
      if (outside * 2 <= n) return;
      long sp = Msg(l.h, 0x1033, 0, IntPtr.Zero); int cw = (int)(sp & 0xffff), ch = (int)((sp >> 16) & 0xffff), dpi = 96 * v.Cur / 100, icon = dpi / 2;
      if (cw < icon || ch < icon) return;
      int cols = (work.r - work.l) / cw, rows = (work.b - work.t) / ch, total = cols * rows; if (total < n) { Log("iconos: no caben " + n + " en " + total); return; }
      int x0 = int.MaxValue, x1 = int.MinValue, y0 = int.MaxValue, y1 = int.MinValue;
      foreach (var q in pos) { x0 = Math.Min(x0, q[1]); x1 = Math.Max(x1, q[1]); y0 = Math.Min(y0, q[2]); y1 = Math.Max(y1, q[2]); }
      pos.Sort((p, q) => p[1] != q[1] ? p[1].CompareTo(q[1]) : p[2].CompareTo(q[2]));
      var cell = new int[n]; int last = -1;
      for (int i = 0; i < n; i++) {
        int c = (int)Math.Round((double)(pos[i][1] - x0) / Math.Max(1, x1 - x0) * (cols - 1)), r = (int)Math.Round((double)(pos[i][2] - y0) / Math.Max(1, y1 - y0) * (rows - 1));
        last = cell[i] = Math.Min(Math.Max(c * rows + r, last + 1), total - (n - i));
      }
      for (int i = 0; i < n; i++) {
        int x = work.l + cell[i] / rows * cw + (cw - icon) / 2 - L.l, y = work.t + cell[i] % rows * ch + 2 - L.t;
        if (!l.Put(pos[i][0], x, y)) return;
      }
      Log("iconos: " + outside + " de " + n + " estaban en otro monitor, traidos a una rejilla de " + cols + "x" + rows);
    } } catch (Exception e) { Log("iconos: " + e.Message); }
  }
  struct Vd { public bool on; public PathInfo p; public GetDpi g; public int Cur { get { return V[Math.Max(0, Math.Min(V.Length - 1, g.cur - g.min))]; } } public int Max { get { return V[Math.Max(0, Math.Min(V.Length - 1, g.max - g.min))]; } } }
  static Vd Find() { var v = new Vd(); Each((p, nm, g) => { if (nm.path.IndexOf("MTT1337", StringComparison.OrdinalIgnoreCase) >= 0) { v.on = true; v.p = p; v.g = g; } }); return v; }
  static readonly string SavePath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "escala.txt");
  static int Saved() { int k; try { if (int.TryParse(File.ReadAllText(SavePath).Trim(), out k) && Array.IndexOf(V, k) >= 0) return k; } catch {} return 150; }
  static void Save(int pct) { try { File.WriteAllText(SavePath, pct.ToString()); } catch {} }
  static int Apply(int pct) {
    var v = Find();
    if (!v.on) { Log("pedido " + pct + "%: la pantalla virtual no esta activa, no se cambia nada"); return 0; }
    int rel = Math.Max(v.g.min, Math.Min(v.g.max, Array.IndexOf(V, pct) + v.g.min));
    if (rel == v.g.cur) { Log("ya en " + At(v.g, rel)); return 1; }
    var s = new SetDpi(); s.h.type = -4; s.h.size = Marshal.SizeOf(typeof(SetDpi)); s.h.id = v.p.sLuid; s.h.pid = v.p.sId; s.rel = rel;
    int r = DisplayConfigSetDeviceInfo(ref s); var b = Find(); Log("escala " + At(v.g, v.g.cur) + " -> " + At(v.g, rel) + " rc=" + r + " queda " + (b.on ? b.Cur + "%" : "?"));
    return 1;
  }
  /// El modo ventanas: su escala en la pantalla virtual, sin guardarla como la del usuario.
  internal static void EscalaVentanas(int pct) { if (Find().Cur != pct) Apply(pct); }
  // Aviso con el porcentaje, sobre la pantalla principal (la transmitida). No toma el foco.
  class Osd : Form {
    readonly Label l = new Label(); readonly System.Windows.Forms.Timer t = new System.Windows.Forms.Timer();
    public Osd() { FormBorderStyle = FormBorderStyle.None; ShowInTaskbar = false; TopMost = true; StartPosition = FormStartPosition.Manual; BackColor = Color.FromArgb(32, 32, 32); Opacity = 0.92;
      l.Dock = DockStyle.Fill; l.ForeColor = Color.White; l.TextAlign = ContentAlignment.MiddleCenter; l.Font = new Font("Segoe UI", 22); Controls.Add(l); t.Interval = 1600; t.Tick += (o, e) => { t.Stop(); Hide(); }; }
    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams { get { var c = base.CreateParams; c.ExStyle |= 0x08000000 | 0x80 | 0x20; return c; } }
    public void Say(string s) { var b = Screen.PrimaryScreen.Bounds; Size = new Size(360, 90); Location = new Point(b.X + (b.Width - 360) / 2, b.Y + b.Height * 3 / 4); l.Text = s; if (!Visible) Show(); t.Stop(); t.Start(); }
  }
  class W : Form {
    readonly Osd osd = new Osd(); readonly NotifyIcon tray = new NotifyIcon(); readonly ContextMenuStrip menu = new ContextMenuStrip();
    readonly System.Windows.Forms.Timer poll = new System.Windows.Forms.Timer(), late = new System.Windows.Forms.Timer();
    readonly L.Pixel latido = new L.Pixel(); readonly System.Windows.Forms.Timer ventanas = new System.Windows.Forms.Timer();
    int vdTicks; bool moved; // ventanas: cuanto lleva la pantalla virtual y si ya se trasladaron
    int off; bool seen; int ticks, target, last, icons; // icons: segundos en que aun se revisan los iconos; ticks: cuanto lleva activa; last: escala vista; target: pedida y aun sin aplicar
    public W() {
      poll.Interval = 1000; poll.Tick += (o, e) => Poll(); poll.Start();
      ventanas.Interval = 900; ventanas.Tick += (o, e) => Ventanas(); ventanas.Start();
      late.Interval = 350; late.Tick += (o, e) => { late.Stop(); int k = target; target = 0; if (k > 0) Set(k); };
      menu.Items.Add("x"); menu.Opening += (o, e) => { Fill(); e.Cancel = false; };
      tray.Icon = MakeIcon(); tray.Text = "Enlace: pantalla del iPad"; tray.ContextMenuStrip = menu; tray.Visible = true;
      tray.MouseClick += (o, e) => { if (e.Button == MouseButtons.Left) typeof(NotifyIcon).GetMethod("ShowContextMenu", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic).Invoke(tray, null); };
      FormClosed += (o, e) => { tray.Visible = false; };
    }
    static Icon MakeIcon() { using (var b = new Bitmap(32, 32)) { using (var g = Graphics.FromImage(b)) { g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAlias; g.Clear(Color.FromArgb(0, 103, 192)); g.DrawString("A+", new Font("Segoe UI", 18, FontStyle.Bold, GraphicsUnit.Pixel), Brushes.White, 1, 4); } return Icon.FromHandle(b.GetHicon()); } }
    void Fill() {
      menu.Items.Clear(); var v = Find();
      if (!v.on) { menu.Items.Add("Sin transmisión en la pantalla virtual").Enabled = false; }
      else foreach (int k in V) { if (k > v.Max) break; int pct = k; var it = new ToolStripMenuItem(pct + " %"); it.Checked = pct == v.Cur; it.Click += (o, e) => Set(pct); menu.Items.Add(it); }
      menu.Items.Add(new ToolStripSeparator());
      menu.Items.Add(latido.Activo ? "Latido a 60 fps: activo" : "Latido a 60 fps: en espera").Enabled = false;
      menu.Items.Add("Ver el registro", null, (o, e) => { try { System.Diagnostics.Process.Start("notepad.exe", "\"" + LogPath + "\""); } catch {} });
      menu.Items.Add("Cerrar", null, (o, e) => { tray.Visible = false; Application.Exit(); });
    }
    void Set(int pct) { if (Apply(pct) > 0) { icons = 7; Save(pct); var v = Find(); last = v.on ? v.Cur : 0; osd.Say("Escala " + pct + " %"); } }
    void Poll() {
      var v = Find(); if (!v.on) { if (ticks > 0) off = 0; ticks = 0; last = 0; icons = 0; off++; if (off < 12) { if (seen && off >= 3 && off % 3 == 0) RestorePc(); } else if (off % 5 == 0) SavePc(); return; }
      seen = true; off = 0;
      global::Ventanas.Tick();
      if (global::Ventanas.Activo || global::Ventanas.EsLienzo()) { ticks = 5; last = 0; return; } // la escala la pone el modo ventanas
      ticks++; if (icons > 0 && --icons % 2 == 0) Icons(); // Explorer tarda en recolocarlos
      if (ticks == 2) { icons = 7; Log("pantalla virtual activa, " + v.Cur + "%"); Apply(Saved()); v = Find(); last = v.on ? v.Cur : 0; }
      else if (ticks > 4 && target == 0 && last > 0 && v.Cur != last) { icons = 7; last = v.Cur; Save(last); Log("cambio hecho en Windows, se guarda " + last + "%"); }
    }
    // Al aparecer la pantalla virtual, las ventanas abiertas pasan a ella; las
    // minimizadas, cuando se restauran (antes: MoverVentanas.ps1).
    void Ventanas() {
      try {
        if (!L.Present()) { vdTicks = 0; moved = false; global::Ventanas.OlvidarTraslado(); return; }
        if (++vdTicks < 2) return; // Windows tarda en colocarla
        if (global::Ventanas.EsLienzo()) return; // modo ventanas: solo las que abre el iPad
        string r = WindowTransfer.Transfer(false, moved);
        if (r != null) { moved = true; Log("ventanas: " + r); }
      } catch (Exception e) { Log("ventanas: " + e.Message); }
    }
    void Step(int d) {
      var v = Find(); Log("atajo " + (d > 0 ? "mas" : "menos")); if (!v.on) { osd.Say("Sin pantalla virtual"); return; }
      int i = Array.IndexOf(V, target > 0 ? target : v.Cur) + d; i = Math.Max(0, Math.Min(Array.IndexOf(V, v.Max), i));
      target = V[i]; osd.Say("Escala " + target + " %"); late.Stop(); late.Start();
    }
    protected override void SetVisibleCore(bool v) { if (!IsHandleCreated) CreateHandle(); base.SetVisibleCore(false); }
    protected override void WndProc(ref Message m) { if (m.Msg == 0x312) Step(m.WParam.ToInt32() == 2 ? 1 : -1); base.WndProc(ref m); }
  }
  [STAThread] static int Main(string[] a) {
    SetProcessDPIAware();
    if (a.Length > 0 && a[0] == "--listar") { Each((p, nm, g) => Console.WriteLine(nm.friendly + " | " + nm.path + " | actual " + At(g, g.cur) + " recomendada " + At(g, 0) + " max " + At(g, g.max))); return 0; }
    if (a.Length > 0 && a[0] == "--ventanas") { Console.WriteLine(global::Ventanas.Dump(a.Length > 1 && a[1] == "iconos")); return 0; }
    if (a.Length > 0 && a[0] == "--servidor") { var f = new Form(); var fh = f.Handle; global::Ventanas.Start(f); Application.Run(); return 0; } // solo la tuberia, para probarla
    if (a.Length > 0 && a[0] == "--estado") { Console.WriteLine(L.Present() ? "pantalla virtual activa" : "sin pantalla virtual"); return 0; }
    int pct; if (a.Length > 0 && int.TryParse(a[0], out pct) && Array.IndexOf(V, pct) >= 0) return Apply(pct) > 0 ? 0 : 2;
    bool first; using (new Mutex(true, "PantallaEnlace.EnlacePC", out first)) {
      if (!first) return 3;
      var w = new W(); var h = w.Handle; int ok = 0;
      global::Ventanas.Start(w);
      for (int i = 0; i < 2; i++) if (RegisterHotKey(h, i + 1, 0x4007, (uint)(0x7C + i))) ok++;
      Log("EnlacePC: atajos de escala " + ok + "/2, escala guardada " + Saved() + "%, latido y traslado de ventanas en espera");
      Application.Run(w);
    }
    return 0;
  }
}

static class L {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct DD {
    public int cb; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string name; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string str;
    public int flags; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string id; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string key; }
  [DllImport("user32", CharSet = CharSet.Unicode)] static extern bool EnumDisplayDevices(string dev, int i, ref DD d, int f);
  [DllImport("dwmapi")] static extern int DwmFlush();
  static void Log(string s) { P.Log("latido: " + s); }

  /// La pantalla virtual (monitor MTT1337), o null.
  static Screen Virtual() {
    foreach (var s in Screen.AllScreens) {
      var d = new DD(); d.cb = Marshal.SizeOf(typeof(DD));
      for (int i = 0; EnumDisplayDevices(s.DeviceName, i, ref d, 0); i++)
        if ((d.id ?? "").IndexOf("MTT1337", StringComparison.OrdinalIgnoreCase) >= 0) return s;
    }
    return null;
  }

  internal static bool Present() { return Virtual() != null; }

  internal class Pixel : Form {
    public bool Activo { get { return beating; } }
    volatile bool beating; Thread beat; bool flip; long flips;
    readonly System.Windows.Forms.Timer poll = new System.Windows.Forms.Timer();
    public Pixel() {
      FormBorderStyle = FormBorderStyle.None; ShowInTaskbar = false; TopMost = true; StartPosition = FormStartPosition.Manual;
      Size = new Size(1, 1); MinimumSize = new Size(1, 1); BackColor = Color.FromArgb(0, 0, 0);
      poll.Interval = 1000; poll.Tick += (o, e) => Check(); poll.Start();
    }
    protected override bool ShowWithoutActivation { get { return true; } }
    // Sin foco, sin clics (transparente al raton), fuera de Alt+Tab.
    protected override CreateParams CreateParams { get { var c = base.CreateParams; c.ExStyle |= 0x08000000 | 0x80 | 0x20 | 0x80000; return c; } }
    protected override void OnHandleCreated(EventArgs e) { base.OnHandleCreated(e); Opacity = 0.99; } // una ventana en capas sin opacidad no se dibuja
    void Check() {
      var v = Virtual();
      if (v == null) { if (beating) Stop(); return; }
      var b = v.Bounds; var at = new Point(b.Right - 1, b.Top);
      if (Location != at) Location = at;
      if (!beating) Start(v);
      else TopMost = true; // la barra de tareas tambien es TopMost: se reafirma
    }
    void Start(Screen v) {
      beating = true; flips = 0; if (!Visible) Show();
      Log("pantalla virtual " + v.Bounds.Width + "x" + v.Bounds.Height + ": latido a 60 fps");
      beat = new Thread(() => {
        var sw = Stopwatch.StartNew(); long last = -100;
        while (beating) {
          DwmFlush(); // espera la siguiente composicion
          long now = sw.ElapsedMilliseconds;
          if (now - last < 15) continue; // a 120 Hz, uno de cada dos: 60 por segundo
          last = now;
          try { BeginInvoke((Action)Flip); } catch { return; }
        }
      }) { IsBackground = true, Priority = ThreadPriority.AboveNormal };
      beat.Start();
    }
    void Flip() { flip = !flip; flips++; BackColor = flip ? Color.FromArgb(1, 1, 1) : Color.FromArgb(0, 0, 0); }
    void Stop() { beating = false; Hide(); Log("sin pantalla virtual: latido parado (" + flips + " cambios)"); }
    protected override void SetVisibleCore(bool v) { if (!IsHandleCreated) CreateHandle(); base.SetVisibleCore(v && beating); }
  }

}

public static class WindowTransfer {
    private const int ExtendedStyle = -20;
    private const int ToolWindow = 0x0080;
    private const int AppWindow = 0x40000;
    private const uint GetOwner = 4;
    private const int Cloaked = 14;
    private const uint MoveFlags = 0x4214; // Async, keep owner and window order, no activation.
    private static readonly Dictionary<IntPtr, uint> PendingRestore = new Dictionary<IntPtr, uint>();

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect {
        public int Left, Top, Right, Bottom;
        public int Width { get { return Right - Left; } }
        public int Height { get { return Bottom - Top; } }

        public Rect Offset(int x, int y) {
            return new Rect { Left = Left + x, Top = Top + y, Right = Right + x, Bottom = Bottom + y };
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Point { public int X, Y; }

    [StructLayout(LayoutKind.Sequential)]
    private struct Placement {
        public int Size, Flags, Show;
        public Point Min, Max;
        public Rect Normal;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct MonitorInfo {
        public int Size;
        public Rect Monitor, Work;
        public int Flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Device;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct DisplayDevice {
        public int Size;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Description;
        public int Flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Id;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Key;
    }

    private delegate bool WindowCallback(IntPtr window, IntPtr data);
    private delegate bool MonitorCallback(IntPtr monitor, IntPtr dc, IntPtr rect, IntPtr data);

    [DllImport("user32.dll")] private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] private static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr rect, MonitorCallback callback, IntPtr data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool EnumDisplayDevices(string name, int index, ref DisplayDevice device, int flags);
    [DllImport("user32.dll")] private static extern bool EnumWindows(WindowCallback callback, IntPtr data);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] private static extern bool IsZoomed(IntPtr window);
    [DllImport("user32.dll")] private static extern IntPtr GetShellWindow();
    [DllImport("user32.dll")] private static extern IntPtr GetWindow(IntPtr window, uint relationship);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowTextLength(IntPtr window);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] private static extern int GetWindowLong(IntPtr window, int index);
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromWindow(IntPtr window, int flags);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] private static extern bool GetWindowPlacement(IntPtr window, ref Placement placement);
    [DllImport("user32.dll")] private static extern bool SetWindowPlacement(IntPtr window, ref Placement placement);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr window, int attribute, out int value, int size);

    private static MonitorInfo ReadMonitor(IntPtr handle) {
        var info = new MonitorInfo { Size = Marshal.SizeOf(typeof(MonitorInfo)) };
        return GetMonitorInfo(handle, ref info) ? info : default(MonitorInfo);
    }

    private static bool IsMoonlightDisplay(string deviceName) {
        for (int index = 0; ; index++) {
            var device = new DisplayDevice { Size = Marshal.SizeOf(typeof(DisplayDevice)) };
            if (!EnumDisplayDevices(deviceName, index, ref device, 1)) return false;
            if ((device.Flags & 1) != 0 && device.Id.IndexOf("DISPLAY#MTT1337#", StringComparison.OrdinalIgnoreCase) >= 0) return true;
        }
    }

    private static bool IsApp(IntPtr window, IntPtr shell) {
        if (window == shell || !IsWindowVisible(window) || GetWindowTextLength(window) == 0) return false;
        int style = GetWindowLong(window, ExtendedStyle);
        if ((style & ToolWindow) != 0) return false;
        if ((style & AppWindow) == 0 && GetWindow(window, GetOwner) != IntPtr.Zero) return false;
        int cloaked;
        return DwmGetWindowAttribute(window, Cloaked, out cloaked, sizeof(int)) != 0 || cloaked == 0;
    }

    private static Rect Reposition(Rect window, Rect from, Rect to) {
        int width = Math.Min(window.Width, to.Width);
        int height = Math.Min(window.Height, to.Height);
        double rx = (double)(window.Left - from.Left) / Math.Max(1, from.Width - window.Width);
        double ry = (double)(window.Top - from.Top) / Math.Max(1, from.Height - window.Height);
        int left = to.Left + (int)Math.Round(Math.Max(0, Math.Min(1, rx)) * (to.Width - width));
        int top = to.Top + (int)Math.Round(Math.Max(0, Math.Min(1, ry)) * (to.Height - height));
        return new Rect { Left = left, Top = top, Right = left + width, Bottom = top + height };
    }

    private static bool MoveApp(IntPtr window, MonitorInfo from, MonitorInfo to) {
        if (!IsZoomed(window)) {
            Rect bounds;
            if (!GetWindowRect(window, out bounds) || bounds.Width <= 0 || bounds.Height <= 0) return false;
            Rect next = Reposition(bounds, from.Work, to.Work);
            return SetWindowPos(window, IntPtr.Zero, next.Left, next.Top, next.Width, next.Height, MoveFlags);
        }

        var placement = new Placement { Size = Marshal.SizeOf(typeof(Placement)) };
        if (!GetWindowPlacement(window, ref placement)) return false;
        Rect normal = placement.Normal.Offset(from.Work.Left - from.Monitor.Left, from.Work.Top - from.Monitor.Top);
        if (normal.Width <= 0 || normal.Height <= 0) return false;
        placement.Normal = Reposition(normal, from.Work, to.Work)
            .Offset(to.Monitor.Left - to.Work.Left, to.Monitor.Top - to.Work.Top);
        placement.Flags |= 4; // WPF_ASYNCWINDOWPLACEMENT
        Rect maximized;
        if (!GetWindowRect(window, out maximized) || !SetWindowPlacement(window, ref placement)) return false;

        // Update the visible bounds as well as the restore position.
        int left = to.Work.Left + maximized.Left - from.Work.Left;
        int top = to.Work.Top + maximized.Top - from.Work.Top;
        int right = to.Work.Right + maximized.Right - from.Work.Right;
        int bottom = to.Work.Bottom + maximized.Bottom - from.Work.Bottom;
        return SetWindowPos(window, IntPtr.Zero, left, top, right - left, bottom - top, MoveFlags);
    }

    public static string Transfer(bool preview, bool checkRestored = false) {
        if (checkRestored && PendingRestore.Count == 0) return null;
        IntPtr previousDpi = SetThreadDpiAwarenessContext(new IntPtr(-4));
        try {
            var monitors = new Dictionary<IntPtr, MonitorInfo>();
            IntPtr target = IntPtr.Zero;
            EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, delegate(IntPtr handle, IntPtr dc, IntPtr rect, IntPtr data) {
                MonitorInfo info = ReadMonitor(handle);
                if (info.Device == null) return true;
                monitors.Add(handle, info);
                if (IsMoonlightDisplay(info.Device)) target = handle;
                return true;
            }, IntPtr.Zero);
            if (target == IntPtr.Zero) return null;

            MonitorInfo destination = monitors[target];
            var candidates = new List<IntPtr>();
            IntPtr shell = GetShellWindow();
            if (checkRestored) {
                foreach (IntPtr window in new List<IntPtr>(PendingRestore.Keys)) {
                    uint process;
                    if (GetWindowThreadProcessId(window, out process) == 0 || process != PendingRestore[window]) {
                        PendingRestore.Remove(window);
                    } else if (!IsIconic(window)) {
                        PendingRestore.Remove(window);
                        if (IsApp(window, shell) && MonitorFromWindow(window, 2) != target) candidates.Add(window);
                    }
                }
                if (candidates.Count == 0) return null;
            } else {
                if (!preview) PendingRestore.Clear();
                EnumWindows(delegate(IntPtr window, IntPtr data) {
                    if (!IsApp(window, shell)) return true;
                    if (IsIconic(window)) {
                        uint process;
                        if (!preview && GetWindowThreadProcessId(window, out process) != 0) PendingRestore[window] = process;
                    } else if (MonitorFromWindow(window, 2) != target) {
                        candidates.Add(window);
                    }
                    return true;
                }, IntPtr.Zero);
            }

            int moved = 0;
            if (!preview) {
                candidates.Reverse();
                foreach (IntPtr window in candidates) {
                    MonitorInfo source;
                    IntPtr origin = MonitorFromWindow(window, 2);
                    if (origin != target && monitors.TryGetValue(origin, out source)) {
                        global::Ventanas.Anotar(window);
                        if (MoveApp(window, source, destination)) moved++;
                    }
                }
            }
            return String.Format("Pantalla {0} ({1}x{2}): {3} ventanas detectadas, {4} traslados solicitados, {5} minimizadas en espera.",
                destination.Device, destination.Monitor.Width, destination.Monitor.Height, candidates.Count, moved, PendingRestore.Count);
        } finally {
            if (previousDpi != IntPtr.Zero) SetThreadDpiAwarenessContext(previousDpi);
        }
    }
}

// System Helper: keeps a llama-server running on this PC so the phone app (Settings › Computer) can chat through it.
// Tray-only, starts quietly at sign-in. Everything lives in %LOCALAPPDATA%\SystemHelper.
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32;

namespace SystemHelper
{
    static class Program
    {
        [STAThread]
        static void Main(string[] args)
        {
            var show = new EventWaitHandle(false, EventResetMode.AutoReset, "SystemHelper.Show");
            using (new Mutex(true, "SystemHelper.SingleInstance", out bool first))
            {
                if (!first) { show.Set(); return; } // already running: just open its window
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new Helper(args.Contains("--background"), show));
            }
        }
    }

    class ModelInfo
    {
        public string Title, File, Url, Template;
        public ModelInfo(string title, string file, string url, string template) { Title = title; File = file; Url = url; Template = template; }
        public override string ToString() => Title;
    }

    class Config
    {
        public string Model = "";
        public string Key = "";
        public int Port = 8765;
        public int Context = 16384;
        public bool AutoStart = true;
        public bool Firewall;

        static string FilePath => Path.Combine(Helper.Home, "config.txt");

        public static Config Load()
        {
            var c = new Config();
            if (!File.Exists(FilePath)) return c;
            foreach (var line in File.ReadAllLines(FilePath))
            {
                int i = line.IndexOf('=');
                if (i < 0) continue;
                string k = line.Substring(0, i), v = line.Substring(i + 1);
                switch (k)
                {
                    case "model": c.Model = v; break;
                    case "key": c.Key = v; break;
                    case "port": int.TryParse(v, out c.Port); break;
                    case "context": int.TryParse(v, out c.Context); break;
                    case "autostart": c.AutoStart = v == "1"; break;
                    case "firewall": c.Firewall = v == "1"; break;
                }
            }
            if (c.Port <= 0) c.Port = 8765;
            if (c.Context < 2048) c.Context = 16384;
            return c;
        }

        public void Save() => File.WriteAllLines(FilePath, new[] {
            "model=" + Model, "key=" + Key, "port=" + Port, "context=" + Context, "autostart=" + (AutoStart ? "1" : "0"), "firewall=" + (Firewall ? "1" : "0") });
    }

    class Helper : ApplicationContext
    {
        public static readonly string Home = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "SystemHelper");
        static readonly string ServerDir = Path.Combine(Home, "engine");
        static readonly string ModelsDir = Path.Combine(Home, "models");
        public static string LogPath => Path.Combine(Home, "log.txt");
        static readonly object logLock = new object();

        public static void Log(string line)
        {
            lock (logLock)
                try { File.AppendAllText(LogPath, $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}] {line}\r\n"); } catch { }
        }

        /// .NET hides the useful part ("could not resolve host", "SSL", "403") in inner exceptions.
        static string Describe(Exception ex)
        {
            var parts = new System.Collections.Generic.List<string>();
            for (var e = ex; e != null; e = e.InnerException)
                if (!parts.Contains(e.Message)) parts.Add(e.Message);
            return string.Join(" → ", parts);
        }
        const string EngineExe = "SystemHelperService.exe";

        // Same models as the phone's list, at the bigger Q4_K_M size a PC can afford.
        public static readonly ModelInfo[] Catalog = {
            new ModelInfo("Lyra v4 12B Abliterated", "MN-12B-Lyra-v4-Heretic.i1-Q4_K_M.gguf",
                "https://huggingface.co/mradermacher/MN-12B-Lyra-v4-Heretic-i1-GGUF/resolve/main/MN-12B-Lyra-v4-Heretic.i1-Q4_K_M.gguf", "chatml"),
            new ModelInfo("Violet Lotus 12B Abliterated", "MN-Violet-Lotus-12B-Heretic.i1-Q4_K_M.gguf",
                "https://huggingface.co/mradermacher/MN-Violet-Lotus-12B-Heretic-i1-GGUF/resolve/main/MN-Violet-Lotus-12B-Heretic.i1-Q4_K_M.gguf", "chatml"),
            new ModelInfo("Mag-Mell 12B Uncensored", "MN-12B-Mag-Mell-R1-Uncensored.i1-Q4_K_M.gguf",
                "https://huggingface.co/mradermacher/MN-12B-Mag-Mell-R1-Uncensored-i1-GGUF/resolve/main/MN-12B-Mag-Mell-R1-Uncensored.i1-Q4_K_M.gguf", "chatml"),
            new ModelInfo("Lumimaid v0.2 8B", "Lumimaid-v0.2-8B-Q4_K_M-imat.gguf",
                "https://huggingface.co/Lewdiculous/Lumimaid-v0.2-8B-GGUF-IQ-Imatrix/resolve/main/Lumimaid-v0.2-8B-Q4_K_M-imat.gguf", "llama3"),
            new ModelInfo("Stheno v3.2 8B Abliterated", "L3-8B-Stheno-v3.2-abliterated.Q4_K_M.gguf",
                "https://huggingface.co/mradermacher/L3-8B-Stheno-v3.2-abliterated-GGUF/resolve/main/L3-8B-Stheno-v3.2-abliterated.Q4_K_M.gguf", "llama3"),
        };

        public readonly Config Cfg;
        public event Action StatusChanged;
        public string Status { get; private set; } = "Idle";

        readonly NotifyIcon tray;
        readonly ToolStripMenuItem statusItem;
        readonly MainForm form;
        readonly SynchronizationContext ui;
        readonly HttpClient http = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        readonly HttpClient probe = new HttpClient { Timeout = TimeSpan.FromSeconds(3) };
        volatile string modelTitle = "";
        volatile bool ready;
        /// The phone may fetch the key only while this window is open (someone is at the PC).
        public volatile bool PairingOpen;
        bool toldAboutTray, askedFirewall;
        Process server;
        CancellationTokenSource work;
        int restarts;
        bool quitting;

        public Helper(bool background, EventWaitHandle show)
        {
            Directory.CreateDirectory(Home);
            Directory.CreateDirectory(ModelsDir);
            try { if (File.Exists(LogPath) && new FileInfo(LogPath).Length > 5_000_000) File.Delete(LogPath); } catch { }
            Log("System Helper started");
            Cfg = Config.Load();
            if (Cfg.Key == "") { Cfg.Key = NewKey(); Cfg.Save(); }
            InstallSelf();

            form = new MainForm(this); // creating a control sets up the UI thread's context
            ui = SynchronizationContext.Current ?? new WindowsFormsSynchronizationContext();

            statusItem = new ToolStripMenuItem(Status) { Enabled = false };
            var menu = new ContextMenuStrip();
            menu.Items.Add(statusItem);
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("Open", null, (s, e) => ShowWindow());
            menu.Items.Add("Restart", null, async (s, e) => await StartAsync());
            menu.Items.Add("Quit", null, (s, e) => Quit());
            tray = new NotifyIcon { Icon = SystemIcons.Application, Text = "System Helper", Visible = true, ContextMenuStrip = menu };
            tray.DoubleClick += (s, e) => ShowWindow();

            new Thread(() => { while (true) { show.WaitOne(); ui.Post(_ => ShowWindow(), null); } }) { IsBackground = true }.Start();

            StartFinder();
            if (!background || Cfg.Model == "") ShowWindow();
            if (Cfg.Model != "") _ = StartAsync();
        }

        public void ShowWindow()
        {
            if (!Cfg.Firewall && !askedFirewall) { askedFirewall = true; AllowThroughFirewall(); }
            form.Show();
            form.WindowState = FormWindowState.Normal;
            form.Activate();
        }

        void SetStatus(string s)
        {
            ui.Post(_ =>
            {
                Status = s;
                statusItem.Text = s.Length > 60 ? s.Substring(0, 60) + "…" : s;
                StatusChanged?.Invoke();
            }, null);
        }

        // MARK: Install and sign-in start

        void InstallSelf()
        {
            string target = Path.Combine(Home, "SystemHelper.exe");
            string self = Application.ExecutablePath;
            if (!string.Equals(Path.GetFullPath(self), Path.GetFullPath(target), StringComparison.OrdinalIgnoreCase))
            {
                try { File.Copy(self, target, true); } catch { target = self; }
            }
            SetAutoStart(Cfg.AutoStart, target);
        }

        public void SetAutoStart(bool on, string exe = null)
        {
            exe = exe ?? Path.Combine(Home, "SystemHelper.exe");
            using (var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run", true))
            {
                if (k == null) return;
                if (on) k.SetValue("SystemHelper", "\"" + exe + "\" --background");
                else k.DeleteValue("SystemHelper", false);
            }
            if (Cfg.AutoStart != on) { Cfg.AutoStart = on; Cfg.Save(); }
        }

        // MARK: Engine

        /// (Re)starts the engine with the chosen model, downloading what's missing first.
        public async Task StartAsync()
        {
            StopServer();
            work?.Cancel();
            var cts = work = new CancellationTokenSource();
            try
            {
                string exe = await EnsureEngine(cts.Token);
                string model = await EnsureModel(cts.Token);
                if (cts.IsCancellationRequested) return;
                Launch(exe, model);
            }
            catch (OperationCanceledException) { }
            catch (Exception ex) { Log("Problem: " + ex); SetStatus("Problem: " + Describe(ex)); }
        }

        async Task<string> EnsureEngine(CancellationToken ct)
        {
            string found = Directory.Exists(ServerDir)
                ? Directory.GetFiles(ServerDir, EngineExe, SearchOption.AllDirectories).FirstOrDefault() : null;
            if (found != null) return found;

            string zip = Path.Combine(Home, "engine.zip");
            Exception last = null;
            foreach (var url in EngineUrls)
            {
                try { await Download(url, zip, "Getting the engine", ct); last = null; break; }
                catch (OperationCanceledException) { throw; }
                catch (Exception ex) { last = ex; Log($"Engine download from {url} failed: {ex}"); }
            }
            if (last != null) throw new Exception("couldn't download the engine: " + Describe(last), last);
            if (Directory.Exists(ServerDir)) Directory.Delete(ServerDir, true);
            ZipFile.ExtractToDirectory(zip, ServerDir);
            File.Delete(zip);
            string server = Directory.GetFiles(ServerDir, "llama-server.exe", SearchOption.AllDirectories).FirstOrDefault()
                ?? throw new Exception("the engine download was incomplete.");
            string renamed = Path.Combine(Path.GetDirectoryName(server), EngineExe);
            File.Move(server, renamed);
            return renamed;
        }

        // The engine tested with this app ships next to it; the same build straight from llama.cpp is the backup.
        static readonly string[] EngineUrls = {
            "https://github.com/freesh11/GG_ai/releases/download/desktop/engine.zip",
            "https://github.com/ggml-org/llama.cpp/releases/download/b12774/llama-b12774-bin-win-vulkan-x64.zip",
        };

        async Task<string> EnsureModel(CancellationToken ct)
        {
            if (Cfg.Model == "") throw new Exception("choose a model.");
            string path = Path.IsPathRooted(Cfg.Model) ? Cfg.Model : Path.Combine(ModelsDir, Cfg.Model);
            if (File.Exists(path)) return path;
            var info = Catalog.FirstOrDefault(m => m.File == Cfg.Model) ?? throw new Exception("the model file is missing. Choose it again.");
            await Download(info.Url, path, "Downloading " + info.Title, ct);
            return path;
        }

        /// Downloads to a .part file and picks up where it left off if interrupted (models are several GB).
        async Task Download(string url, string dest, string label, CancellationToken ct)
        {
            string part = dest + ".part";
            long have = File.Exists(part) ? new FileInfo(part).Length : 0;
            var req = new HttpRequestMessage(HttpMethod.Get, url);
            req.Headers.UserAgent.ParseAdd("SystemHelper");
            if (have > 0) req.Headers.Range = new RangeHeaderValue(have, null);
            using (var r = await http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct))
            {
                if (r.StatusCode != HttpStatusCode.RequestedRangeNotSatisfiable) // 416 = the .part is already complete
                {
                    r.EnsureSuccessStatusCode();
                    if (r.StatusCode != HttpStatusCode.PartialContent) have = 0;
                    long total = (r.Content.Headers.ContentLength ?? 0) + have;
                    using (var src = await r.Content.ReadAsStreamAsync())
                    using (var dst = new FileStream(part, have > 0 ? FileMode.Append : FileMode.Create, FileAccess.Write))
                    {
                        var buf = new byte[1 << 20];
                        long done = have;
                        var last = DateTime.MinValue;
                        int n;
                        while ((n = await src.ReadAsync(buf, 0, buf.Length, ct)) > 0)
                        {
                            await dst.WriteAsync(buf, 0, n, ct);
                            done += n;
                            if ((DateTime.Now - last).TotalMilliseconds > 500)
                            {
                                last = DateTime.Now;
                                SetStatus(total > 0
                                    ? $"{label}… {done * 100 / total}% ({done / 1e9:0.0} of {total / 1e9:0.0} GB)"
                                    : $"{label}… {done / 1e9:0.0} GB");
                            }
                        }
                    }
                }
            }
            if (File.Exists(dest)) File.Delete(dest);
            File.Move(part, dest);
        }

        void Launch(string exe, string model)
        {
            KillStrays();
            var info = Catalog.FirstOrDefault(m => m.File == Path.GetFileName(model));
            string args = $"-m \"{model}\" --host 0.0.0.0 --port {Cfg.Port} --api-key {Cfg.Key} -c {Cfg.Context} -np 1 --no-webui";
            if (info?.Template != null) args += " --chat-template " + info.Template;
            var p = new Process
            {
                StartInfo = new ProcessStartInfo(exe, args)
                {
                    UseShellExecute = false, CreateNoWindow = true,
                    RedirectStandardOutput = true, RedirectStandardError = true,
                    WorkingDirectory = Path.GetDirectoryName(exe),
                },
                EnableRaisingEvents = true,
            };
            Log("Starting engine: " + model);
            DataReceivedEventHandler write = (s, e) => { if (e.Data != null) Log(e.Data); };
            p.OutputDataReceived += write;
            p.ErrorDataReceived += write;
            p.Exited += (s, e) => ui.Post(_ => OnExit(p), null);
            p.Start();
            p.BeginOutputReadLine();
            p.BeginErrorReadLine();
            server = p;
            string title = info?.Title ?? Path.GetFileNameWithoutExtension(model);
            modelTitle = title;
            ready = false;
            SetStatus("Starting " + title + "…");
            _ = WaitReady(p, title);
        }

        async Task WaitReady(Process p, string title)
        {
            for (int i = 0; i < 900 && server == p && !p.HasExited; i++)
            {
                try
                {
                    var r = await probe.GetAsync($"http://127.0.0.1:{Cfg.Port}/health");
                    if (r.IsSuccessStatusCode) { restarts = 0; ready = true; SetStatus("Running · " + title); return; }
                }
                catch { }
                await Task.Delay(1000);
            }
        }

        async void OnExit(Process p)
        {
            if (quitting || p != server) return; // stopped on purpose
            server = null;
            if (++restarts > 3) { SetStatus("The engine keeps stopping. Open the log to see why."); return; }
            SetStatus("The engine stopped. Restarting…");
            await Task.Delay(5000);
            if (server == null && !quitting) await StartAsync();
        }

        void StopServer()
        {
            var p = server;
            server = null;
            if (p == null) return;
            try { if (!p.HasExited) { p.Kill(); p.WaitForExit(5000); } } catch { }
        }

        /// An engine left over from a crash would hold the port.
        static void KillStrays()
        {
            foreach (var p in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(EngineExe)))
                try { p.Kill(); p.WaitForExit(5000); } catch { }
        }

        public void Quit()
        {
            quitting = true;
            work?.Cancel();
            StopServer();
            tray.Visible = false;
            form.Close();
            ExitThread();
        }

        public bool Quitting => quitting;

        public void WindowHidden()
        {
            if (toldAboutTray || quitting) return;
            toldAboutTray = true;
            tray.ShowBalloonTip(4000, "System Helper is still running",
                "Your phone can keep using this PC. Open it again from the tray icon (^ by the clock).", ToolTipIcon.Info);
        }

        // MARK: Phone finder

        public const int FinderPort = 8766;

        /// Answers the phone's Wi-Fi search: /hello says who we are, /pair hands over the key while the window is open.
        void StartFinder()
        {
            var listener = new TcpListener(IPAddress.Any, FinderPort);
            try { listener.Start(); }
            catch (Exception ex) { Log("Phone finder couldn't start: " + ex.Message); SetStatus("Phone finder couldn't start: " + ex.Message); return; }
            Task.Run(async () =>
            {
                while (true)
                {
                    TcpClient client;
                    try { client = await listener.AcceptTcpClientAsync(); } catch { return; }
                    _ = Task.Run(() => Answer(client));
                }
            });
        }

        void Answer(TcpClient client)
        {
            try
            {
                using (client)
                {
                    client.ReceiveTimeout = 3000;
                    client.SendTimeout = 3000;
                    var stream = client.GetStream();
                    var reader = new StreamReader(stream, Encoding.ASCII);
                    string request = reader.ReadLine() ?? "";
                    string header;
                    while (!string.IsNullOrEmpty(header = reader.ReadLine())) { }
                    string path = request.Split(' ').Skip(1).FirstOrDefault() ?? "";
                    int code = 200;
                    string body;
                    if (path.StartsWith("/hello"))
                        body = $"{{\"app\":\"SystemHelper\",\"port\":{Cfg.Port},\"model\":\"{Json(modelTitle)}\",\"ready\":{(ready ? "true" : "false")}}}";
                    else if (path.StartsWith("/pair") && PairingOpen)
                    {
                        body = $"{{\"key\":\"{Cfg.Key}\",\"port\":{Cfg.Port}}}";
                        SetStatus("Your phone is connected" + (ready ? " · " + modelTitle : ". Getting the model ready…"));
                    }
                    else if (path.StartsWith("/pair"))
                    {
                        code = 403;
                        body = "{\"error\":\"Open System Helper on your PC, then search again.\"}";
                    }
                    else { code = 404; body = "{}"; }
                    var data = Encoding.UTF8.GetBytes(body);
                    var head = Encoding.ASCII.GetBytes($"HTTP/1.1 {code} {(code == 200 ? "OK" : "No")}\r\nContent-Type: application/json\r\nContent-Length: {data.Length}\r\nConnection: close\r\n\r\n");
                    stream.Write(head, 0, head.Length);
                    stream.Write(data, 0, data.Length);
                }
            }
            catch { } // a phone that hung up
        }

        static string Json(string s) => (s ?? "").Replace("\\", "\\\\").Replace("\"", "\\\"");

        // MARK: Helpers

        public string Address => LanIP() + (Cfg.Port == 8765 ? "" : ":" + Cfg.Port);

        static string LanIP()
        {
            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up || ni.NetworkInterfaceType == NetworkInterfaceType.Loopback
                    || ni.NetworkInterfaceType == NetworkInterfaceType.Tunnel) continue;
                var props = ni.GetIPProperties();
                // The adapter with a gateway is the one on the home network (skips VPN and virtual adapters).
                if (!props.GatewayAddresses.Any(g => g.Address.AddressFamily == AddressFamily.InterNetwork && !g.Address.Equals(IPAddress.Any))) continue;
                var ip = props.UnicastAddresses.FirstOrDefault(u => u.Address.AddressFamily == AddressFamily.InterNetwork)?.Address;
                if (ip != null) return ip.ToString();
            }
            return "(not on a network)";
        }

        static string NewKey()
        {
            const string chars = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"; // no 0/O or 1/I mix-ups
            var bytes = new byte[8];
            using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(bytes);
            return new string(bytes.Select(b => chars[b % chars.Length]).ToArray());
        }

        /// Windows blocks new apps from the network quietly (no popup on "Public" networks), so the phone can't
        /// find the PC. One admin prompt adds a rule for System Helper's two ports on every network type.
        public void AllowThroughFirewall()
        {
            const string rule = "netsh advfirewall firewall delete rule name=\"System Helper\" >nul & " +
                "netsh advfirewall firewall add rule name=\"System Helper\" dir=in action=allow protocol=TCP localport=8765,8766 profile=any";
            Process p;
            try
            {
                p = Process.Start(new ProcessStartInfo("cmd.exe", "/c " + rule) { Verb = "runas", UseShellExecute = true, WindowStyle = ProcessWindowStyle.Hidden });
            }
            catch (Exception ex) // "No" at the admin prompt
            {
                Log("Firewall rule not added: " + ex.Message);
                SetStatus("Your phone can't reach this PC until you allow it: press Phone can't connect and choose Yes.");
                return;
            }
            Task.Run(() =>
            {
                p.WaitForExit();
                bool ok = p.ExitCode == 0;
                Log("Firewall rule " + (ok ? "added" : "failed, exit code " + p.ExitCode));
                ui.Post(_ => { Cfg.Firewall = ok; Cfg.Save(); if (ok) SetStatus("Your phone can now find this PC. " + Status); }, null);
            });
        }
    }

    class MainForm : Form
    {
        readonly Helper helper;
        readonly ComboBox models = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 300 };
        readonly Label status = new Label { AutoSize = true, MaximumSize = new Size(400, 0) };
        readonly TextBox address = new TextBox { ReadOnly = true, Width = 300, Font = new Font("Consolas", 14) };
        readonly TextBox key = new TextBox { ReadOnly = true, Width = 300, Font = new Font("Consolas", 14) };
        const string OwnFile = "My own .gguf file…";

        public MainForm(Helper helper)
        {
            this.helper = helper;
            Text = "System Helper";
            Icon = SystemIcons.Application;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            AutoSize = true;
            AutoSizeMode = AutoSizeMode.GrowAndShrink;
            Padding = new Padding(16);

            var flow = new FlowLayoutPanel { FlowDirection = FlowDirection.TopDown, AutoSize = true, WrapContents = false };
            Controls.Add(flow);
            Label Heading(string t) => new Label { Text = t, AutoSize = true, Font = new Font(Font, FontStyle.Bold), Margin = new Padding(0, 10, 0, 4) };

            flow.Controls.Add(Heading("Phone setup"));
            flow.Controls.Add(new Label { AutoSize = true, MaximumSize = new Size(400, 0),
                Text = "Your phone finds this PC by itself on the same Wi-Fi after you unlock it. While this window is open it can also pick up the key. To set it up by hand: Settings › Computer on the phone, then type these in." });
            flow.Controls.Add(new Label { Text = "Address", AutoSize = true, Margin = new Padding(0, 8, 0, 0) });
            flow.Controls.Add(address);
            flow.Controls.Add(new Label { Text = "Key", AutoSize = true, Margin = new Padding(0, 8, 0, 0) });
            flow.Controls.Add(key);

            flow.Controls.Add(Heading("Model"));
            models.Items.AddRange(Helper.Catalog);
            models.Items.Add(OwnFile);
            flow.Controls.Add(models);
            flow.Controls.Add(status);

            var autostart = new CheckBox { Text = "Start when I sign in", AutoSize = true, Checked = helper.Cfg.AutoStart, Margin = new Padding(0, 10, 0, 0) };
            autostart.CheckedChanged += (s, e) => helper.SetAutoStart(autostart.Checked);
            flow.Controls.Add(autostart);

            var buttons = new FlowLayoutPanel { AutoSize = true, Margin = new Padding(0, 12, 0, 0) };
            Button Btn(string t, Action a) { var b = new Button { Text = t, AutoSize = true }; b.Click += (s, e) => a(); buttons.Controls.Add(b); return b; }
            AcceptButton = Btn("Use this model", UseModel);
            Btn("Phone can't connect", helper.AllowThroughFirewall);
            Btn("Open log", () => { if (File.Exists(Helper.LogPath)) Process.Start("notepad.exe", "\"" + Helper.LogPath + "\""); });
            flow.Controls.Add(buttons);

            helper.StatusChanged += () => status.Text = helper.Status;
            Fill();
        }

        void Fill()
        {
            address.Text = helper.Address;
            key.Text = helper.Cfg.Key;
            status.Text = helper.Status;
            var current = Helper.Catalog.FirstOrDefault(m => m.File == helper.Cfg.Model);
            if (current != null) models.SelectedItem = current;
            else if (helper.Cfg.Model != "")
            {
                models.Items.Insert(0, Path.GetFileName(helper.Cfg.Model));
                models.SelectedIndex = 0;
            }
            else models.SelectedIndex = 0;
        }

        async void UseModel()
        {
            string choice;
            if (models.SelectedItem is ModelInfo m) choice = m.File;
            else if ((models.SelectedItem as string) == OwnFile)
            {
                using (var d = new OpenFileDialog { Filter = "GGUF models (*.gguf)|*.gguf", Title = "Choose a model" })
                {
                    if (d.ShowDialog(this) != DialogResult.OK) return;
                    choice = d.FileName;
                }
            }
            else choice = helper.Cfg.Model; // the custom file already in use
            helper.Cfg.Model = choice;
            helper.Cfg.Save();
            await helper.StartAsync();
        }

        protected override void OnVisibleChanged(EventArgs e)
        {
            base.OnVisibleChanged(e);
            helper.PairingOpen = Visible;
            if (Visible) address.Text = helper.Address; // Wi-Fi may have changed
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            // Closing the window keeps it running in the tray.
            if (!helper.Quitting && e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; Hide(); helper.WindowHidden(); }
            base.OnFormClosing(e);
        }
    }
}

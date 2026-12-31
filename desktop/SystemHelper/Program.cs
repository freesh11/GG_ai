// System Helper: keeps a llama-server running on this PC so the phone app (Settings › Computer) can chat through it.
// Tray-only, starts quietly at sign-in. Everything lives in %LOCALAPPDATA%\SystemHelper.
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Collections.Generic;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;

namespace SystemHelper
{
    static class Program
    {
        [STAThread]
        static void Main(string[] args)
        {
            if (args.Length == 2 && args[0] == "--webcheck") { Environment.Exit(WebCheck.Run(args[1])); return; }
            var show = new EventWaitHandle(false, EventResetMode.AutoReset, "SystemHelper.Show");
            int after = Array.IndexOf(args, "--after-update");
            if (after >= 0 && after + 1 < args.Length && int.TryParse(args[after + 1], out int oldPid))
                try { Process.GetProcessById(oldPid).WaitForExit(20_000); } catch { } // already gone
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
        public string Title, File, Url, Template, Note;
        /// Offered for download in the window when set; the others are only known by name.
        public double SizeGB;
        public ModelInfo(string title, string file, string url, string template, double sizeGB = 0, string note = "")
        { Title = title; File = file; Url = url; Template = template; SizeGB = sizeGB; Note = note; }
    }

    class Config
    {
        public string Model = "";
        public string Key = "";
        public int Port = 8765;
        public int Context = 16384;
        public bool AutoStart = true;
        public bool Firewall;
        public string ModelTitle = "", ModelUrl = "", Template = "";
        public bool Compact = true, Gpu = true;
        /// What Tune found fastest on this PC: "cuda" or "vulkan", CPU threads (0 = the engine's own choice), and for which model.
        public string Engine = "vulkan", Tuned = "", TuneNote = "";
        public int Threads;
        /// The chat model gets the whole graphics card and the notes model runs on the CPU; and what Tune measured for both.
        public bool MaxSpeed;
        public string MaxNote = "";
        /// Screen control is set up and on, and the password for its sign-in page.
        public bool Screen;
        public string ScreenPassword = "";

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
                    case "modeltitle": c.ModelTitle = v; break;
                    case "modelurl": c.ModelUrl = v; break;
                    case "template": c.Template = v; break;
                    case "compact": c.Compact = v == "1"; break;
                    case "gpu": c.Gpu = v == "1"; break;
                    case "engine": c.Engine = v == "cuda" ? "cuda" : "vulkan"; break;
                    case "threads": int.TryParse(v, out c.Threads); break;
                    case "tuned": c.Tuned = v; break;
                    case "tunenote": c.TuneNote = v; break;
                    case "maxspeed": c.MaxSpeed = v == "1"; break;
                    case "maxnote": c.MaxNote = v; break;
                    case "screen": c.Screen = v == "1"; break;
                    case "screenpassword": c.ScreenPassword = v; break;
                }
            }
            if (c.Port <= 0) c.Port = 8765;
            if (c.Context < 2048) c.Context = 16384;
            return c;
        }

        public void Save() => File.WriteAllLines(FilePath, new[] {
            "model=" + Model, "key=" + Key, "port=" + Port, "context=" + Context, "autostart=" + (AutoStart ? "1" : "0"), "firewall=" + (Firewall ? "1" : "0"),
            "modeltitle=" + ModelTitle, "modelurl=" + ModelUrl, "template=" + Template,
            "compact=" + (Compact ? "1" : "0"), "gpu=" + (Gpu ? "1" : "0"),
            "engine=" + Engine, "threads=" + Threads, "tuned=" + Tuned, "tunenote=" + TuneNote,
            "maxspeed=" + (MaxSpeed ? "1" : "0"), "maxnote=" + MaxNote,
            "screen=" + (Screen ? "1" : "0"), "screenpassword=" + ScreenPassword });
    }

    partial class Helper : ApplicationContext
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
        // Chat memory: bge-small-en-v1.5 in a second engine on the CPU only (no GPU memory), reachable only from
        // this PC; the phone gets to it through the key-protected phone port (/embed).
        class Side
        {
            public string Name, Exe, Url, File, Args; public int Port;
            public Process P; public readonly SemaphoreSlim Lock = new SemaphoreSlim(1, 1);
            public bool Running => P != null && !P.HasExited;
            public bool Failed; // couldn't download or start
        }
        readonly Side memorySide = new Side { Name = "memory engine", Exe = "SystemHelperMemory.exe", Port = 8767,
            Url = "https://huggingface.co/CompendiumLabs/bge-small-en-v1.5-gguf/resolve/main/bge-small-en-v1.5-q8_0.gguf",
            File = "bge-small-en-v1.5-q8_0.gguf",
            Args = "--embeddings --pooling cls -ngl 0 --device none -t 2 -c 2048 -b 2048 -ub 512 -cram 0" }; // 2 threads: leaves the CPU to chat
        // Qwen 3.5 4B writes the memory summary and facts so the chat model is never interrupted. Started after the
        // chat model so that one gets the graphics memory first; whatever doesn't fit on the GPU runs on the CPU.
        Side NotesSide => new Side { Name = "notes engine", Exe = "SystemHelperNotes.exe", Port = 8768,
            Url = "https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/main/Qwen3.5-4B-Q4_K_M.gguf",
            File = "Qwen3.5-4B-Q4_K_M.gguf",
            Args = "-c 8192 -fa on -ctk q8_0 -ctv q8_0 -cram 0" + (Cfg.Gpu && !Cfg.MaxSpeed ? "" : " --device none") };
        Side notesSide;
        readonly HttpClient sideHttp = new HttpClient { Timeout = TimeSpan.FromSeconds(180) };

        // The phone's model list (Ember/Models/ModelManager.swift); the phone also sends its pick with its link.
        public const string WriterModel = "google_gemma-4-26B-A4B-it-Q5_K_M.gguf";
        public static readonly ModelInfo[] Catalog = {
            new ModelInfo("Gemma 4 26B · standard", WriterModel,
                "https://huggingface.co/bartowski/google_gemma-4-26B-A4B-it-GGUF/resolve/main/google_gemma-4-26B-A4B-it-Q5_K_M.gguf", "", 19.3, "For the Prompt writer and research."),
            new ModelInfo("Gemma 4 26B StyleTune V2 · uncensored", "gemma-4-26b-a4b-heretic-styletune-v2-head.i1-Q5_K_M.gguf",
                "https://huggingface.co/mradermacher/gemma-4-26b-a4b-heretic-styletune-v2-head-i1-GGUF/resolve/main/gemma-4-26b-a4b-heretic-styletune-v2-head.i1-Q5_K_M.gguf", "", 19.6, "Fresh, less clichéd roleplay writing."),
            new ModelInfo("RPBizkit v2 · Gemma 4 26B", "RPBizkit-Gemma4-v2-26B-A4B.i1-Q5_K_M.gguf",
                "https://huggingface.co/mradermacher/RPBizkit-Gemma4-v2-26B-A4B-i1-GGUF/resolve/main/RPBizkit-Gemma4-v2-26B-A4B.i1-Q5_K_M.gguf", "", 19.1, "Gemma 4 roleplay merge to compare with StyleTune."),
            new ModelInfo("Irrlicht Untied · Gemma 4 26B", "Gemma-4-Irrlicht-Untied-26B-A4B.i1-Q5_K_M.gguf",
                "https://huggingface.co/mradermacher/Gemma-4-Irrlicht-Untied-26B-A4B-i1-GGUF/resolve/main/Gemma-4-Irrlicht-Untied-26B-A4B.i1-Q5_K_M.gguf", "", 19.6, "Gemma 4 roleplay merge. Praised for emotional nuance."),
            new ModelInfo("Melody1437 35B", "Melody1437-35B-A3B-Q4_K_M.gguf",
                "https://huggingface.co/ReadyArt/Melody1437-35B-A3B-GGUF/resolve/main/Melody1437-35B-A3B-Q4_K_M.gguf", "chatml", 21.7, "Retrained for roleplay. The most Chai-like."),
            new ModelInfo("Melody1437 35B · Q5 (smarter)", "Melody1437-35B-A3B-Q5_K_M-smart.gguf",
                "https://huggingface.co/ReadyArt/Melody1437-35B-A3B-GGUF/resolve/main/Melody1437-35B-A3B-Q5_K_M.gguf", "chatml", 25.3, "Higher precision, a little slower. Needs most of 32 GB of RAM."),
            new ModelInfo("Qwen 3.6 35B StyleTune", "Qwen3.6-35B-A3B-StyleTune.IQ4_XS.gguf",
                "https://huggingface.co/mradermacher/Qwen3.6-35B-A3B-StyleTune-GGUF/resolve/main/Qwen3.6-35B-A3B-StyleTune.IQ4_XS.gguf", "chatml", 18.9, "Fresher, less repetitive writing style."),
            new ModelInfo("Lumimaid v0.2 8B", "Lumimaid-v0.2-8B-Q4_K_M-imat.gguf",
                "https://huggingface.co/Lewdiculous/Lumimaid-v0.2-8B-GGUF-IQ-Imatrix/resolve/main/Lumimaid-v0.2-8B-Q4_K_M-imat.gguf", "llama3"),
            new ModelInfo("Mag-Mell 12B Uncensored", "MN-12B-Mag-Mell-R1-Uncensored.i1-IQ4_XS.gguf",
                "https://huggingface.co/mradermacher/MN-12B-Mag-Mell-R1-Uncensored-i1-GGUF/resolve/main/MN-12B-Mag-Mell-R1-Uncensored.i1-IQ4_XS.gguf", "chatml"),
            new ModelInfo("Lyra v4 12B Abliterated", "MN-12B-Lyra-v4-Heretic.i1-IQ4_XS.gguf",
                "https://huggingface.co/mradermacher/MN-12B-Lyra-v4-Heretic-i1-GGUF/resolve/main/MN-12B-Lyra-v4-Heretic.i1-IQ4_XS.gguf", "chatml"),
            new ModelInfo("Violet Lotus 12B Abliterated", "MN-Violet-Lotus-12B-Heretic.i1-IQ4_XS.gguf",
                "https://huggingface.co/mradermacher/MN-Violet-Lotus-12B-Heretic-i1-GGUF/resolve/main/MN-Violet-Lotus-12B-Heretic.i1-IQ4_XS.gguf", "chatml"),
            new ModelInfo("Stheno v3.2 8B Abliterated", "L3-8B-Stheno-v3.2-abliterated.Q4_K_M.gguf",
                "https://huggingface.co/mradermacher/L3-8B-Stheno-v3.2-abliterated-GGUF/resolve/main/L3-8B-Stheno-v3.2-abliterated.Q4_K_M.gguf", "llama3"),
            new ModelInfo("Hermes 3 3B Abliterated", "Hermes-3-Llama-3.2-3B-abliterated.Q5_K_M.gguf",
                "https://huggingface.co/mradermacher/Hermes-3-Llama-3.2-3B-abliterated-GGUF/resolve/main/Hermes-3-Llama-3.2-3B-abliterated.Q5_K_M.gguf", "chatml"),
        };

        public readonly Config Cfg;
        /// This copy's build number (the GitHub Actions run that built it; 0 for a local build).
        public static readonly int Build = Assembly.GetExecutingAssembly().GetName().Version.Build;
        const string ReleaseUrl = "https://github.com/freesh11/GG_ai/releases/download/desktop/";
        public volatile int LatestBuild;
        public volatile bool Updating;
        System.Threading.Timer updateCheck, tuneCheck;

        public event Action StatusChanged;
        public string Status { get; private set; } = "Idle";

        readonly NotifyIcon tray;
        readonly ToolStripMenuItem statusItem;
        readonly MainWindow window;
        readonly SynchronizationContext ui;
        readonly HttpClient http = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        readonly HttpClient probe = new HttpClient { Timeout = TimeSpan.FromSeconds(3) };
        volatile string modelTitle = "";
        volatile string dlFile = "", lastError = "";
        long dlDone, dlTotal;
        Config previous; // the model to go back to if a download is cancelled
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

            ui = new WindowsFormsSynchronizationContext();
            SynchronizationContext.SetSynchronizationContext(ui);
            window = new MainWindow(this);
            System.Windows.Forms.Integration.ElementHost.EnableModelessKeyboardInterop(window);

            statusItem = new ToolStripMenuItem(Status) { Enabled = false };
            var menu = new ContextMenuStrip();
            menu.Items.Add(statusItem);
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("Open", null, (s, e) => ShowWindow());
            menu.Items.Add("Restart", null, async (s, e) => await StartAsync());
            menu.Items.Add("Quit", null, (s, e) => Quit());
            tray = new NotifyIcon { Icon = AppIcon, Text = "System Helper", Visible = true, ContextMenuStrip = menu };
            tray.DoubleClick += (s, e) => ShowWindow();

            new Thread(() => { while (true) { show.WaitOne(); ui.Post(_ => ShowWindow(), null); } }) { IsBackground = true }.Start();

            StartFinder();
            try { File.Delete(Path.Combine(Home, "SystemHelper.exe.old")); } catch { } // left by the last update
            tuneCheck = new System.Threading.Timer(_ => ui.Post(__ => TuneWhenIdle(), null), null, 60_000, 60_000);
            updateCheck = new System.Threading.Timer(async _ => await CheckForUpdate(), null, 20_000, 6 * 3600 * 1000);
            if (!background || Cfg.Model == "") ShowWindow();
            if (Cfg.Model != "") _ = StartAsync();
            if (Cfg.Screen) StartScreen();
        }

        // MARK: Updates

        /// Asks GitHub which build the "desktop" release has.
        public async Task CheckForUpdate()
        {
            try
            {
                var req = new HttpRequestMessage(HttpMethod.Get, ReleaseUrl + "version.txt");
                req.Headers.UserAgent.ParseAdd("SystemHelper");
                using (var r = await probe.SendAsync(req))
                    if (r.IsSuccessStatusCode && int.TryParse((await r.Content.ReadAsStringAsync()).Trim(), out int latest)) LatestBuild = latest;
                ui.Post(_ => StatusChanged?.Invoke(), null);
            }
            catch (Exception ex) { Log("Update check failed: " + ex.Message); }
        }

        /// Downloads the newest build, swaps it in (a running exe can be renamed but not overwritten) and restarts.
        public async Task UpdateAsync()
        {
            if (Updating) return;
            await CheckForUpdate();
            if (LatestBuild <= Build) return;
            Updating = true;
            SetStatus("Updating System Helper…");
            string target = Path.Combine(Home, "SystemHelper.exe"), fresh = target + ".new", old = target + ".old";
            try
            {
                try { File.Delete(fresh + ".part"); } catch { } // never resume an older download
                await Download(ReleaseUrl + "SystemHelper.exe", fresh, "Updating System Helper", CancellationToken.None, track: false);
                if (new FileInfo(fresh).Length < 50_000) throw new Exception("the download was incomplete");
                try { File.Delete(old); } catch { }
                if (File.Exists(target)) File.Move(target, old);
                File.Move(fresh, target);
                Log("Updated to build " + LatestBuild + "; restarting");
                Process.Start(new ProcessStartInfo(target, "--background --after-update " + Process.GetCurrentProcess().Id) { UseShellExecute = false });
                Quit();
            }
            catch (Exception ex)
            {
                try { if (!File.Exists(target) && File.Exists(old)) File.Move(old, target); } catch { }
                Updating = false;
                Log("Update failed: " + ex);
                SetStatus("Update failed: " + ex.Message);
            }
        }

        public bool IsReady => ready && server != null;
        public string Error => lastError;
        public (string file, long done, long total) Downloading => (dlFile, Interlocked.Read(ref dlDone), Interlocked.Read(ref dlTotal));

        public void ShowWindow()
        {
            if (!Cfg.Firewall && !askedFirewall) { askedFirewall = true; AllowThroughFirewall(); }
            window.Show();
            window.WindowState = System.Windows.WindowState.Normal;
            window.Activate();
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
            work?.Cancel();
            var cts = work = new CancellationTokenSource();
            lastError = "";
            try
            {
                // Downloads happen while the current model keeps running; it's swapped only once the new one is here.
                string exe = await EnsureEngine(cts.Token, safeMode ? "vulkan" : Cfg.Engine);
                string model = await EnsureModel(cts.Token);
                if (cts.IsCancellationRequested) return;
                StopServer();
                Launch(exe, model);
                previous = null;
            }
            catch (OperationCanceledException) { dlFile = ""; }
            catch (Exception ex)
            {
                dlFile = "";
                lastError = Describe(ex);
                Log("Problem: " + ex);
                SetStatus("Problem: " + lastError);
            }
        }

        async Task<string> EnsureEngine(CancellationToken ct, string kind = "vulkan")
        {
            string dir = kind == "cuda" ? CudaDir : ServerDir;
            string found = Directory.Exists(dir)
                ? Directory.GetFiles(dir, EngineExe, SearchOption.AllDirectories).FirstOrDefault() : null;
            if (found != null) return found;
            if (kind == "cuda") return await GetCudaEngine(ct);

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

        static readonly string CudaDir = Path.Combine(Home, "engine-cuda");

        /// The same llama.cpp build made for NVIDIA cards (about 650 MB with NVIDIA's own libraries).
        async Task<string> GetCudaEngine(CancellationToken ct)
        {
            const string from = "https://github.com/ggml-org/llama.cpp/releases/download/b12774/";
            string fresh = CudaDir + ".new", zip = Path.Combine(Home, "engine-nvidia.zip");
            if (Directory.Exists(fresh)) Directory.Delete(fresh, true);
            foreach (var name in new[] { "llama-b12774-bin-win-cuda-13.5-x64.zip", "cudart-llama-bin-win-cuda-13.5-x64.zip" })
            {
                try { File.Delete(zip + ".part"); } catch { } // two different files share this name: never resume one as the other
                await Download(from + name, zip, "Getting the NVIDIA engine", ct);
                await Task.Run(() => ZipFile.ExtractToDirectory(zip, fresh));
                File.Delete(zip);
            }
            string server = Directory.GetFiles(fresh, "llama-server.exe", SearchOption.AllDirectories).First();
            File.Move(server, Path.Combine(Path.GetDirectoryName(server), EngineExe));
            if (Directory.Exists(CudaDir)) Directory.Delete(CudaDir, true);
            Directory.Move(fresh, CudaDir); // only a complete engine ever gets this name
            return Directory.GetFiles(CudaDir, EngineExe, SearchOption.AllDirectories).First();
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
            string url = Catalog.FirstOrDefault(m => m.File == Cfg.Model)?.Url ?? Cfg.ModelUrl;
            if (string.IsNullOrEmpty(url)) throw new Exception("the model file is missing. Choose it again.");
            await Download(url, path, "Downloading " + Title(), ct);
            return path;
        }

        /// Downloads to a .part file and picks up where it left off if interrupted (models are several GB).
        async Task Download(string url, string dest, string label, CancellationToken ct, bool track = true)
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
                    if (track) { dlFile = Path.GetFileName(dest); Interlocked.Exchange(ref dlTotal, total); }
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
                            if (track) Interlocked.Exchange(ref dlDone, done);
                            if (track && (DateTime.Now - last).TotalMilliseconds > 500)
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
            if (track) dlFile = "";
            if (File.Exists(dest)) File.Delete(dest);
            File.Move(part, dest);
        }

        void Launch(string exe, string model)
        {
            KillStrays();
            // The notes model starts again after this one, so the chat model gets the graphics memory first.
            if (notesSide != null) { KillSide(notesSide); notesSide = null; }
            string template = Cfg.Template != "" ? Cfg.Template : Catalog.FirstOrDefault(m => m.File == Path.GetFileName(model))?.Template;
            string args = $"-m \"{model}\" --host 0.0.0.0 --port {Cfg.Port} --api-key {Cfg.Key} -c {Cfg.Context} -np 1 --no-webui";
            if (!string.IsNullOrEmpty(template)) args += " --chat-template " + template;
            // Flash attention always; 8-bit KV cache (half the memory) when compact is on.
            args += " -fa on" + (Cfg.Compact ? " -ctk q8_0 -ctv q8_0" : "");
            args += " -b 2048 -ub 1024"; // reads prompts in bigger chunks: faster "Reading chat…"
            args += " -cram 2048"; // saved prompts of other chats; the engine's own limit is 8 GB, which the model needs
            bool moe = IsMoe(model);
            if (!Cfg.Gpu) args += " -ngl 0";
            // Plain settings that always start, for when the fast ones didn't on this PC.
            else if (safeMode) args += moe ? " --n-cpu-moe 99" : "";
            // Mixture-of-experts models (names like 35B-A3B) are bigger than the graphics card: the engine puts attention and
            // the KV cache there first, then as many layers' experts as fit, leaving room for the notes model.
            else if (moe) args += " --fit on --fit-target " + Room;
            if (!safeMode)
            {
                if (Cfg.Threads > 0) args += " -t " + Cfg.Threads;
                args += " --prio 1";
                // Copied into locked memory, so Windows can't push parts of the model back to disk while the PC sits idle.
                // On the graphics card at least 3 GB of the model never needs this memory.
                if (FreeRam() > new FileInfo(model).Length + (Cfg.Gpu ? 1L : 4L) * 1024 * 1024 * 1024) args += " --load-mode none";
            }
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
            DataReceivedEventHandler write = (s, e) => { if (e.Data != null) { Log(e.Data); ReadSpeed(e.Data); PauseNotes(e.Data); } };
            p.OutputDataReceived += write;
            p.ErrorDataReceived += write;
            p.Exited += (s, e) => ui.Post(_ => OnExit(p), null);
            p.Start();
            FullSpeed(p);
            p.BeginOutputReadLine();
            p.BeginErrorReadLine();
            server = p;
            string title = Title();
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
            ResumeNotes();
            if (!ready && !safeMode) { safeMode = true; Log("The engine didn't start with the fast settings; using the plain ones"); }
            if (++restarts > 3) { SetStatus("The engine keeps stopping. Open the log to see why."); return; }
            SetStatus("The engine stopped. Restarting…");
            await Task.Delay(5000);
            if (server == null && !quitting) await StartAsync();
        }

        // MARK: Speed

        /// Graphics memory (MiB) left for the notes model, so it doesn't spill to the CPU and slow the next reply.
        const int NotesRoom = 3300;
        /// What the chat model leaves free on the card. In Max speed that's only a little for Windows and the browser.
        int Room => Cfg.MaxSpeed ? 768 : NotesRoom;
        /// The fast settings didn't start here; plain ones until another model is picked or Tune runs.
        bool safeMode;
        public volatile bool Tuning;
        /// The Prompt writer is answering; tuning would cut it off.
        public bool Writing;
        DateTime lastUse = DateTime.Now;
        /// The last reply, from the engine's own log: writing speed, reading speed and length.
        public double WriteSpeed, ReadSpeedLast;
        public string EngineName => safeMode ? "Safe mode" : Cfg.Engine == "cuda" ? "NVIDIA" : "Vulkan";

        // shortcut: MoE is spotted by the "35B-A3B" style name, add a flag to the model list if one doesn't follow it.
        static bool IsMoe(string model) => Regex.IsMatch(Path.GetFileName(model), @"\d+B-A\d+(\.\d+)?B", RegexOptions.IgnoreCase);

        static readonly Regex speedLine = new Regex(@"(prompt )?eval time =\s*[\d.]+ ms /\s*(\d+) (?:tokens|runs).*?([\d.]+) tokens per second");
        void ReadSpeed(string line)
        {
            var m = speedLine.Match(line);
            if (!m.Success) return;
            lastUse = DateTime.Now;
            int n = int.Parse(m.Groups[2].Value);
            double speed = double.Parse(m.Groups[3].Value, System.Globalization.CultureInfo.InvariantCulture);
            if (m.Groups[1].Success) { if (n >= 16) ReadSpeedLast = speed; } // a handful of tokens says nothing about reading speed
            else if (n >= 8) WriteSpeed = speed;
        }

        string TuneKey => Path.GetFileName(Cfg.Model) + "|" + Cfg.Context + "|" + Cfg.Gpu + "|b12774-2";

        /// Tunes once per model, by itself, when nobody has touched the PC or chatted for 5 minutes.
        void TuneWhenIdle()
        {
            if (Cfg.Tuned == TuneKey || Tuning || Writing || webAsk != null || Updating || !IsReady || dlFile != "") return;
            if (window.IsVisible || IdleTime() < TimeSpan.FromMinutes(5) || DateTime.Now - lastUse < TimeSpan.FromMinutes(5)) return;
            _ = TuneAsync();
        }

        /// Measures this model on this PC with each engine and thread count, and keeps the fastest. Same model, same
        /// precision, same context: only where and how the maths runs changes, so replies stay as good.
        public async Task TuneAsync()
        {
            if (Tuning || Cfg.Model == "") return;
            work?.Cancel();
            var cts = work = new CancellationTokenSource();
            Tuning = true;
            lastError = "";
            bool replaced = false;
            try
            {
                string model = await EnsureModel(cts.Token);
                var engines = new List<string> { "vulkan" };
                if (Cfg.Gpu && Nvidia.Present) engines.Add("cuda");
                var exes = new Dictionary<string, string>();
                foreach (var kind in engines)
                    try { exes[kind] = await EnsureEngine(cts.Token, kind); }
                    catch (OperationCanceledException) { throw; }
                    catch (Exception ex) { Log("Tune: no " + kind + " engine: " + Describe(ex)); }

                StopServer();
                KillStrays();
                if (notesSide != null) { KillSide(notesSide); notesSide = null; }
                int cores = Cpu.Cores, fast = Cpu.FastCores;
                var results = new List<(string engine, int threads, double read, double write)>();
                // The experts wait on memory, not maths, so a core or two fewer can be faster.
                var counts = new[] { fast, (fast + cores) / 2, cores - 1, cores - 2 }.Distinct().Where(n => n > 1 && n < cores).ToArray();
                bool both = Cfg.Gpu && IsMoe(model);
                int step = 0, steps = exes.Count + (counts.Length > 0 ? 1 : 0) + (both ? 1 : 0);
                foreach (var e in exes)
                {
                    SetStatus($"Tuning for this PC… step {++step} of {steps}");
                    var r = await Bench(e.Value, model, "-p 1024 -n 64", cores.ToString(), cts.Token);
                    double read = r.Where(x => x.prompt > 0).Select(x => x.speed).FirstOrDefault(), write = r.Where(x => x.prompt == 0).Select(x => x.speed).FirstOrDefault();
                    Log($"Tune: {e.Key}, {cores} threads: reads {read:0.0}, writes {write:0.0} tokens a second");
                    if (read > 0 && write > 0) results.Add((e.Key, cores, read, write));
                }
                if (results.Count == 0) throw new Exception("couldn't measure this model");
                // A typical turn re-reads about 300 tokens and writes about 80.
                double Turn((string engine, int threads, double read, double write) x) => 300 / x.read + 80 / x.write;
                var best = results[0];
                foreach (var x in results) if (Turn(x) < Turn(best) * 0.97) best = x; // a real gain, not noise
                double start = results[0].write;
                if (counts.Length > 0)
                {
                    SetStatus($"Tuning for this PC… step {++step} of {steps}");
                    foreach (var x in await Bench(exes[best.engine], model, "-p 0 -n 64", string.Join(",", counts), cts.Token))
                    {
                        Log($"Tune: {best.engine}, {x.threads} threads: writes {x.speed:0.0} tokens a second");
                        if (x.speed > best.write * 1.02) best = (best.engine, x.threads, best.read, x.speed); // 2%: more than noise
                    }
                }
                Cfg.MaxNote = "";
                if (both) // what the Max speed switch would change
                {
                    SetStatus($"Tuning for this PC… step {++step} of {steps}");
                    double other = (await Bench(exes[best.engine], model, "-p 0 -n 64", best.threads.ToString(), cts.Token, Cfg.MaxSpeed ? NotesRoom : 768)).Select(x => x.speed).FirstOrDefault();
                    Log($"Tune: Max speed {(Cfg.MaxSpeed ? "off" : "on")}: writes {other:0.0} tokens a second");
                    if (other > 0) Cfg.MaxNote = Cfg.MaxSpeed ? $"{best.write:0.0} tokens a second on, {other:0.0} off" : $"{other:0.0} tokens a second on, {best.write:0.0} off";
                }
                Cfg.Engine = best.engine;
                Cfg.Threads = best.threads == cores ? 0 : best.threads;
                Cfg.TuneNote = best.write > start * 1.02 ? $"{best.write:0.0} tokens a second, was {start:0.0}" : $"{best.write:0.0} tokens a second, already the fastest setup";
                safeMode = false;
            }
            catch (OperationCanceledException) { replaced = true; } // another model was picked meanwhile
            catch (Exception ex) { Log("Tune failed: " + ex); Cfg.TuneNote = "couldn't measure it (" + Describe(ex).Replace("\r", " ").Replace("\n", " ") + ")"; }
            finally { Tuning = false; dlFile = ""; }
            if (replaced || quitting) return;
            Cfg.Tuned = TuneKey; // also after a failure, so it doesn't try again every few minutes
            Cfg.Save();
            restarts = 0;
            await StartAsync();
        }

        /// Runs llama.cpp's own benchmark, which ships with the engine.
        async Task<List<(int prompt, int threads, double speed)>> Bench(string engine, string model, string test, string threads, CancellationToken ct, int? room = null)
        {
            string exe = Path.Combine(Path.GetDirectoryName(engine), "llama-bench.exe");
            string gpu = !Cfg.Gpu ? "-ngl 0" : IsMoe(model) ? $"-fitt {room ?? Room} -fitc {Cfg.Context}" : $"-fitt 1024 -fitc {Cfg.Context}";
            string args = $"-m \"{model}\" {test} -t {threads} {gpu} -fa on" + (Cfg.Compact ? " -ctk q8_0 -ctv q8_0" : "") + " -b 2048 -ub 1024 -r 2 -o json --prio 1";
            var list = new List<(int, int, double)>();
            using (var p = new Process { StartInfo = new ProcessStartInfo(exe, args) { UseShellExecute = false, CreateNoWindow = true,
                RedirectStandardOutput = true, RedirectStandardError = true, WorkingDirectory = Path.GetDirectoryName(exe) } })
            {
                var errors = new StringBuilder();
                p.ErrorDataReceived += (s, e) => { if (e.Data != null && errors.Length < 4000) errors.AppendLine(e.Data); };
                p.Start();
                FullSpeed(p);
                p.BeginErrorReadLine();
                using (var limit = CancellationTokenSource.CreateLinkedTokenSource(ct))
                {
                    limit.CancelAfter(TimeSpan.FromMinutes(8));
                    using (limit.Token.Register(() => { try { p.Kill(); } catch { } }))
                    {
                        string json = await p.StandardOutput.ReadToEndAsync();
                        await Task.Run(() => p.WaitForExit());
                        ct.ThrowIfCancellationRequested();
                        object[] rows = null;
                        try { rows = new JavaScriptSerializer { MaxJsonLength = int.MaxValue }.DeserializeObject(json) as object[]; } catch { }
                        if (rows == null) { Log($"Benchmark gave no result (exit code {p.ExitCode:X}): " + errors); return list; }
                        foreach (var row in rows.OfType<Dictionary<string, object>>())
                            list.Add((Convert.ToInt32(row["n_prompt"]), Convert.ToInt32(row["n_threads"]), Convert.ToDouble(row["avg_ts"])));
                    }
                }
            }
            return list;
        }

        [StructLayout(LayoutKind.Sequential)] struct Throttle { public uint Version, Control, State; }
        [DllImport("kernel32.dll")] static extern bool SetProcessInformation(IntPtr process, int kind, ref Throttle info, int size);
        /// Windows 11 slows down windowless programs ("efficiency mode"); the engine is one, so opt it out.
        static void FullSpeed(Process p)
        {
            var t = new Throttle { Version = 1, Control = 1, State = 0 };
            try { SetProcessInformation(p.Handle, 4, ref t, Marshal.SizeOf(t)); } catch { } // Windows 10 1709 and newer
        }

        [StructLayout(LayoutKind.Sequential)] struct LastInput { public uint Size, Time; }
        [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LastInput info);
        static TimeSpan IdleTime()
        {
            var i = new LastInput { Size = 8 };
            return GetLastInputInfo(ref i) ? TimeSpan.FromMilliseconds(unchecked((uint)Environment.TickCount - i.Time)) : TimeSpan.Zero;
        }

        /// The switch on Home. Restarts the engine, and the notes model with it, in their new places.
        public async Task SetMaxSpeed(bool on)
        {
            if (Cfg.MaxSpeed == on) return; // the window setting its switch when it opens
            Cfg.MaxSpeed = on;
            Cfg.Save();
            safeMode = false;
            if (Cfg.Model != "" && !Tuning) await StartAsync();
        }

        [DllImport("ntdll.dll")] static extern int NtSuspendProcess(IntPtr process);
        [DllImport("ntdll.dll")] static extern int NtResumeProcess(IntPtr process);
        readonly object pauseLock = new object();
        Process paused;

        /// Freezes the notes model while a reply is being written, so the two never share the memory or the card.
        /// The engine's log says when it starts and finishes a request.
        void PauseNotes(string line)
        {
            if (line.Contains(" release: ")) { ResumeNotes(); return; }
            if (!line.Contains(" launch_slot_: ")) return;
            lock (pauseLock)
            {
                var notes = notesSide?.P;
                if (paused != null || notes == null) return;
                try { if (NtSuspendProcess(notes.Handle) == 0) paused = notes; } catch { } // it just stopped
            }
        }

        void ResumeNotes()
        {
            lock (pauseLock)
            {
                if (paused == null) return;
                try { NtResumeProcess(paused.Handle); } catch { }
                paused = null;
            }
        }

        static long FreeRam() => (long)Ram.Read().free;

        void StopServer()
        {
            var p = server;
            server = null;
            if (p == null) return;
            try { if (!p.HasExited) { p.Kill(); p.WaitForExit(5000); } } catch { }
            ResumeNotes();
        }

        /// Makes sure the memory engine is up (downloads its 37 MB model the first time). Safe to call from any thread.
        /// Makes sure a side engine is up (downloads its model the first time). Safe to call from any thread.
        async Task<bool> EnsureSide(Side side)
        {
            await side.Lock.WaitAsync();
            try
            {
                if (side.Running) return true;
                string engine = await EnsureEngine(CancellationToken.None);
                string exe = Path.Combine(Path.GetDirectoryName(engine), side.Exe);
                if (!File.Exists(exe)) File.Copy(engine, exe); // its own name, so restarting the chat engine leaves it alone
                string model = Path.Combine(Home, "memory", side.File);
                Directory.CreateDirectory(Path.GetDirectoryName(model));
                if (!File.Exists(model)) await Download(side.Url, model, "Getting " + side.Name, CancellationToken.None, track: false);
                KillSide(side);
                string args = $"-m \"{model}\" {side.Args} --host 127.0.0.1 --port {side.Port} -np 1 --no-webui";
                side.P = Process.Start(new ProcessStartInfo(exe, args)
                    { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Path.GetDirectoryName(exe) });
                try { side.P.PriorityClass = ProcessPriorityClass.BelowNormal; } catch { } // a reply always comes first
                Log("Started " + side.Name);
                for (int i = 0; i < 120 && side.Running; i++)
                {
                    try { if ((await probe.GetAsync($"http://127.0.0.1:{side.Port}/health")).IsSuccessStatusCode) return !(side.Failed = false); } catch { }
                    await Task.Delay(500);
                }
                Log(side.Name + " didn't start");
                side.Failed = true;
                return false;
            }
            catch (Exception ex) { Log(side.Name + " problem: " + ex); side.Failed = true; return false; }
            finally { side.Lock.Release(); }
        }

        static void KillSide(Side side)
        {
            try { if (side.Running) side.P.Kill(); } catch { }
            foreach (var stray in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(side.Exe)))
                try { stray.Kill(); stray.WaitForExit(3000); } catch { }
        }

        /// The phone's memory request ({"messages", "temperature", "response_format", ...}) goes to the notes model,
        /// or, only if that model can't run on this PC at all, to the chat model.
        (int, string) MemoryChat(string input, bool light = false)
        {
            var notes = notesSide ?? (notesSide = NotesSide);
            if (notes.Running)
            {
                try { return Forward($"http://127.0.0.1:{notes.Port}/v1/chat/completions", input, null); }
                catch (Exception ex) { Log("Notes engine didn't answer: " + ex.Message); }
            }
            if (!notes.Running && !notes.Failed && notes.Lock.CurrentCount > 0) _ = EnsureSide(notes);
            // Still downloading or starting: the phone tries again after the next reply. Using the chat model
            // meanwhile would make the next reply wait for it and re-read the whole chat.
            if (!notes.Failed) return (503, "{\"error\":\"The notes model is getting ready.\"}");
            // Per-reply jobs (scene tracking) never use the chat model: it would slow every reply.
            if (light) return (503, "{\"error\":\"The notes model can't run on this PC.\"}");
            // Only if the notes model can't run on this PC at all.
            try { return Forward($"http://127.0.0.1:{Cfg.Port}/v1/chat/completions", input, Cfg.Key); }
            catch (Exception ex) { return (503, "{\"error\":\"" + Json(ex.Message) + "\"}"); }
        }

        (int, string) Forward(string url, string input, string key)
        {
            var req = new HttpRequestMessage(HttpMethod.Post, url) { Content = new StringContent(input, Encoding.UTF8, "application/json") };
            if (key != null) req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
            using (var r = sideHttp.SendAsync(req).GetAwaiter().GetResult())
                return ((int)r.StatusCode, r.Content.ReadAsStringAsync().GetAwaiter().GetResult());
        }

        /// Passes the phone's {"input": [...]} to the memory engine; answers OpenAI-style {"data": [{"index", "embedding"}]}.
        (int, string) Embed(string input)
        {
            if (!EnsureSide(memorySide).GetAwaiter().GetResult()) return (503, "{\"error\":\"The memory model isn't ready on your PC yet.\"}");
            return Forward($"http://127.0.0.1:{memorySide.Port}/v1/embeddings", input, null);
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
            StopScreen();
            KillSide(memorySide);
            if (notesSide != null) KillSide(notesSide);
            tray.Visible = false;
            window.Close();
            ExitThread();
        }

        public bool Quitting => quitting;

        string Title() => Cfg.ModelTitle != "" ? Cfg.ModelTitle
            : Catalog.FirstOrDefault(m => m.File == Cfg.Model)?.Title ?? Path.GetFileNameWithoutExtension(Cfg.Model);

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
                    var reader = new StreamReader(stream, Encoding.UTF8);
                    string request = reader.ReadLine() ?? "";
                    string header, auth = "";
                    int length = 0;
                    while (!string.IsNullOrEmpty(header = reader.ReadLine()))
                    {
                        int c = header.IndexOf(':');
                        if (c < 0) continue;
                        string name = header.Substring(0, c).Trim().ToLowerInvariant(), value = header.Substring(c + 1).Trim();
                        if (name == "authorization") auth = value;
                        else if (name == "content-length") int.TryParse(value, out length);
                    }
                    string input = "";
                    if (length > 0 && length < 4_000_000) // memory batches can carry long messages
                    {
                        var buf = new char[length];
                        int read = 0, n;
                        // Content-Length counts bytes; emoji and curly quotes take more than one byte per character.
                        while (Encoding.UTF8.GetByteCount(buf, 0, read) < length && (n = reader.Read(buf, read, length - read)) > 0) read += n;
                        input = new string(buf, 0, read);
                    }
                    string path = request.Split(' ').Skip(1).FirstOrDefault() ?? "";
                    int code = 200;
                    string body, type = "application/json";
                    bool authed = auth == "Bearer " + Cfg.Key;

                    if (path == "/") (body, type) = (WebPage, "text/html; charset=utf-8");
                    else if (path.StartsWith("/hello"))
                        body = $"{{\"app\":\"SystemHelper\",\"port\":{Cfg.Port},\"model\":\"{Json(modelTitle)}\",\"ready\":{B(ready)}}}";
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
                    else if (!authed) { code = 401; body = "{\"error\":\"Wrong key.\"}"; }
                    else if (path.StartsWith("/web/")) (code, body) = WebApi(path, input);
                    else if (path.StartsWith("/state")) body = StateJson();
                    else if (path.StartsWith("/update")) { ui.Post(async _ => await UpdateAsync(), null); body = "{}"; }
                    else if (path.StartsWith("/use")) (code, body) = UseFromPhone(input);
                    else if (path.StartsWith("/settings")) (code, body) = SettingsFromPhone(input);
                    else if (path.StartsWith("/embed")) (code, body) = Embed(input);
                    else if (path.StartsWith("/memory-chat")) (code, body) = MemoryChat(input, path.Contains("light"));
                    else if (path.StartsWith("/cancel"))
                    {
                        ui.Post(async _ => await CancelDownload(), null);
                        body = "{}";
                    }
                    else { code = 404; body = "{}"; }

                    var data = Encoding.UTF8.GetBytes(body);
                    var head = Encoding.ASCII.GetBytes($"HTTP/1.1 {code} {(code == 200 ? "OK" : "No")}\r\nContent-Type: {type}\r\nContent-Length: {data.Length}\r\nCache-Control: no-store\r\nX-Frame-Options: DENY\r\nConnection: close\r\n\r\n");
                    stream.Write(head, 0, head.Length);
                    stream.Write(data, 0, data.Length);
                }
            }
            catch { } // a phone that hung up
        }

        static string B(bool b) => b ? "true" : "false";

        /// The model's name without its size tag: "MN-12B-Lyra-v4-Heretic.i1-Q4_K_M.gguf" → "mn-12b-lyra-v4-heretic".
        /// Same rule as ComputerControl.base on the phone.
        public static string Base(string file)
        {
            string name = file.EndsWith(".gguf", StringComparison.OrdinalIgnoreCase) ? file.Substring(0, file.Length - 5) : file;
            return Regex.Replace(name, @"[.-](?:i1-)?I?Q\d\w*(?:-imat)?$", "", RegexOptions.IgnoreCase).ToLowerInvariant();
        }

        string StateJson()
        {
            string file = dlFile;
            string downloading = file == "" ? "null"
                : $"{{\"file\":\"{Json(file)}\",\"done\":{Interlocked.Read(ref dlDone)},\"total\":{Interlocked.Read(ref dlTotal)}}}";
            var have = Directory.GetFiles(ModelsDir, "*.gguf").Select(f => "\"" + Json(Path.GetFileName(f)) + "\"");
            return "{" +
                $"\"current\":\"{Json(Path.GetFileName(Cfg.Model))}\",\"title\":\"{Json(Title())}\",\"ready\":{B(ready && server != null)}," +
                $"\"status\":\"{Json(Status)}\",\"error\":\"{Json(lastError)}\",\"downloading\":{downloading}," +
                $"\"downloaded\":[{string.Join(",", have)}],\"context\":{Cfg.Context},\"compact\":{B(Cfg.Compact)},\"gpu\":{B(Cfg.Gpu)}," +
                $"\"version\":{Build},\"latest\":{LatestBuild},\"updating\":{B(Updating)}" +
                "}";
        }

        static Dictionary<string, object> Parse(string json)
        {
            try { return new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(json) ?? new Dictionary<string, object>(); }
            catch { return new Dictionary<string, object>(); }
        }

        /// The phone picked a model from its list: {title, file, url, template}. Downloads it if needed, then switches.
        (int, string) UseFromPhone(string input)
        {
            var d = Parse(input);
            string file = d.TryGetValue("file", out var f) ? f as string ?? "" : "";
            string url = d.TryGetValue("url", out var u) ? u as string ?? "" : "";
            // Only a plain .gguf name and an https link: the phone can't point this at other files or places.
            if (file == "" || file != Path.GetFileName(file) || !file.EndsWith(".gguf", StringComparison.OrdinalIgnoreCase)
                || !url.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
                return (400, "{\"error\":\"That model can't be used.\"}");
            // Already have this model in another size (e.g. Q4_K_M from before)? Use that instead of downloading again.
            if (!File.Exists(Path.Combine(ModelsDir, file)))
            {
                string same = Directory.GetFiles(ModelsDir, "*.gguf").Select(Path.GetFileName).FirstOrDefault(x => Base(x) == Base(file));
                if (same != null) file = same;
            }
            string template = d.TryGetValue("template", out var t) ? t as string ?? "" : "";
            if (template != "" && template != "chatml" && template != "llama3" && template != "mistral") template = "";
            string title = d.TryGetValue("title", out var ti) ? ti as string ?? "" : "";
            ui.Post(async _ =>
            {
                if (Cfg.Model != file && previous == null)
                    previous = new Config { Model = Cfg.Model, ModelTitle = Cfg.ModelTitle, ModelUrl = Cfg.ModelUrl, Template = Cfg.Template };
                Cfg.Model = file; Cfg.ModelTitle = title; Cfg.ModelUrl = url; Cfg.Template = template;
                Cfg.Save();
                safeMode = false;
                window.FillModels();
                await StartAsync();
            }, null);
            return (200, "{}");
        }

        /// Engine settings from the phone's Settings › Model: {context, compact, gpu}. Restarts the engine.
        (int, string) SettingsFromPhone(string input)
        {
            var d = Parse(input);
            int context = d.TryGetValue("context", out var c) && c is int ci ? ci : Cfg.Context;
            if (context < 1024 || context > 131072) return (400, "{\"error\":\"Context size out of range.\"}");
            bool compact = d.TryGetValue("compact", out var k) && k is bool kb ? kb : Cfg.Compact;
            bool gpu = d.TryGetValue("gpu", out var g) && g is bool gb ? gb : Cfg.Gpu;
            if (context == Cfg.Context && compact == Cfg.Compact && gpu == Cfg.Gpu) return (200, "{}");
            ui.Post(async _ =>
            {
                Cfg.Context = context; Cfg.Compact = compact; Cfg.Gpu = gpu;
                Cfg.Save();
                if (Cfg.Model != "") await StartAsync();
            }, null);
            return (200, "{}");
        }

        static string Json(string s) => (s ?? "").Replace("\\", "\\\\").Replace("\"", "\\\"");

        // MARK: Helpers

        /// Files in the models folder, newest first (some may be the user's own).
        public string[] OnDisk() => new DirectoryInfo(ModelsDir).GetFiles("*.gguf").OrderByDescending(f => f.LastWriteTime).Select(f => f.Name).ToArray();
        public static string ModelsFolder => ModelsDir;
        public string CurrentTitle => Cfg.Model == "" ? "No model yet" : Title();

        /// Switches from the PC's own window: a file in the models folder, a full path, or a catalog model to download.
        public async Task UseHere(string file)
        {
            if (Cfg.Model != file && previous == null)
                previous = new Config { Model = Cfg.Model, ModelTitle = Cfg.ModelTitle, ModelUrl = Cfg.ModelUrl, Template = Cfg.Template };
            Cfg.Model = file;
            Cfg.ModelTitle = Cfg.ModelUrl = Cfg.Template = "";
            Cfg.Save();
            safeMode = false;
            window.FillModels();
            await StartAsync();
        }

        /// Stops a download and goes back to the model from before.
        public async Task CancelDownload()
        {
            work?.Cancel();
            dlFile = "";
            if (previous != null) { Cfg.Model = previous.Model; Cfg.ModelTitle = previous.ModelTitle; Cfg.ModelUrl = previous.ModelUrl; Cfg.Template = previous.Template; Cfg.Save(); previous = null; }
            window.FillModels();
            SetStatus("Download stopped.");
            if (server == null && Cfg.Model != "") await StartAsync();
            else if (IsReady) SetStatus("Running · " + Title());
        }

        /// A small drawn icon, so nothing extra ships with the exe.
        public static readonly Icon AppIcon = DrawIcon();
        static Icon DrawIcon()
        {
            using (var bmp = new Bitmap(64, 64))
            using (var g = Graphics.FromImage(bmp))
            using (var path = new System.Drawing.Drawing2D.GraphicsPath())
            using (var back = new SolidBrush(Color.FromArgb(255, 59, 92)))
            {
                g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                path.AddArc(2, 2, 32, 32, 180, 90); path.AddArc(30, 2, 32, 32, 270, 90);
                path.AddArc(30, 30, 32, 32, 0, 90); path.AddArc(2, 30, 32, 32, 90, 90); path.CloseFigure();
                g.FillPath(back, path);
                g.FillPolygon(Brushes.White, new[] { new Point(36, 10), new Point(18, 36), new Point(30, 36), new Point(27, 54), new Point(46, 27), new Point(34, 27) });
                return Icon.FromHandle(bmp.GetHicon());
            }
        }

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
}

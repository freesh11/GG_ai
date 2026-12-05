using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace QwenChat
{
    static class Program
    {
        public static readonly string Home =
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "QwenChat");

        [STAThread]
        static void Main()
        {
            using (new Mutex(true, "QwenChat-one-window", out bool first))
            {
                if (!first) { MessageBox.Show("Qwen Chat is already open.", "Qwen Chat"); return; }
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                Directory.CreateDirectory(Home);
                Unpack();
                // WebView2's libraries come out of the exe (see Unpack), so .NET is told where they are.
                AppDomain.CurrentDomain.AssemblyResolve += (s, e) =>
                {
                    string file = Path.Combine(Home, "bin", new AssemblyName(e.Name).Name + ".dll");
                    return File.Exists(file) ? Assembly.LoadFrom(file) : null;
                };
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Run();
            }
        }

        // Separate method so nothing touches WebView2 types before the resolver above is in place.
        [MethodImpl(MethodImplOptions.NoInlining)]
        static void Run() => Application.Run(new ChatWindow());

        /// Writes the embedded chat page (ui/) and WebView2 libraries (bin/) to %LOCALAPPDATA%\QwenChat.
        static void Unpack()
        {
            var asm = Assembly.GetExecutingAssembly();
            foreach (string name in asm.GetManifestResourceNames().Where(n => n.StartsWith("ui/") || n.StartsWith("bin/")))
            {
                string dest = Path.Combine(Home, name.Replace('/', Path.DirectorySeparatorChar));
                Directory.CreateDirectory(Path.GetDirectoryName(dest));
                using (var src = asm.GetManifestResourceStream(name))
                {
                    if (name.StartsWith("bin/") && File.Exists(dest) && new FileInfo(dest).Length == src.Length) continue;
                    using (var f = File.Create(dest)) src.CopyTo(f);
                }
            }
        }
    }

    class ChatWindow : Form
    {
        const int Port = 8780;
        const string EngineName = "QwenChatEngine.exe";
        const string ModelUrl = "https://huggingface.co/unsloth/Qwen3.6-35B-A3B-GGUF/resolve/main/Qwen3.6-35B-A3B-UD-IQ4_XS.gguf";
        const string EngineUrl = "https://github.com/ggml-org/llama.cpp/releases/download/b12774/llama-b12774-bin-win-vulkan-x64.zip";
        // System Helper (the phone's PC app) already has the engine and usually the model: reuse them, no second download.
        static readonly string HelperHome =
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "SystemHelper");
        const string HelperUrl = "http://127.0.0.1:8766/";

        readonly Panel loading = new Panel { Dock = DockStyle.Fill };
        readonly Label status = new Label
        {
            Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleCenter,
            ForeColor = Color.FromArgb(200, 202, 210), Font = new Font("Segoe UI", 12f),
        };
        readonly ProgressBar bar = new ProgressBar { Dock = DockStyle.Bottom, Height = 6, Visible = false, Maximum = 1000 };
        readonly HttpClient http = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        readonly HttpClient quick = new HttpClient { Timeout = TimeSpan.FromSeconds(3) };
        readonly CancellationTokenSource stop = new CancellationTokenSource();
        readonly System.Windows.Forms.Timer lease = new System.Windows.Forms.Timer { Interval = 30_000 };
        Process engine;
        bool closing;

        public ChatWindow()
        {
            Text = "Qwen Chat";
            Size = new Size(1200, 820);
            MinimumSize = new Size(700, 480);
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Color.FromArgb(15, 16, 19);
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }
            loading.Controls.Add(status);
            loading.Controls.Add(bar);
            Controls.Add(loading);
            // System Helper unloads its model while this window is open; the lease runs out on its own if we crash.
            lease.Tick += async (s, e) => await Helper("pause");
            Shown += async (s, e) => await StartAsync();
        }

        void Say(string text) { if (!IsDisposed) status.Text = text; }

        void Fail(string text)
        {
            bar.Visible = false;
            Say(text);
        }

        async Task StartAsync()
        {
            try
            {
                Say("Freeing up your PC…");
                await Helper("pause");
                lease.Start();
                string exe = await Engine();
                string model = await Model();
                // Wait for System Helper's copy of the model to leave memory.
                for (int i = 0; i < 20 && Process.GetProcessesByName("SystemHelperService").Length > 0; i++) await Task.Delay(500);

                Say("Starting Qwen 3.6 35B…");
                foreach (var p in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(EngineName)))
                    try { p.Kill(); p.WaitForExit(3000); } catch { }
                // Same speed setup as the phone's PC mode: experts in RAM, attention + 8-bit cache on the GPU.
                string args = $"-m \"{model}\" --host 127.0.0.1 --port {Port} -c 32768 -np 1 -fa on -ctk q8_0 -ctv q8_0 " +
                              $"--cpu-moe --jinja --path \"{Path.Combine(Program.Home, "ui")}\"";
                var log = new StreamWriter(Path.Combine(Program.Home, "engine-log.txt"), false) { AutoFlush = true };
                engine = new Process
                {
                    StartInfo = new ProcessStartInfo(exe, args)
                    {
                        UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Path.GetDirectoryName(exe),
                        RedirectStandardOutput = true, RedirectStandardError = true,
                    },
                    EnableRaisingEvents = true,
                };
                DataReceivedEventHandler write = (s, e) => { if (e.Data != null) lock (log) log.WriteLine(e.Data); };
                engine.OutputDataReceived += write;
                engine.ErrorDataReceived += write;
                engine.Exited += (s, e) =>
                {
                    if (closing || IsDisposed) return;
                    try { BeginInvoke((Action)(() => Fail("Qwen stopped unexpectedly. Details: " + Path.Combine(Program.Home, "engine-log.txt")))); }
                    catch { } // window already gone
                };
                engine.Start();
                engine.BeginOutputReadLine();
                engine.BeginErrorReadLine();

                while (!engine.HasExited && !closing)
                {
                    try { if ((await quick.GetAsync($"http://127.0.0.1:{Port}/health")).IsSuccessStatusCode) break; } catch { }
                    await Task.Delay(1000);
                }
                if (engine.HasExited || closing) return;
                await ShowChat();
            }
            catch (Exception ex) when (!closing)
            {
                Fail(ex.GetType().Name == "WebView2RuntimeNotFoundException"
                    ? "Qwen Chat needs the Microsoft Edge WebView2 Runtime. Install it from microsoft.com/edge/webview2, then open Qwen Chat again."
                    : "Something went wrong: " + ex.Message);
            }
            catch { }
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        async Task ShowChat()
        {
            Say("Opening chat…");
            Microsoft.Web.WebView2.Core.CoreWebView2Environment.SetLoaderDllFolderPath(Path.Combine(Program.Home, "bin"));
            var env = await Microsoft.Web.WebView2.Core.CoreWebView2Environment.CreateAsync(null, Path.Combine(Program.Home, "webview"));
            var web = new Microsoft.Web.WebView2.WinForms.WebView2 { Dock = DockStyle.Fill, DefaultBackgroundColor = BackColor };
            Controls.Add(web);
            web.BringToFront();
            await web.EnsureCoreWebView2Async(env);
            var core = web.CoreWebView2;
            core.Settings.IsStatusBarEnabled = false;
            core.Settings.AreDefaultContextMenusEnabled = true;
            string home = $"http://127.0.0.1:{Port}/";
            // Links in answers open in your normal browser, not inside the chat window.
            core.NewWindowRequested += (s, e) => { e.Handled = true; Open(e.Uri); };
            core.NavigationStarting += (s, e) => { if (!e.Uri.StartsWith(home)) { e.Cancel = true; Open(e.Uri); } };
            core.Navigate(home + "index.html");
            loading.Visible = false;
        }

        static void Open(string url)
        {
            if (url.StartsWith("http://") || url.StartsWith("https://")) try { Process.Start(url); } catch { }
        }

        /// The llama.cpp engine: System Helper's copy if it has one, otherwise downloaded once.
        async Task<string> Engine()
        {
            string helperDir = Path.Combine(HelperHome, "engine"), mine = Path.Combine(Program.Home, "engine");
            string server = Find(helperDir, "SystemHelperService.exe") ?? Find(helperDir, "llama-server.exe") ?? Find(mine, "llama-server.exe");
            if (server == null)
            {
                Directory.CreateDirectory(mine);
                string zip = Path.Combine(mine, "engine.zip");
                await Download(EngineUrl, zip, "Getting the engine");
                ZipFile.ExtractToDirectory(zip, mine);
                File.Delete(zip);
                server = Find(mine, "llama-server.exe") ?? throw new Exception("The engine download didn't contain llama-server.exe.");
            }
            // Its own name, so it never gets mixed up with System Helper's engine process.
            string exe = Path.Combine(Path.GetDirectoryName(server), EngineName);
            if (!File.Exists(exe) || new FileInfo(exe).Length != new FileInfo(server).Length) File.Copy(server, exe, true);
            return exe;
        }

        static string Find(string dir, string file) =>
            Directory.Exists(dir) ? Directory.GetFiles(dir, file, SearchOption.AllDirectories).FirstOrDefault() : null;

        /// Qwen 3.6 35B-A3B: the one System Helper downloaded for the phone, or downloaded into the same folder.
        async Task<string> Model()
        {
            string dir = Path.Combine(HelperHome, "models");
            Directory.CreateDirectory(dir);
            string have = Directory.GetFiles(dir, "*.gguf")
                .Where(f => Path.GetFileName(f).IndexOf("Qwen3.6-35B-A3B", StringComparison.OrdinalIgnoreCase) >= 0
                            && Path.GetFileName(f).IndexOf("mmproj", StringComparison.OrdinalIgnoreCase) < 0)
                .OrderByDescending(f => new FileInfo(f).Length).FirstOrDefault();
            if (have != null) return have;
            string dest = Path.Combine(dir, "Qwen3.6-35B-A3B-UD-IQ4_XS.gguf");
            await Download(ModelUrl, dest, "Downloading Qwen 3.6 35B (one time)");
            return dest;
        }

        /// Downloads to a .part file and picks up where it left off if the window was closed midway.
        async Task Download(string url, string dest, string what)
        {
            string part = dest + ".part";
            long have = File.Exists(part) ? new FileInfo(part).Length : 0;
            var req = new HttpRequestMessage(HttpMethod.Get, url);
            if (have > 0) req.Headers.Range = new RangeHeaderValue(have, null);
            bar.Visible = true;
            using (var r = await http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, stop.Token))
            {
                if (r.StatusCode != HttpStatusCode.RequestedRangeNotSatisfiable) // 416: the .part is already complete
                {
                    r.EnsureSuccessStatusCode();
                    if (have > 0 && r.StatusCode != HttpStatusCode.PartialContent) have = 0; // server ignored the resume
                    long total = have + (r.Content.Headers.ContentLength ?? 0);
                    using (var src = await r.Content.ReadAsStreamAsync())
                    using (var f = new FileStream(part, have > 0 ? FileMode.Append : FileMode.Create, FileAccess.Write))
                    {
                        var buf = new byte[1 << 20];
                        long done = have;
                        var shown = DateTime.MinValue;
                        int n;
                        while ((n = await src.ReadAsync(buf, 0, buf.Length, stop.Token)) > 0)
                        {
                            await f.WriteAsync(buf, 0, n);
                            done += n;
                            if ((DateTime.Now - shown).TotalMilliseconds < 300 || total <= 0) continue;
                            shown = DateTime.Now;
                            bar.Value = (int)(done * 1000 / total);
                            Say($"{what}\n{done / 1e9:0.0} of {total / 1e9:0.0} GB");
                        }
                    }
                }
            }
            if (File.Exists(dest)) File.Delete(dest);
            File.Move(part, dest);
            bar.Visible = false;
        }

        /// pause/resume System Helper's model (if it's installed and running; only this PC can ask).
        async Task Helper(string what)
        {
            try { using (await quick.PostAsync(HelperUrl + what, new StringContent(""))) { } } catch { }
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            closing = true;
            stop.Cancel();
            lease.Stop();
            try { if (engine != null && !engine.HasExited) { engine.Kill(); engine.WaitForExit(5000); } } catch { }
            try { quick.PostAsync(HelperUrl + "resume", new StringContent("")).Wait(3000); } catch { }
            base.OnFormClosing(e);
        }
    }
}

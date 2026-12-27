// The browser version of the window, served on the phone port: http://this-pc:8766. Same key as the phone.
// The page itself holds no secrets; everything under /web/ needs the key.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

namespace SystemHelper
{
    partial class Helper
    {
        static readonly string WebPage = LoadWebPage();
        static string LoadWebPage()
        {
            using (var r = new StreamReader(typeof(Helper).Assembly.GetManifestResourceStream("web.html"), Encoding.UTF8))
                return r.ReadToEnd();
        }

        /// The Models page, for the window and the web: what's on this PC (the one in use first), then what can be downloaded.
        /// Action is null for the one in use.
        public List<(string file, string title, string note, string action)> Models()
        {
            var list = new List<(string, string, string, string)>();
            string current = Cfg.Model;
            var here = OnDisk().ToList();
            if (current != "" && !here.Contains(current)) here.Insert(0, current); // downloading now, or the user's own file elsewhere
            foreach (var file in here.OrderByDescending(f => f == current))
            {
                var known = Catalog.FirstOrDefault(m => m.File == file) ?? Catalog.FirstOrDefault(m => Base(m.File) == Base(Path.GetFileName(file)));
                string path = Path.IsPathRooted(file) ? file : Path.Combine(ModelsDir, file);
                string size = File.Exists(path) ? $"{new FileInfo(path).Length / 1e9:0.0} GB" : "Downloading";
                list.Add((file, file == current ? CurrentTitle : known?.Title ?? Path.GetFileNameWithoutExtension(file),
                    size + (string.IsNullOrEmpty(known?.Note) ? "" : " · " + known.Note), file == current ? null : "Use"));
            }
            foreach (var m in Catalog.Where(m => m.SizeGB > 0 && !here.Any(f => Base(Path.GetFileName(f)) == Base(m.File))))
                list.Add((m.File, m.Title, $"{m.SizeGB:0.0} GB · {m.Note}", "Download"));
            return list;
        }

        readonly object hardwareLock = new object();
        DateTime hardwareAt;
        object[] hardware = new object[0];

        /// Read at most once a second, however many browsers are asking.
        object[] Meters()
        {
            lock (hardwareLock)
            {
                if ((DateTime.UtcNow - hardwareAt).TotalSeconds < 1) return hardware;
                var list = new List<object>();
                void Add(string name, double share, string value) => list.Add(new { name, share, value });
                var g = Nvidia.Read();
                if (g != null)
                {
                    Add("Graphics memory", g.TotalGB > 0 ? g.UsedGB / g.TotalGB : 0, $"{g.UsedGB:0.0} of {g.TotalGB:0.0} GB");
                    Add("Graphics card", g.Load, $"{g.Name} · {g.Load:P0} · {g.Temp}°C");
                }
                var m = Ram.Read();
                if (m.total > 0)
                {
                    double used = (m.total - m.free) / 1073741824.0, all = m.total / 1073741824.0;
                    Add("Memory", used / all, $"{used:0.0} of {all:0.0} GB");
                }
                double load = Cpu.Load();
                Add("Processor", load, $"{load:P0}");
                hardwareAt = DateTime.UtcNow;
                return hardware = list.ToArray();
            }
        }

        // The browser's prompt writer chat, apart from the window's. A request can take minutes, so it runs here and
        // the page watches it through /web/state.
        Writer webWriter;
        CancellationTokenSource webAsk;
        readonly List<object> webChat = new List<object>();
        string webStep = "";

        void Say(bool you, string text) { lock (webChat) webChat.Add(new { you, text }); }

        bool Ask(string request, bool web)
        {
            lock (webChat)
            {
                if (request == "" || webAsk != null || !IsReady || Tuning) return false;
                if (webWriter == null) webWriter = new Writer(this);
                var cts = webAsk = new CancellationTokenSource();
                var writer = webWriter;
                webStep = "Thinking…";
                Say(true, request);
                _ = Task.Run(async () =>
                {
                    try { Say(false, await writer.Ask(request, web, step => webStep = step, cts.Token)); }
                    catch (OperationCanceledException) { Say(false, "Stopped."); }
                    catch (Exception ex) { Log("Writer: " + ex); Say(false, Describe(ex)); }
                    finally { webAsk = null; }
                });
                return true;
            }
        }

        object WriterState()
        {
            lock (webChat)
                return new
                {
                    standard = Base(Path.GetFileName(Cfg.Model)) == Base(WriterModel), model = WriterModel,
                    downloaded = File.Exists(Path.Combine(ModelsDir, WriterModel)),
                    busy = webAsk != null, step = webStep, chat = webChat.ToArray(),
                };
        }

        (int, string) WebApi(string path, string input)
        {
            var json = new JavaScriptSerializer { MaxJsonLength = int.MaxValue };
            if (path == "/web/state")
            {
                var d = Downloading;
                return (200, json.Serialize(new
                {
                    title = CurrentTitle, model = Cfg.Model, ready = IsReady, status = Status, error = Error, tuning = Tuning,
                    downloading = d.file == "" ? null : new { d.done, d.total },
                    context = Cfg.Context, gpu = Cfg.Gpu, maxSpeed = Cfg.MaxSpeed, maxNote = Cfg.MaxNote, tuneNote = Cfg.TuneNote,
                    write = WriteSpeed, read = ReadSpeedLast, engine = EngineName, threads = Cfg.Threads > 0 ? Cfg.Threads : Cpu.Cores,
                    meters = Meters(), address = Address, key = Cfg.Key, autoStart = Cfg.AutoStart,
                    build = Build, latest = LatestBuild, updating = Updating, screen = Cfg.Screen, screenPort = ScreenPort, writer = WriterState(),
                    models = Models().Select(m => new { m.file, m.title, m.note, m.action }).ToArray(),
                }));
            }
            if (path == "/web/log") return (200, json.Serialize(new { log = LogTail() }));
            if (path != "/web/do") return (404, "{}");

            var p = Parse(input);
            string action = p.TryGetValue("action", out var a) ? a as string ?? "" : "";
            string file = p.TryGetValue("file", out var f) ? f as string ?? "" : "";
            bool on = p.TryGetValue("on", out var o) && o is bool b && b;
            bool busy = Tuning || Downloading.file != "";
            Action run = null;
            switch (action)
            {
                case "restart": if (Cfg.Model != "" && !Tuning) run = () => _ = StartAsync(); break;
                case "cancel": if (Downloading.file != "") run = () => _ = CancelDownload(); break;
                case "tune": if (Cfg.Model != "" && !busy) run = () => _ = TuneAsync(); break;
                case "maxspeed": if (Cfg.Gpu && !Tuning) run = () => { window.ShowMaxSpeed(on); _ = SetMaxSpeed(on); }; break;
                case "autostart": run = () => { SetAutoStart(on); window.ShowAutoStart(on); }; break;
                // Only what the list offers: a browser can't point this at other files.
                case "use": if (Models().Any(m => m.file == file && m.action != null)) run = () => _ = UseHere(file); break;
                case "check": run = () => _ = CheckForUpdate(); break;
                case "update": run = () => _ = UpdateAsync(); break;
                case "ask": if (Ask((p.TryGetValue("request", out var q) ? q as string ?? "" : "").Trim(), p.TryGetValue("web", out var w) && w is bool wb && wb)) run = () => { }; break;
                case "stop": run = () => webAsk?.Cancel(); break;
                case "newchat": lock (webChat) { webAsk?.Cancel(); webWriter = null; webChat.Clear(); } run = () => { }; break;
            }
            if (run == null) return (409, "{\"error\":\"That can't be done right now.\"}");
            ui.Post(_ => run(), null);
            return (200, "{}");
        }

        static string LogTail()
        {
            try
            {
                using (var s = new FileStream(LogPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
                {
                    s.Seek(Math.Max(0, s.Length - 30_000), SeekOrigin.Begin);
                    return new StreamReader(s, Encoding.UTF8).ReadToEnd();
                }
            }
            catch (Exception ex) { return "Couldn't read the log: " + ex.Message; }
        }
    }
}

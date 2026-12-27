// Screen control: see and use this whole PC from a browser at home. Sunshine (a Windows service) captures and
// encodes the screen on the graphics card, Moonlight Web (run by us) serves it to the browser over WebRTC, and
// ViGEmBus gives Sunshine a virtual controller. Set up once from the window; all three are pinned and checked.
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace SystemHelper
{
    partial class Helper
    {
        public const int ScreenPort = 8443;
        const string ScreenExe = "SystemHelperScreen.exe";
        static readonly string ScreenDir = Path.Combine(Home, "screen");
        static readonly string ScreenApp = Path.Combine(ScreenDir, "package");

        public string ScreenStatus { get; private set; } = "";
        public volatile bool ScreenBusy;
        public string ScreenAddress => $"https://{LanIP()}:{ScreenPort}";
        Process screen;
        int screenRestarts;

        void SetScreenStatus(string s)
        {
            ScreenStatus = s;
            ui.Post(_ => StatusChanged?.Invoke(), null);
        }

        /// Asks Windows for permission once, then does everything else by itself.
        public async Task SetUpScreenAsync()
        {
            if (ScreenBusy) return;
            ScreenBusy = true;
            string script = Path.Combine(ScreenDir, "setup.cmd");
            try
            {
                Cfg.Screen = false;
                StopScreen();
                Directory.CreateDirectory(ScreenDir);
                SetScreenStatus("Downloading (about 55 MB)…");
                string zip = await Fetch("https://github.com/MrCreativ3001/moonlight-web-stream/releases/download/v3.1.1/moonlight-web-x86_64-pc-windows-gnu.zip",
                    "moonlight-web.zip", "12cfba6017092bae179c90f2e6dd41c4509d0ee2a05af378bb7579a0b6f16a29");
                string sunshine = await Fetch("https://github.com/LizardByte/Sunshine/releases/download/v2026.914.233613/Sunshine-Windows-AMD64-installer.msi",
                    "sunshine.msi", "1d7fed8beecd5889dc7ff14cf9f42d6d38f37c3066c13c6c2a5f4e91847e0ccf");
                string pad = await Fetch("https://github.com/nefarius/ViGEmBus/releases/download/v1.22.0/ViGEmBus_1.22.0_x64_x86_arm64.exe",
                    "vigembus.exe", "89220a7865076b342892f98865f3499fb7c4cfd673159e89d352c360fd014c6a");

                if (Directory.Exists(ScreenApp)) Directory.Delete(ScreenApp, true);
                ZipFile.ExtractToDirectory(zip, ScreenDir);
                string exe = Path.Combine(ScreenApp, ScreenExe);
                File.Move(Path.Combine(ScreenApp, "web-server.exe"), exe);
                Directory.CreateDirectory(Path.Combine(ScreenApp, "server"));
                ScreenPairing.WriteCertificate(Path.Combine(ScreenApp, "server", "cert.pem"), Path.Combine(ScreenApp, "server", "key.pem"), Environment.MachineName, LanIP());

                string password = NewKey() + NewKey(), sunshinePassword = NewKey() + NewKey();
                // A new Sunshine password each setup, used only to pair; its web page is limited to this PC.
                File.WriteAllText(script, string.Join("\r\n",
                    "@echo off",
                    "chcp 65001 >nul",
                    "set \"SUN=%ProgramFiles%\\Sunshine\"",
                    $"if not exist \"%SUN%\\sunshine.exe\" start /wait \"\" msiexec /i \"{sunshine}\" /qn /norestart",
                    "if not exist \"%SUN%\\sunshine.exe\" exit /b 1",
                    $"sc query ViGEmBus >nul 2>&1 || start /wait \"\" \"{pad}\" /exenoui /qn /norestart",
                    "if not exist \"%SUN%\\config\" mkdir \"%SUN%\\config\"",
                    "findstr /b \"origin_web_ui_allowed\" \"%SUN%\\config\\sunshine.conf\" >nul 2>&1 || (echo.& echo origin_web_ui_allowed = pc)>>\"%SUN%\\config\\sunshine.conf\"",
                    $"\"%SUN%\\sunshine.exe\" --creds systemhelper {sunshinePassword} || exit /b 2",
                    "net stop SunshineService >nul 2>&1",
                    "net start SunshineService >nul || exit /b 3",
                    "netsh advfirewall firewall delete rule name=\"System Helper screen\" >nul 2>&1",
                    $"netsh advfirewall firewall add rule name=\"System Helper screen\" dir=in action=allow program=\"{exe}\" remoteip=localsubnet profile=any >nul || exit /b 4",
                    "exit /b 0", ""), new UTF8Encoding(false));

                SetScreenStatus("Choose Yes when Windows asks. Installing takes a minute or two…");
                Process install;
                try { install = Process.Start(new ProcessStartInfo("cmd.exe", "/c \"\"" + script + "\"\"") { Verb = "runas", UseShellExecute = true, WindowStyle = ProcessWindowStyle.Hidden }); }
                catch (Win32Exception) { throw new Exception("Windows permission wasn't given."); }
                await Task.Run(() => install.WaitForExit());
                if (install.ExitCode != 0)
                    throw new Exception(new[] { "Sunshine didn't install", "Sunshine wouldn't take a password", "the Sunshine service didn't start", "the firewall rule wasn't added" }
                        .ElementAtOrDefault(install.ExitCode - 1) ?? "the installer failed (" + install.ExitCode + ")");

                SetScreenStatus("Connecting the parts…");
                File.Delete(Path.Combine(ScreenApp, "server", "data.json"));
                StartScreen(setup: true);
                using (var limit = new CancellationTokenSource(TimeSpan.FromMinutes(3)))
                    await ScreenPairing.Pair($"https://127.0.0.1:{ScreenPort}", "https://127.0.0.1:47990", password, "systemhelper", sunshinePassword, limit.Token);
                StopScreen();

                Cfg.Screen = true;
                Cfg.ScreenPassword = password;
                Cfg.Save();
                StartScreen();
                SetScreenStatus("");
            }
            catch (Exception ex)
            {
                StopScreen();
                Log("Screen setup failed: " + ex);
                SetScreenStatus("Setup failed: " + Describe(ex));
            }
            finally
            {
                try { File.Delete(script); } catch { }
                ScreenBusy = false;
                SetScreenStatus(ScreenStatus);
            }
        }

        /// These get run as administrator, so only the exact files tested with this build are accepted.
        async Task<string> Fetch(string url, string name, string sha256)
        {
            string path = Path.Combine(ScreenDir, name);
            bool Good()
            {
                if (!File.Exists(path)) return false;
                using (var f = File.OpenRead(path))
                using (var sha = SHA256.Create())
                    return BitConverter.ToString(sha.ComputeHash(f)).Replace("-", "").Equals(sha256, StringComparison.OrdinalIgnoreCase);
            }
            if (Good()) return path;
            await Download(url, path, "Screen control", CancellationToken.None, track: false);
            if (Good()) return path;
            File.Delete(path);
            throw new Exception(name + " didn't download correctly.");
        }

        public void TurnOffScreen()
        {
            Cfg.Screen = false;
            Cfg.Save();
            StopScreen();
            SetScreenStatus("");
        }

        void StartScreen(bool setup = false)
        {
            string exe = Path.Combine(ScreenApp, ScreenExe);
            if (!File.Exists(exe)) { SetScreenStatus("Screen control files are missing. Set it up again."); return; }
            StopScreen();
            try
            {
                File.WriteAllText(Path.Combine(ScreenApp, "server", "config.json"), ScreenPairing.Settings(setup, ScreenPort));
                var p = new Process
                {
                    StartInfo = new ProcessStartInfo(exe, "-c server/config.json") { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = ScreenApp },
                    EnableRaisingEvents = true,
                };
                p.Exited += (s, e) => ui.Post(async _ =>
                {
                    if (quitting || p != screen || !Cfg.Screen) return; // stopped on purpose
                    screen = null;
                    Log("Screen control stopped by itself");
                    if (++screenRestarts > 3) { SetScreenStatus("Screen control keeps stopping. Set it up again."); return; }
                    await Task.Delay(5000);
                    if (screen == null && !quitting && Cfg.Screen && !ScreenBusy) StartScreen();
                }, null);
                p.Start();
                FullSpeed(p);
                screen = p;
            }
            catch (Exception ex) { Log("Screen control didn't start: " + ex); SetScreenStatus("Screen control didn't start: " + ex.Message); }
        }

        void StopScreen()
        {
            screen = null;
            foreach (var p in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(ScreenExe)))
                try { p.Kill(); p.WaitForExit(3000); } catch { }
        }
    }
}

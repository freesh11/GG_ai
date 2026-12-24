// What this PC has and how busy it is: CPU cores, memory and the NVIDIA card.
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;

namespace SystemHelper
{
    static class Cpu
    {
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetLogicalProcessorInformationEx(int kind, IntPtr buffer, ref int length);
        [DllImport("kernel32.dll")] static extern bool GetSystemTimes(out long idle, out long kernel, out long user);

        /// All physical cores, and just the fast ones (same number on CPUs without efficiency cores).
        public static readonly int Cores, FastCores;

        static Cpu()
        {
            Cores = FastCores = Math.Max(1, Environment.ProcessorCount);
            int length = 0;
            GetLogicalProcessorInformationEx(0, IntPtr.Zero, ref length); // 0 = one entry per core
            if (length <= 0) return;
            var buffer = Marshal.AllocHGlobal(length);
            try
            {
                if (!GetLogicalProcessorInformationEx(0, buffer, ref length)) return;
                int total = 0, top = 0; byte best = 0;
                for (int at = 0; at < length; at += Marshal.ReadInt32(buffer, at + 4))
                {
                    byte speed = Marshal.ReadByte(buffer, at + 9); // EfficiencyClass: higher is faster
                    total++;
                    if (speed > best) { best = speed; top = 0; }
                    if (speed == best) top++;
                }
                if (total > 0) { Cores = total; FastCores = top; }
            }
            finally { Marshal.FreeHGlobal(buffer); }
        }

        static long lastIdle, lastTotal;
        /// Share of the CPU in use since the last call, 0 to 1.
        public static double Load()
        {
            if (!GetSystemTimes(out long idle, out long kernel, out long user)) return 0;
            long total = kernel + user, dt = total - lastTotal, di = idle - lastIdle;
            lastTotal = total; lastIdle = idle;
            return dt <= 0 ? 0 : Math.Max(0, Math.Min(1, 1 - (double)di / dt));
        }
    }

    static class Ram
    {
        [StructLayout(LayoutKind.Sequential)]
        struct Status { public uint Length, Load; public ulong Total, Free, PageTotal, PageFree, VirtualTotal, VirtualFree, Extended; }
        [DllImport("kernel32.dll")] static extern bool GlobalMemoryStatusEx(ref Status s);

        public static (ulong total, ulong free) Read()
        {
            var s = new Status { Length = (uint)Marshal.SizeOf(typeof(Status)) };
            return GlobalMemoryStatusEx(ref s) ? (s.Total, s.Free) : (0UL, 0UL);
        }
    }

    /// Reads the card through nvidia-smi, which comes with every NVIDIA driver.
    static class Nvidia
    {
        static readonly string Tool = Path.Combine(Environment.SystemDirectory, "nvidia-smi.exe");
        public static bool Present => File.Exists(Tool);

        public class State { public string Name; public double Load, UsedGB, TotalGB; public int Temp; }

        public static State Read()
        {
            if (!Present) return null;
            try
            {
                using (var p = Process.Start(new ProcessStartInfo(Tool, "--query-gpu=name,utilization.gpu,memory.used,memory.total,temperature.gpu --format=csv,noheader,nounits")
                    { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true }))
                {
                    string line = p.StandardOutput.ReadLine();
                    if (!p.WaitForExit(3000)) { p.Kill(); return null; }
                    var f = (line ?? "").Split(',');
                    if (f.Length < 5) return null;
                    double N(int i) => double.TryParse(f[i].Trim(), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out double v) ? v : 0;
                    return new State { Name = f[0].Trim().Replace("NVIDIA GeForce ", ""), Load = N(1) / 100, UsedGB = N(2) / 1024, TotalGB = N(3) / 1024, Temp = (int)N(4) };
                }
            }
            catch { return null; }
        }
    }
}

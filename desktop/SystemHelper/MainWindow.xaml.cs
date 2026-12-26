// The window: Home (status, speed, hardware), Models, Phone and Settings.
using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace SystemHelper
{
    public partial class MainWindow : Window
    {
        readonly Helper helper;
        readonly DispatcherTimer tick = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        readonly (Grid row, TextBlock value, ProgressBar bar) gpuMemory, gpuLoad, ram, cpu;
        bool reading;

        static readonly Brush Good = Paint("#4ADE80"), Busy = Paint("#FBBF24"), Bad = Paint("#F87171"), Dim = Paint("#A3A3B3");
        static Brush Paint(string hex) { var b = (Brush)new BrushConverter().ConvertFromString(hex); b.Freeze(); return b; }

        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

        internal MainWindow(Helper helper)
        {
            this.helper = helper;
            InitializeComponent();
            Icon = Imaging.CreateBitmapSourceFromHIcon(Helper.AppIcon.Handle, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
            gpuMemory = Meter("Graphics memory");
            gpuLoad = Meter("Graphics card");
            ram = Meter("Memory");
            cpu = Meter("Processor");
            gpuMemory.row.Visibility = gpuLoad.row.Visibility = Visibility.Collapsed; // until an NVIDIA card answers
            AutoStart.IsChecked = helper.Cfg.AutoStart;
            MaxSpeed.IsChecked = helper.Cfg.MaxSpeed;
            helper.StatusChanged += Refresh;
            tick.Tick += (s, e) => { Refresh(); ReadHardware(); };
            IsVisibleChanged += (s, e) =>
            {
                helper.PairingOpen = IsVisible;
                tick.IsEnabled = IsVisible; // costs nothing while hidden
                if (IsVisible) { FillModels(); ReadHardware(); }
            };
            SourceInitialized += (s, e) =>
            {
                var handle = new WindowInteropHelper(this).Handle;
                int on = 1, caption = 0x0F0B0B; // dark title bar, then (Windows 11) the window's own colour, as BGR
                try { DwmSetWindowAttribute(handle, 20, ref on, 4); DwmSetWindowAttribute(handle, 35, ref caption, 4); } catch { }
            };
            Closing += (s, e) =>
            {
                if (helper.Quitting) return;
                e.Cancel = true; // closing the window keeps it running in the tray
                Hide();
                helper.WindowHidden();
            };
        }

        (Grid, TextBlock, ProgressBar) Meter(string name)
        {
            var row = new Grid { Margin = new Thickness(0, Meters.Children.Count == 0 ? 0 : 14, 0, 0) };
            row.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            row.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var value = new TextBlock { HorizontalAlignment = HorizontalAlignment.Right, Foreground = Dim, FontSize = 13 };
            var bar = new ProgressBar { Margin = new Thickness(0, 8, 0, 0) };
            Grid.SetRow(bar, 1);
            row.Children.Add(new TextBlock { Text = name, FontWeight = FontWeights.SemiBold });
            row.Children.Add(value);
            row.Children.Add(bar);
            Meters.Children.Add(row);
            return (row, value, bar);
        }

        void Navigate(object sender, RoutedEventArgs e)
        {
            if (PageSettings == null) return; // still loading the window
            PageHome.Visibility = NavHome.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
            PageModels.Visibility = NavModels.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
            PagePhone.Visibility = NavPhone.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
            PageSettings.Visibility = NavSettings.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
            Scroller.ScrollToTop();
            if (NavModels.IsChecked == true) FillModels();
        }

        // MARK: Live state

        void Refresh()
        {
            var d = helper.Downloading;
            bool downloading = d.file != "", bad = helper.Error != "" || helper.Status.StartsWith("Problem") || helper.Status.StartsWith("Update failed") || helper.Status.StartsWith("The engine keeps");
            bool ready = helper.IsReady && !helper.Tuning;
            string state = bad ? "Problem" : helper.Tuning ? "Tuning" : downloading ? "Downloading" : ready ? "Running" : helper.Cfg.Model == "" ? "Choose a model" : "Getting ready";
            Dot.Fill = SideDot.Fill = bad ? Bad : ready && !downloading ? Good : Busy;
            StateText.Text = SideText.Text = state;
            ModelText.Text = helper.CurrentTitle;
            DetailText.Text = ready && !bad && !downloading ? $"Your phone can chat with it. Remembers up to {helper.Cfg.Context:N0} tokens of chat." : helper.Status;

            ProgressBox.Visibility = CancelButton.Visibility = downloading ? Visibility.Visible : Visibility.Collapsed;
            if (downloading)
            {
                Progress.Value = d.total > 0 ? Math.Min(1, (double)d.done / d.total) : 0;
                ProgressText.Text = d.total > 0 ? $"{d.done / 1e9:0.0} of {d.total / 1e9:0.0} GB" : $"{d.done / 1e9:0.0} GB";
            }
            RestartButton.IsEnabled = helper.Cfg.Model != "" && !helper.Tuning;

            if (helper.WriteSpeed > 0) { WriteText.Text = $"{helper.WriteSpeed:0.0}"; WriteSub.Text = "tokens a second"; }
            if (helper.ReadSpeedLast > 0) ReadText.Text = $"{helper.ReadSpeedLast:0}";
            EngineText.Text = helper.EngineName;
            EngineSub.Text = (helper.Cfg.Threads > 0 ? helper.Cfg.Threads : Cpu.Cores) + " CPU threads";

            TuneButton.IsEnabled = !helper.Tuning && helper.Cfg.Model != "" && !downloading;
            TuneText.Text = helper.Tuning && downloading ? "Getting the engine made for NVIDIA cards to compare. You can keep chatting."
                : helper.Tuning ? "Measuring. Chats pause for a few minutes, then start again by themselves."
                : helper.Cfg.TuneNote != "" ? "Last result: " + helper.Cfg.TuneNote + "."
                : "Finds the fastest engine and thread count for this PC. It doesn't change the model or how it replies. Takes a few minutes, and also runs by itself once when the PC is idle.";

            MaxSpeed.IsEnabled = !helper.Tuning && helper.Cfg.Gpu;
            MaxText.Text = "Gives your chat model the whole graphics card. The scene and mood notes then run on the processor, so they can miss a reply when you answer very quickly."
                + (helper.Cfg.MaxNote != "" ? " Measured: " + helper.Cfg.MaxNote + "." : "");

            AddressText.Text = helper.Address;
            KeyText.Text = helper.Cfg.Key;
            bool newer = Helper.Build > 0 && helper.LatestBuild > Helper.Build;
            UpdateButton.Content = newer ? "Update now" : "Check";
            UpdateButton.IsEnabled = !helper.Updating;
            UpdateText.Text = helper.Updating ? "Updating. System Helper restarts by itself."
                : Helper.Build == 0 ? "Development build."
                : newer ? $"Build {helper.LatestBuild} is out. You have {Helper.Build}." : $"You have the newest build ({Helper.Build}).";
        }

        async void ReadHardware()
        {
            if (reading) return;
            reading = true;
            try
            {
                var g = await Task.Run(() => Nvidia.Read());
                if (g != null)
                {
                    gpuMemory.row.Visibility = gpuLoad.row.Visibility = Visibility.Visible;
                    ram.row.Margin = new Thickness(0, 14, 0, 0);
                    gpuMemory.bar.Value = g.TotalGB > 0 ? g.UsedGB / g.TotalGB : 0;
                    gpuMemory.value.Text = $"{g.UsedGB:0.0} of {g.TotalGB:0.0} GB";
                    gpuLoad.bar.Value = g.Load;
                    gpuLoad.value.Text = $"{g.Name} · {g.Load:P0} · {g.Temp}°C";
                }
                else if (gpuMemory.row.Visibility != Visibility.Visible) ram.row.Margin = new Thickness(0);
                var m = Ram.Read();
                if (m.total > 0)
                {
                    double used = (m.total - m.free) / 1073741824.0, all = m.total / 1073741824.0;
                    ram.bar.Value = used / all;
                    ram.value.Text = $"{used:0.0} of {all:0.0} GB";
                }
                double load = Cpu.Load();
                cpu.bar.Value = load;
                cpu.value.Text = $"{load:P0}";
            }
            finally { reading = false; }
        }

        // MARK: Models

        /// Also called when the phone switches the model.
        public void FillModels()
        {
            ModelList.Children.Clear();
            string current = helper.Cfg.Model;
            var files = helper.OnDisk();
            var here = files.ToList();
            if (current != "" && !here.Contains(current)) here.Insert(0, current); // downloading now, or the user's own file elsewhere
            foreach (var file in here.OrderByDescending(f => f == current))
            {
                var known = Helper.Catalog.FirstOrDefault(m => m.File == file) ?? Helper.Catalog.FirstOrDefault(m => Helper.Base(m.File) == Helper.Base(Path.GetFileName(file)));
                string path = Path.IsPathRooted(file) ? file : Path.Combine(Helper.ModelsFolder, file);
                string size = File.Exists(path) ? $"{new FileInfo(path).Length / 1e9:0.0} GB" : "Downloading";
                AddModel(file == current ? helper.CurrentTitle : known?.Title ?? Path.GetFileNameWithoutExtension(file),
                         size + (string.IsNullOrEmpty(known?.Note) ? "" : " · " + known.Note), file == current ? null : "Use", file);
            }
            foreach (var m in Helper.Catalog.Where(m => m.SizeGB > 0 && !here.Any(f => Helper.Base(Path.GetFileName(f)) == Helper.Base(m.File))))
                AddModel(m.Title, $"{m.SizeGB:0.0} GB · {m.Note}", "Download", m.File);
            Refresh();
        }

        void AddModel(string title, string note, string action, string file)
        {
            var text = new StackPanel();
            text.Children.Add(new TextBlock { Text = title, Style = (Style)FindResource("H2"), TextWrapping = TextWrapping.Wrap });
            text.Children.Add(new TextBlock { Text = note, Style = (Style)FindResource("Small"), Margin = new Thickness(0, 4, 0, 0) });
            var row = new DockPanel();
            FrameworkElement right;
            if (action == null) right = new TextBlock { Text = "In use", Foreground = Good, FontWeight = FontWeights.SemiBold };
            else
            {
                var b = new Button { Content = action, Style = (Style)FindResource(action == "Use" ? "Primary" : "Plain") };
                System.Windows.Automation.AutomationProperties.SetName(b, action + " " + title);
                b.Click += async (s, e) => { NavHome.IsChecked = true; await helper.UseHere(file); };
                right = b;
            }
            right.VerticalAlignment = VerticalAlignment.Center;
            right.Margin = new Thickness(16, 0, 0, 0);
            DockPanel.SetDock(right, Dock.Right);
            row.Children.Add(right);
            row.Children.Add(text);
            ModelList.Children.Add(new Border { Style = (Style)FindResource("CardBox"), Child = row });
        }

        async void AddOwn(object sender, RoutedEventArgs e)
        {
            var d = new Microsoft.Win32.OpenFileDialog { Filter = "GGUF models (*.gguf)|*.gguf", Title = "Choose a model" };
            if (d.ShowDialog(this) != true) return;
            NavHome.IsChecked = true;
            await helper.UseHere(d.FileName);
        }

        void OpenFolder(object sender, RoutedEventArgs e) => Process.Start("explorer.exe", "\"" + Helper.ModelsFolder + "\"");

        // MARK: Buttons

        async void Restart(object sender, RoutedEventArgs e) => await helper.StartAsync();
        async void CancelDownload(object sender, RoutedEventArgs e) => await helper.CancelDownload();
        async void Tune(object sender, RoutedEventArgs e) => await helper.TuneAsync();
        async void ToggleMaxSpeed(object sender, RoutedEventArgs e) => await helper.SetMaxSpeed(MaxSpeed.IsChecked == true);
        void Firewall(object sender, RoutedEventArgs e) => helper.AllowThroughFirewall();
        void ToggleAutoStart(object sender, RoutedEventArgs e) => helper.SetAutoStart(AutoStart.IsChecked == true);
        void OpenLog(object sender, RoutedEventArgs e) { if (File.Exists(Helper.LogPath)) Process.Start("notepad.exe", "\"" + Helper.LogPath + "\""); }

        async void Copy(object sender, RoutedEventArgs e)
        {
            var b = (Button)sender;
            try { Clipboard.SetDataObject(b == CopyKey ? KeyText.Text : AddressText.Text, true); } catch { return; } // another program holds the clipboard
            b.Content = "Copied";
            await Task.Delay(1200);
            b.Content = "Copy";
        }

        async void UpdateClick(object sender, RoutedEventArgs e)
        {
            if (Helper.Build > 0 && helper.LatestBuild > Helper.Build) { await helper.UpdateAsync(); return; }
            UpdateText.Text = "Checking…";
            await helper.CheckForUpdate();
            Refresh();
        }
    }
}

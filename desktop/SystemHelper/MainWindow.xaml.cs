// The window: Home (status, speed, hardware), Models, Phone and Settings.
using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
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
            PageWriter.Visibility = NavWriter.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
            PagePhone.Visibility = NavPhone.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
            PageScreen.Visibility = NavScreen.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
            PageSettings.Visibility = NavSettings.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
            Scroller.ScrollToTop();
            if (NavModels.IsChecked == true) FillModels();
            if (NavWriter.IsChecked == true) Refresh();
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

            bool standard = Helper.Base(Path.GetFileName(helper.Cfg.Model)) == Helper.Base(Helper.WriterModel);
            WriterModelCard.Visibility = standard ? Visibility.Collapsed : Visibility.Visible;
            WriterModelButton.Content = File.Exists(Path.Combine(Helper.ModelsFolder, Helper.WriterModel)) ? "Use it" : "Download (19.3 GB)";
            WriterModelButton.IsEnabled = !helper.Tuning && !downloading && writing == null;
            SendButton.IsEnabled = writing == null && helper.IsReady && !helper.Tuning;
            if (writing != null) WriterStatus.Text = $"{doing} {(DateTime.Now - started).TotalSeconds:0} s";

            AddressText.Text = helper.Address;
            WebText.Text = "http://" + helper.Address.Split(':')[0] + ":" + Helper.FinderPort;
            KeyText.Text = helper.Cfg.Key;
            bool screenOn = helper.Cfg.Screen;
            ScreenText.Text = helper.ScreenStatus != "" ? helper.ScreenStatus : screenOn ? "On." : "Off.";
            ScreenSetUp.Content = screenOn ? "Set up again" : "Set up";
            ScreenSetUp.IsEnabled = !helper.ScreenBusy;
            ScreenOff.Visibility = ScreenSignIn.Visibility = screenOn ? Visibility.Visible : Visibility.Collapsed;
            if (screenOn) { ScreenAddressText.Text = helper.ScreenAddress; ScreenPasswordText.Text = helper.Cfg.ScreenPassword; }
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

        /// The web page changed a switch.
        public void ShowMaxSpeed(bool on) => MaxSpeed.IsChecked = on;
        public void ShowAutoStart(bool on) => AutoStart.IsChecked = on;

        // MARK: Models

        /// Also called when the phone switches the model.
        public void FillModels()
        {
            ModelList.Children.Clear();
            foreach (var m in helper.Models()) AddModel(m.title, m.note, m.action, m.file);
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

        // MARK: Prompt writer

        Writer writer;
        CancellationTokenSource writing;
        DateTime started;
        string doing = "";

        async void UseWriterModel(object sender, RoutedEventArgs e) => await helper.UseHere(Helper.WriterModel);

        void RequestKey(object sender, KeyEventArgs e)
        {
            if (e.Key != Key.Enter || Keyboard.Modifiers != ModifierKeys.Control) return;
            e.Handled = true;
            if (SendButton.IsEnabled) Send(sender, e);
        }

        async void Send(object sender, RoutedEventArgs e)
        {
            string request = Request.Text.Trim();
            if (request == "" || writing != null) return;
            if (writer == null) writer = new Writer(helper);
            var cts = writing = new CancellationTokenSource();
            helper.Writing = true;
            started = DateTime.Now;
            doing = "Thinking…";
            Request.Text = "";
            StopButton.Visibility = Visibility.Visible;
            SendButton.Visibility = Visibility.Collapsed;
            var turn = new StackPanel();
            turn.Children.Add(new TextBlock { Text = request, TextWrapping = TextWrapping.Wrap, FontWeight = FontWeights.SemiBold });
            Chat.Children.Add(new Border { Style = (Style)FindResource("CardBox"), Child = turn });
            Refresh();
            try
            {
                string answer = await writer.Ask(request, SearchWeb.IsChecked == true, step =>
                {
                    doing = step.Length > 90 ? step.Substring(0, 90) + "…" : step;
                    turn.Children.Add(new TextBlock { Text = step, Style = (Style)FindResource("Small"), Margin = new Thickness(0, 4, 0, 0) });
                    Scroller.ScrollToEnd();
                }, cts.Token);
                turn.Children.Add(new TextBox
                {
                    Text = answer, IsReadOnly = true, TextWrapping = TextWrapping.Wrap, BorderThickness = new Thickness(0),
                    Background = Brushes.Transparent, Foreground = Foreground, Margin = new Thickness(0, 12, 0, 0),
                });
                // A written prompt comes in a code block: Copy takes just that.
                var block = Regex.Match(answer, @"```[^\n]*\n(.*?)\n?```", RegexOptions.Singleline);
                var copy = new Button { Content = "Copy", Style = (Style)FindResource("Plain"), HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 12, 0, 0) };
                copy.Click += (s, a) =>
                {
                    try { Clipboard.SetDataObject(block.Success ? block.Groups[1].Value : answer, true); copy.Content = "Copied"; }
                    catch { } // another program holds the clipboard
                };
                turn.Children.Add(copy);
                WriterStatus.Text = "Done. Ctrl+Enter sends.";
            }
            catch (Exception ex)
            {
                bool stopped = cts.IsCancellationRequested;
                if (!stopped) Helper.Log("Writer: " + ex);
                turn.Children.Add(new TextBlock { Text = stopped ? "Stopped." : ex.Message, Style = (Style)FindResource("Small"), Margin = new Thickness(0, 8, 0, 0) });
                if (Request.Text == "") Request.Text = request; // so it isn't lost
                WriterStatus.Text = "Ctrl+Enter sends.";
            }
            finally
            {
                writing = null;
                helper.Writing = false;
                StopButton.Visibility = Visibility.Collapsed;
                SendButton.Visibility = Visibility.Visible;
                Refresh();
            }
            Scroller.ScrollToEnd();
        }

        void StopWriting(object sender, RoutedEventArgs e) => writing?.Cancel();

        void NewChat(object sender, RoutedEventArgs e)
        {
            writing?.Cancel();
            writer = null;
            Chat.Children.Clear();
        }

        // MARK: Buttons

        async void Restart(object sender, RoutedEventArgs e) => await helper.StartAsync();
        async void CancelDownload(object sender, RoutedEventArgs e) => await helper.CancelDownload();
        async void Tune(object sender, RoutedEventArgs e) => await helper.TuneAsync();
        async void ToggleMaxSpeed(object sender, RoutedEventArgs e) => await helper.SetMaxSpeed(MaxSpeed.IsChecked == true);
        void Firewall(object sender, RoutedEventArgs e) => helper.AllowThroughFirewall();
        async void SetUpScreen(object sender, RoutedEventArgs e) => await helper.SetUpScreenAsync();
        void TurnOffScreen(object sender, RoutedEventArgs e) => helper.TurnOffScreen();
        void ToggleAutoStart(object sender, RoutedEventArgs e) => helper.SetAutoStart(AutoStart.IsChecked == true);
        void OpenLog(object sender, RoutedEventArgs e) { if (File.Exists(Helper.LogPath)) Process.Start("notepad.exe", "\"" + Helper.LogPath + "\""); }

        async void Copy(object sender, RoutedEventArgs e)
        {
            var b = (Button)sender;
            try { Clipboard.SetDataObject(b == CopyKey ? KeyText.Text : b == CopyScreen ? ScreenPasswordText.Text : AddressText.Text, true); } catch { return; } // another program holds the clipboard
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

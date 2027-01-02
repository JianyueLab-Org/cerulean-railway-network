using System;
using System.IO;
using System.Net.WebSockets;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Markup;

namespace Crn.Driver
{
    internal sealed class App
    {
        private readonly Window window;
        private CancellationTokenSource cancel;
        private volatile bool render;

        private T Part<T>(string name) where T : FrameworkElement { return (T)window.FindName(name); }
        private TextBlock Status { get { return Part<TextBlock>("Status"); } }

        private App()
        {
            using (var stream = typeof(App).Assembly.GetManifestResourceStream("Window.xaml"))
                window = (Window)XamlReader.Load(stream);
            var routes = Part<ComboBox>("RoutePicker");
            routes.ItemsSource = Catalog.Scenes;
            routes.SelectionChanged += delegate {
                var scene = routes.SelectedItem as Scene;
                Part<TextBlock>("SceneTitle").Text = scene == null ? "" : scene.Name;
            };
            routes.SelectedIndex = 0;
            var folder = Part<TextBox>("Folder");
            foreach (var drive in DriveInfo.GetDrives()) {
                if (drive.DriveType != DriveType.Fixed) continue;
                foreach (var library in new [] {"Steam", "SteamLibrary", @"Program Files (x86)\Steam"}) {
                    var candidate = Path.Combine(drive.Name, library,
                        @"steamapps\common\Train Sim World 7\WindowsNoEditor\TS2Prototype\Binaries\Win64\ue4ss\Mods\CRNCollector");
                    if (Directory.Exists(candidate)) folder.Text = candidate;
                }
            }
            Part<Button>("Browse").Click += delegate {
                using (var dialog = new System.Windows.Forms.FolderBrowserDialog { ShowNewFolderButton = false,
                    Description = "选择游戏 Mods 下的 CRNCollector 文件夹", SelectedPath = folder.Text }) {
                    if (dialog.ShowDialog() == System.Windows.Forms.DialogResult.OK) folder.Text = dialog.SelectedPath;
                }
            };
            var register = Part<CheckBox>("Register");
            register.Checked += delegate { Part<StackPanel>("InvitePane").Visibility = Visibility.Visible; };
            register.Unchecked += delegate { Part<StackPanel>("InvitePane").Visibility = Visibility.Collapsed; };
            var display = Part<CheckBox>("Render");
            display.Checked += delegate { render = true; };
            display.Unchecked += delegate { render = false; };
            Part<Button>("Connect").Click += Connect;
            window.Closing += delegate { if (cancel != null) cancel.Cancel(); };
        }

        private void Report(Session session)
        {
            var status = session.Status();
            var summary = String.Format("在线 {0}     列车 {1}     设备 {2}",session.Users,session.Trains,session.Devices);
            var roster = session.Roster();
            window.Dispatcher.InvokeAsync(() => {
                if (cancel == null || cancel.IsCancellationRequested) return;
                Status.Text = "#" + session.User + "    " + status;
                Part<TextBlock>("Summary").Text = summary;
                Part<TextBlock>("Roster").Text = roster;
            });
        }

        private static string Failure(Exception error)
        {
            switch (error.Message) {
                case "AUTH_FAILED": return "邮箱或密码错误";
                case "INVALID_INVITE": return "邀请码无效";
                case "ALREADY_REGISTERED": return "邮箱已注册，请取消首次注册再登录";
                case "SESSION_REPLACED": return "账号已在另一处连接";
                case "CLIENT_OR_SCENE_MISMATCH": return "请检查邮箱、客户端版本及场景";
                case "RATE_LIMIT": return "连接过于频繁，请稍后再试";
            }
            if (error is WebSocketException || error is IOException) return "连接中断，请检查服务器地址、网络和证书";
            if (error is UnauthorizedAccessException) return "CRNCollector 目录不可写";
            return "未连接：" + error.Message;
        }

        private async void Connect(object sender, RoutedEventArgs args)
        {
            if (cancel != null) { cancel.Cancel(); return; }
            Uri endpoint;
            var folder = Part<TextBox>("Folder").Text.Trim().Trim('"');
            if (!File.Exists(Path.Combine(folder,"Scripts","live.lua"))) { Status.Text = "未找到 CRNCollector 联机插件"; return; }
                        var selected = Part<ComboBox>("RoutePicker").SelectedItem as Scene;
                        if (selected == null) { Status.Text = "请选择线路场景"; return; }
                        try {
                                if (!Catalog.MatchesPlugin(folder)) { Status.Text = "车型目录不匹配，请更新 CRNCollector"; return; }
                        } catch (IOException) { Status.Text = "无法读取车型目录"; return; }
                            catch (UnauthorizedAccessException) { Status.Text = "无法读取车型目录"; return; }
            if (!Uri.TryCreate(Part<TextBox>("Endpoint").Text.Trim(), UriKind.Absolute, out endpoint) || endpoint.Scheme != "wss") {
                Status.Text = "服务器地址必须是 wss://主机:端口/crn"; return;
            }
            var email = Part<TextBox>("Email").Text.Trim();
            var password = Part<PasswordBox>("Password").Password;
            var register = Part<CheckBox>("Register").IsChecked == true;
            var invite = register ? Part<PasswordBox>("Invite").Password.Trim() : "";
            if (password.Length < 12 || !email.Contains("@")) { Status.Text = "需要有效邮箱及至少 12 位密码"; return; }
            if (register && invite.Length == 0) { Status.Text = "注册需要测试邀请码"; return; }
            var button = Part<Button>("Connect");
            cancel = new CancellationTokenSource();
            var token = cancel.Token;
            Part<StackPanel>("LoginPane").Visibility = Visibility.Collapsed;
            Part<PasswordBox>("Password").Clear();
            Part<PasswordBox>("Invite").Clear();
            button.Content = "断开连接";
            Status.Text = "正在连接";
            try {
                var bridge = new Bridge(folder, selected);
                for (int retry = 0; ; retry++) {
                    var session = new Session(selected);
                    try {
                        using (var socket = new Transport(token)) {
                            await socket.Connect(endpoint,email,password,invite,selected);
                            invite = "";
                            await Task.Run(() => session.Run(socket,bridge,() => render,Report,token), token);
                            break;
                        }
                    } catch (Exception error) {
                        if (token.IsCancellationRequested) break;
                        if (retry >= 3 || !(error is IOException || error is WebSocketException) ||
                            (!session.Ready && retry == 0)) throw;
                        Status.Text = "连接中断，正在重连";
                    }
                    await Task.Delay(2000 * (retry+1), token);
                }
                Status.Text = "已断开";
            } catch (Exception error) {
                Status.Text = token.IsCancellationRequested ? "已断开" : Failure(error);
            } finally {
                cancel.Dispose(); cancel = null;
                button.Content = "连接";
                Part<StackPanel>("LoginPane").Visibility = Visibility.Visible;
                Part<TextBlock>("Roster").Text = "";
                Part<TextBlock>("Summary").Text = "在线 0     列车 0     设备 0";
                Part<CheckBox>("Register").IsChecked = false;
            }
        }

        [STAThread]
        private static void Main()
        {
            try {
                Transport.ConfigureTls(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"server.cer"));
                var application = new Application();
                var driver = new App();
                application.Run(driver.window);
            } catch (Exception error) { MessageBox.Show(error.Message, "CRN"); }
        }
    }
}
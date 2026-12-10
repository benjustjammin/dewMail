using DewMail.Model;
using DewMail.Views;
using Microsoft.UI.Xaml;

namespace DewMail;

public partial class App : Application
{
    MainWindow? window;

    /// The main window's handle (file pickers need one to sit on).
    public static IntPtr WindowHandle { get; set; }

    public App()
    {
        InitializeComponent();
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        // `DewMail.exe --sample`: sample mail only, never touches Gmail (screenshots and trying the design).
        MailStore.SampleOnly = Environment.GetCommandLineArgs().Contains("--sample");
#if DEBUG
        if (DebugTests.Run(Environment.GetCommandLineArgs())) return;   // checks without a window
#endif
        HtmlMessage.Tidy();
        Notifications.Register();
        window = new MainWindow(Notifications.LaunchedFor());
        WindowHandle = WinRT.Interop.WindowNative.GetWindowHandle(window);
        window.Closed += (_, _) => { Notifications.Unregister(); Updates.ApplyOnExit(); };
        window.Activate();
        Updates.Start();
    }
}

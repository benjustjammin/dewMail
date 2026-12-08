using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Velopack;

namespace DewMail;

/// Dew Mail's start. Velopack (the updater) goes first: when it's installing, updating or uninstalling it does its work
/// and exits here, before any window; otherwise the app starts as usual.
public static class Program
{
    [STAThread]
    static void Main(string[] args)
    {
        VelopackApp.Build().Run();
        WinRT.ComWrappersSupport.InitializeComWrappers();
        Application.Start(start =>
        {
            SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            _ = new App();
        });
    }
}

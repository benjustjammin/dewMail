using Velopack;
using Velopack.Sources;

namespace DewMail.Model;

/// Dew Mail updates itself, as Sparkle does on the Mac: it looks for a newer Windows release on GitHub at launch and
/// then daily, and downloads it (the window shows how far it's got). Then it's ready: Restart puts it in now, or it
/// goes in quietly when Dew Mail closes. Windows releases are GitHub pre-releases, so the Mac's download link (the
/// latest release) is never one of them.
public static class Updates
{
    const string Repo = "https://github.com/benjustjammin/dewMail";
    static readonly UpdateManager Manager = new(new GithubSource(Repo, null, prerelease: true));
    static VelopackAsset? ready;
    static bool checking;
    static SynchronizationContext? ui;

    /// Installed with Setup (a build run from Visual Studio, Rider or the install script doesn't update itself).
    public static bool CanUpdate => Manager.IsInstalled;
    public static string Version => Manager.CurrentVersion?.ToString()
        ?? typeof(Updates).Assembly.GetName().Version?.ToString(3) ?? "?";
    /// A new version downloaded and waiting: it goes in when Dew Mail closes, or now with Restart.
    public static string? ReadyVersion => ready?.Version.ToString() ?? pretendReady;
    static string? pretendReady;

#if DEBUG
    /// For trying out the bar: "42" downloading at 42%, "ready" downloaded.
    public static void Pretend(string state)
    {
        if (state == "ready") { DownloadingVersion = null; pretendReady = "1.0.9"; }
        else { DownloadingVersion = "1.0.9"; Progress = int.TryParse(state, out var p) ? p : 0; }
        Changed?.Invoke();
    }
#endif
    /// The version being downloaded, and how far it's got (0–100).
    public static string? DownloadingVersion { get; private set; }
    public static int Progress { get; private set; }
    /// Something above changed (always on the UI thread).
    public static event Action? Changed;
    /// Things to finish before restarting (emails waiting to be undone go to Gmail first).
    public static Func<Task>? BeforeRestart { get; set; }

    static void Announce()
    {
        if (ui != null) ui.Post(_ => Changed?.Invoke(), null); else Changed?.Invoke();
    }

    /// Checks every time Dew Mail opens (as the Mac does; a few seconds in, so opening isn't slowed), then every 24
    /// hours while it stays open.
    public static void Start()
    {
        ui = SynchronizationContext.Current;
        if (!CanUpdate) return;
        _ = Loop();

        static async Task Loop()
        {
            await Task.Delay(TimeSpan.FromSeconds(5));
            while (true)
            {
                await CheckAsync();
                await Task.Delay(TimeSpan.FromHours(24));
            }
        }
    }

    /// Looks for a newer version and downloads it. Returns what happened, in words (for Settings' button).
    public static async Task<string> CheckAsync()
    {
        if (!CanUpdate) return "This copy wasn't installed with Setup, so it doesn't update itself.";
        if (ready != null) return $"Version {ready.Version} is ready: restart Dew Mail to use it.";
        if (checking) return DownloadingVersion != null ? $"Downloading version {DownloadingVersion}…" : "Already checking…";
        checking = true;
        try
        {
            var update = await Manager.CheckForUpdatesAsync();
            if (update == null) return $"Dew Mail is up to date ({Version}).";
            DownloadingVersion = update.TargetFullRelease.Version.ToString();
            Progress = 0;
            Announce();
            var shown = 0;
            await Manager.DownloadUpdatesAsync(update, percent =>
            {
                Progress = Math.Clamp(percent, 0, 100);
                if (Progress == shown) return;
                shown = Progress;
                Announce();
            });
            ready = update.TargetFullRelease;
            return $"Version {ready.Version} is ready: restart Dew Mail to use it.";
        }
        catch (Exception error) { return "Couldn't update: " + error.Message; }
        finally
        {
            checking = false;
            DownloadingVersion = null;
            Announce();
        }
    }

    /// Dew Mail is closing: a downloaded update goes in once it has (quietly, ready for next time).
    public static void ApplyOnExit()
    {
        if (ready == null) return;
        try { Manager.WaitExitThenApplyUpdates(ready, silent: true, restart: false); } catch { }
    }

    /// Restart now into the new version.
    public static async Task RestartNowAsync()
    {
        if (ready == null) return;
        if (BeforeRestart != null) { try { await BeforeRestart(); } catch { } }
        Notifications.Unregister();
        try { Manager.ApplyUpdatesAndRestart(ready); } catch { }
    }
}

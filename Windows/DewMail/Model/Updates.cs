using Velopack;
using Velopack.Sources;

namespace DewMail.Model;

/// Dew Mail updates itself, as Sparkle does on the Mac: it looks for a newer Windows release on GitHub at launch and
/// then daily, downloads it quietly, and it's in place the next time Dew Mail opens (or straight away with Restart).
/// Windows releases are GitHub pre-releases, so the Mac's download link (the latest release) is never one of them.
public static class Updates
{
    const string Repo = "https://github.com/benjustjammin/dewMail";
    static readonly UpdateManager Manager = new(new GithubSource(Repo, null, prerelease: true));
    static VelopackAsset? ready;
    static bool checking;

    /// Installed with Setup (a build run from Visual Studio, Rider or the install script doesn't update itself).
    public static bool CanUpdate => Manager.IsInstalled;
    public static string Version => Manager.CurrentVersion?.ToString()
        ?? typeof(Updates).Assembly.GetName().Version?.ToString(3) ?? "?";
    /// A new version downloaded and waiting: it goes in when Dew Mail closes, or now with Restart.
    public static string? ReadyVersion => ready?.Version.ToString();
    public static event Action? Changed;

    /// Checks now and then in the background (first a minute after launch, then every 24 hours).
    public static void Start()
    {
        if (!CanUpdate) return;
        _ = Loop();

        static async Task Loop()
        {
            await Task.Delay(TimeSpan.FromMinutes(1));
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
        if (checking) return "Already checking…";
        if (ready != null) return $"Version {ready.Version} is ready: restart Dew Mail to use it.";
        checking = true;
        try
        {
            var update = await Manager.CheckForUpdatesAsync();
            if (update == null) return $"Dew Mail is up to date ({Version}).";
            await Manager.DownloadUpdatesAsync(update);
            ready = update.TargetFullRelease;
            Changed?.Invoke();
            return $"Version {ready.Version} is ready: restart Dew Mail to use it.";
        }
        catch (Exception error) { return "Couldn't check for updates: " + error.Message; }
        finally { checking = false; }
    }

    /// Dew Mail is closing: a downloaded update goes in once it has (quietly, ready for next time).
    public static void ApplyOnExit()
    {
        if (ready == null) return;
        try { Manager.WaitExitThenApplyUpdates(ready, silent: true, restart: false); } catch { }
    }

    /// Restart now into the new version.
    public static void RestartNow()
    {
        if (ready == null) return;
        try { Manager.ApplyUpdatesAndRestart(ready); } catch { }
    }
}

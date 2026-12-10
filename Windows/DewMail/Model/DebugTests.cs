#if DEBUG
using System.Text.Json;

namespace DewMail.Model;

/// Debug builds only: checks run without a window, writing what they find to a file, then Dew Mail quits.
///   --prepare-picture <file> <out folder>   a picture prepared for an email (its file, and what it came out as)
///   --senders-test <address> <block|mute|none> <out file>   sets a sender's rule, sends it, and writes the server's list
public static class DebugTests
{
    public static bool Run(string[] args)
    {
        if (Array.IndexOf(args, "--prepare-picture") is var p and >= 0 && p + 2 < args.Length)
        {
            _ = Finish(PreparePictureAsync(args[p + 1], args[p + 2]));
            return true;
        }
        if (Array.IndexOf(args, "--senders-test") is var s and >= 0 && s + 3 < args.Length)
        {
            _ = Finish(SendersAsync(args[s + 1], args[s + 2], args[s + 3]));
            return true;
        }
        return false;
    }

    static async Task Finish(Task test)
    {
        try { await test; } catch { }
        Microsoft.UI.Xaml.Application.Current.Exit();
    }

    static async Task PreparePictureAsync(string file, string folder)
    {
        Directory.CreateDirectory(folder);
        var data = await File.ReadAllBytesAsync(file);
        var picture = await InlinePicture.MakeAsync(data);
        var report = Path.Combine(folder, Path.GetFileName(file) + ".txt");
        if (picture == null) { await File.WriteAllTextAsync(report, "couldn't read"); return; }
        await File.WriteAllBytesAsync(Path.Combine(folder, Path.GetFileName(file) + "-out." + picture.FileName.Split('.')[^1]), picture.Data);
        await File.WriteAllTextAsync(report,
            $"in {data.Length} bytes -> {picture.MimeType} {picture.PixelWidth}x{picture.PixelHeight}, {picture.Data.Length} bytes, starts at {picture.StartWidth}px, {picture.FileName}");
    }

    static async Task SendersAsync(string address, string rule, string output)
    {
        var tracker = new Tracker();
        var senders = new SenderRules(tracker);
        senders.Set(rule == "none" ? null : rule, address);
        // Wait for it to reach the server (Set sends it straight away).
        for (var i = 0; i < 40 && Settings.Get("senderRulesUnsent", new Dictionary<string, string>()).Count > 0; i++) await Task.Delay(500);
        var waiting = Settings.Get("senderRulesUnsent", new Dictionary<string, string>()).Count;
        var server = await tracker.ServerJsonAsync("/v1/senders");
        await File.WriteAllTextAsync(output, JsonSerializer.Serialize(new
        {
            waiting, server = server?.ToJsonString(), here = senders.List.Select(e => $"{e.Address}={e.Rule}"),
        }));
    }
}
#endif

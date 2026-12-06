using System.Runtime.InteropServices;

namespace DewMail.Model;

/// Where attachments are saved when you download them: your Downloads folder, or one you choose. Ported from
/// Downloads.swift (Windows needs no bookmarks: the app can write wherever you can).
public static class Downloads
{
    /// Windows' own Downloads folder (wherever you've moved it).
    public static string Standard
    {
        get
        {
            var id = new Guid("374DE290-123F-4565-9164-39C4925E467B");   // FOLDERID_Downloads
            if (SHGetKnownFolderPath(id, 0, IntPtr.Zero, out var path) == 0) return path;
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
        }
    }

    public static string? Chosen
    {
        get => Settings.Get<string?>("downloadFolder", null) is { } path && Directory.Exists(path) ? path : null;
        set => Settings.Set("downloadFolder", value);
    }

    public static string Folder => Chosen ?? Standard;
    public static string Name => Chosen == null ? "Downloads" : Path.GetFileName(Chosen.TrimEnd('\\')) is { Length: > 0 } n ? n : Chosen;

    /// Copies files into the folder (adding " 2", " 3"… rather than replacing anything there). Returns where they went.
    public static List<string> Save(IEnumerable<string> files)
    {
        Directory.CreateDirectory(Folder);
        return files.Select(file =>
        {
            var target = Unique(Path.GetFileName(file), Folder);
            File.Copy(file, target);
            MailStore.MarkFromInternet(target);
            return target;
        }).ToList();
    }

    public static string Unique(string name, string folder)
    {
        var stem = Path.GetFileNameWithoutExtension(name);
        var ext = Path.GetExtension(name);
        var candidate = Path.Combine(folder, name);
        for (var n = 2; File.Exists(candidate); n++) candidate = Path.Combine(folder, $"{stem} {n}{ext}");
        return candidate;
    }

    /// A name Windows accepts for a file.
    public static string SafeName(string name)
    {
        var safe = string.Concat(name.Select(c => Path.GetInvalidFileNameChars().Contains(c) ? '-' : c)).Trim().TrimEnd('.');
        return safe.Length == 0 ? "attachment" : safe;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern int SHGetKnownFolderPath([MarshalAs(UnmanagedType.LPStruct)] Guid id, uint flags, IntPtr token, out string path);
}

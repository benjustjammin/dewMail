using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace DewMail.Model;

/// Where Dew Mail keeps its files: %LOCALAPPDATA%\DewMail.
public static class AppPaths
{
    public static string Folder
    {
        get
        {
            var path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DewMail");
            Directory.CreateDirectory(path);
            return path;
        }
    }

    public static string File(string name) => Path.Combine(Folder, name);
}

/// The Mac's UserDefaults (and, for now, what the Mac keeps in iCloud): a small JSON file of settings.
public static class Settings
{
    /// Sample mode (`--sample`) keeps its own, so trying things out never changes your real settings.
    static readonly string FilePath = AppPaths.File(MailStore.SampleOnly ? "settings-sample.json" : "settings.json");
    static readonly JsonObject Values = Load();

    static JsonObject Load()
    {
        try { return JsonNode.Parse(System.IO.File.ReadAllText(FilePath)) as JsonObject ?? []; }
        catch { return []; }
    }

    static void Save()
    {
        try
        {
            var temp = FilePath + ".tmp";
            System.IO.File.WriteAllText(temp, Values.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
            System.IO.File.Move(temp, FilePath, overwrite: true);
        }
        catch { /* best effort, like UserDefaults */ }
    }

    public static T Get<T>(string key, T fallback)
    {
        try { return Values[key] is { } node ? node.Deserialize<T>() ?? fallback : fallback; }
        catch { return fallback; }
    }

    public static void Set<T>(string key, T? value)
    {
        if (value is null) Values.Remove(key); else Values[key] = JsonSerializer.SerializeToNode(value);
        Save();
    }

    public static void Remove(string key) { Values.Remove(key); Save(); }
}

/// The Mac's Keychain: Windows Credential Manager, under "DewMail/…" (only this Windows account can read them).
public static class SecretStore
{
    const string Prefix = "DewMail/";

    public static string? Read(string account)
    {
        if (!CredRead(Prefix + account, 1, 0, out var pointer)) return null;
        try
        {
            var credential = Marshal.PtrToStructure<Credential>(pointer);
            if (credential.CredentialBlobSize == 0) return "";
            var bytes = new byte[credential.CredentialBlobSize];
            Marshal.Copy(credential.CredentialBlob, bytes, 0, bytes.Length);
            return Encoding.UTF8.GetString(bytes);
        }
        finally { CredFree(pointer); }
    }

    public static void Write(string account, string value)
    {
        var bytes = Encoding.UTF8.GetBytes(value);
        var blob = Marshal.AllocHGlobal(bytes.Length);
        try
        {
            Marshal.Copy(bytes, 0, blob, bytes.Length);
            var credential = new Credential
            {
                Type = 1,               // CRED_TYPE_GENERIC
                TargetName = Prefix + account,
                CredentialBlobSize = (uint)bytes.Length,
                CredentialBlob = blob,
                Persist = 2,            // CRED_PERSIST_LOCAL_MACHINE: this Windows account, this PC
                UserName = account,
            };
            CredWrite(ref credential, 0);
        }
        finally { Marshal.FreeHGlobal(blob); }
    }

    public static void Delete(string account) => CredDelete(Prefix + account, 1, 0);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct Credential
    {
        public uint Flags;
        public uint Type;
        public string TargetName;
        public string? Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public uint CredentialBlobSize;
        public IntPtr CredentialBlob;
        public uint Persist;
        public uint AttributeCount;
        public IntPtr Attributes;
        public string? TargetAlias;
        public string UserName;
    }

    [DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredRead(string target, uint type, uint flags, out IntPtr credential);

    [DllImport("advapi32.dll", EntryPoint = "CredWriteW", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredWrite(ref Credential credential, uint flags);

    [DllImport("advapi32.dll", EntryPoint = "CredDeleteW", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredDelete(string target, uint type, uint flags);

    [DllImport("advapi32.dll")]
    static extern void CredFree(IntPtr buffer);
}

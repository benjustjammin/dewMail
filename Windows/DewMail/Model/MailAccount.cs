using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace DewMail.Model;

/// A mail account besides the Google Workspace one (which signs in with Google): another Google account, iCloud, or
/// any other IMAP mailbox signed in with its address and an app password. As the Mac's MailAccount.swift; the list is
/// kept in %LOCALAPPDATA%\DewMail\accounts.json, the passwords (and Google sign-ins) in Credential Manager.
public sealed record MailAccount
{
    [JsonConverter(typeof(JsonStringEnumConverter<AccountKind>))]
    public enum AccountKind
    {
        [JsonStringEnumMemberName("google")] Google,
        [JsonStringEnumMemberName("icloud")] ICloud,
        [JsonStringEnumMemberName("gmail")] Gmail,
        [JsonStringEnumMemberName("other")] Other,
    }

    /// Short and random; the start of this account's IDs ("~ab12cd~…").
    public string Id { get; init; } = "";
    public AccountKind Kind { get; init; }
    public string Email { get; init; } = "";
    /// Your name on emails from it.
    public string Name { get; init; } = "";
    public string ImapHost { get; init; } = "";
    public int ImapPort { get; init; }
    public string SmtpHost { get; init; } = "";
    public int SmtpPort { get; init; }
    /// The sign-in name, when it isn't the address.
    public string? User { get; init; }
    /// Which colour marks it in All Inboxes.
    public int ColorIndex { get; init; }

    [JsonIgnore] public string Login => string.IsNullOrEmpty(User) ? Email : User;

    public static string KindTitle(AccountKind kind) => kind switch
    {
        AccountKind.Google => "Google",
        AccountKind.ICloud => "iCloud",
        AccountKind.Gmail => "Gmail",
        _ => "Other",
    };

    [JsonIgnore] public string KindName => KindTitle(Kind);

    public static MailAccount New(AccountKind kind, string email, string name)
    {
        const string letters = "abcdefghijklmnopqrstuvwxyz0123456789";
        var id = new string(Enumerable.Range(0, 6).Select(_ => letters[RandomNumberGenerator.GetInt32(letters.Length)]).ToArray());
        var domain = email.Split('@').LastOrDefault() ?? "";
        return kind switch
        {
            AccountKind.ICloud => new() { Id = id, Kind = kind, Email = email, Name = name, ImapHost = "imap.mail.me.com", ImapPort = 993,
                SmtpHost = "smtp.mail.me.com", SmtpPort = 587 },
            AccountKind.Gmail or AccountKind.Google => new() { Id = id, Kind = kind, Email = email, Name = name, ImapHost = "imap.gmail.com",
                ImapPort = 993, SmtpHost = "smtp.gmail.com", SmtpPort = 465 },
            _ => new() { Id = id, Kind = kind, Email = email, Name = name, ImapHost = "imap." + domain, ImapPort = 993,
                SmtpHost = "smtp." + domain, SmtpPort = 587 },
        };
    }

    /// Whether the sending server files a copy in Sent itself (Gmail does; iCloud and most others don't).
    [JsonIgnore] public bool ServerSavesSent => Kind == AccountKind.Gmail || SmtpHost.EndsWith("gmail.com", StringComparison.OrdinalIgnoreCase);

    /// The app password (for Google, its sign-in), from Credential Manager.
    [JsonIgnore] public string? Password => AccountSecrets.Read(Id);

    // Colours

    /// The colours an account can have (as the Mac's, in the same order, so a choice means the same everywhere).
    public static readonly string[] PaletteNames = ["Blue", "Orange", "Purple", "Green", "Pink", "Teal", "Indigo", "Brown", "Red", "Yellow", "Mint", "Grey"];
    public static readonly uint[] Palette =
        [0x007AFF, 0xFF9500, 0xAF52DE, 0x34C759, 0xFF2D55, 0x30B0C7, 0x5856D6, 0xA2845E, 0xFF3B30, 0xFFCC00, 0x00C7BE, 0x8E8E93];

    [JsonIgnore] public uint Color => Palette[((ColorIndex % Palette.Length) + Palette.Length) % Palette.Length];

    /// The main (Google sign-in) account's colour: red unless you've picked another.
    public static int PrimaryColorIndex
    {
        get => Settings.Get("primaryAccountColor", 8);
        set => Settings.Set("primaryAccountColor", value);
    }

    public static uint PrimaryColor => Palette[PrimaryColorIndex % Palette.Length];

    /// The account a conversation, message or draft ID belongs to ("" for the Google sign-in account).
    public static string Key(string id)
    {
        if (!id.StartsWith('~')) return "";
        var end = id.IndexOf('~', 1);
        return end < 0 ? "" : id[1..end];
    }

    /// "~ab12cd~": the start of an account's IDs ("" for the main account).
    public static string Prefix(string key) => key.Length == 0 ? "" : $"~{key}~";

    /// An ID without its account mark ("m~<hash>" for "~ab12cd~m~<hash>").
    public static string Unprefixed(string id) => Key(id) is { Length: > 0 } key ? id[(key.Length + 2)..] : id;
}

/// The accounts list, in %LOCALAPPDATA%\DewMail (sample mode keeps its own fake ones in memory).
public static class AccountList
{
    static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase, WriteIndented = true,
        Converters = { new JsonStringEnumConverter() },
    };

    static string FilePath => AppPaths.File("accounts.json");

    /// Sample mode's two fake accounts (an iCloud and a Gmail), so the switcher, dots and Settings › Account show.
    public static List<MailAccount>? Sample;

    public static List<MailAccount> Load()
    {
        if (MailStore.SampleOnly) return Sample ?? [];
        try { return JsonSerializer.Deserialize<List<MailAccount>>(File.ReadAllText(FilePath), Options) ?? []; }
        catch { return []; }
    }

    public static void Save(List<MailAccount> accounts)
    {
        if (MailStore.SampleOnly) { Sample = accounts; return; }
        try
        {
            var temp = FilePath + ".tmp";
            File.WriteAllText(temp, JsonSerializer.Serialize(accounts, Options));
            File.Move(temp, FilePath, overwrite: true);
        }
        catch { /* best effort */ }
    }
}

/// App passwords and other Google accounts' sign-ins: one Credential Manager entry per account ("DewMail/account/<id>").
public static class AccountSecrets
{
    public static string? Read(string id) => MailStore.SampleOnly ? (id == "new" ? null : "sample") : SecretStore.Read("account/" + id);

    public static void Write(string id, string secret)
    {
        if (!MailStore.SampleOnly) SecretStore.Write("account/" + id, secret);
    }

    public static void Delete(string id)
    {
        if (!MailStore.SampleOnly) SecretStore.Delete("account/" + id);
    }
}

using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace DewMail.Model;

/// Google sign-in for Gmail, the way Google wants desktop apps to do it: the browser, then back to a one-time
/// listener on 127.0.0.1 (OAuth with PKCE). The Mac's iOS-type client can't do that, so Windows has its own "Desktop
/// app" client, read from oauth.json beside the app. The refresh token stays in Windows Credential Manager.
public sealed class GoogleAuth
{
    /// gmail.modify for reading, labels and sending through the API; mail.google.com for sending over Gmail's SMTP,
    /// which per-person tracking needs. The same as the Mac.
    const string Scopes = "openid email https://www.googleapis.com/auth/gmail.modify https://mail.google.com/";

    sealed record Client(string Id, string Secret);
    static readonly Lazy<Client?> OAuthClient = new(LoadClient);

    static Client? LoadClient()
    {
        foreach (var path in new[] { Path.Combine(AppContext.BaseDirectory, "oauth.json"), AppPaths.File("oauth.json") })
        {
            try
            {
                var json = JsonNode.Parse(File.ReadAllText(path));
                // Accepts both our own small file and the one Google Cloud Console downloads ({"installed": {...}}).
                var node = json?["installed"] ?? json;
                var id = node?["client_id"]?.GetValue<string>();
                var secret = node?["client_secret"]?.GetValue<string>();
                if (!string.IsNullOrEmpty(id) && !string.IsNullOrEmpty(secret)) return new Client(id, secret);
            }
            catch { /* try the next place */ }
        }
        return null;
    }

    public static bool IsConfigured => OAuthClient.Value != null;

    /// nil: the main (Workspace) account. Otherwise another Google account added in Settings › Account, whose sign-in
    /// is kept under its own ID (as the Mac does).
    public string? AccountID { get; }

    public GoogleAuth(string? account = null, string? email = null)
    {
        AccountID = account;
        Email = account == null ? Settings.Get<string?>("accountEmail", null) : email;
    }

    public string? Email { get; private set; }
    string? accessToken;
    DateTimeOffset expiry = DateTimeOffset.MinValue;

    string? RefreshToken => AccountID != null ? AccountSecrets.Read(AccountID) : SecretStore.Read("refreshToken");

    void ForgetRefreshToken()
    {
        if (AccountID != null) AccountSecrets.Delete(AccountID); else SecretStore.Delete("refreshToken");
    }

    public bool IsSignedIn => RefreshToken != null;

    /// Another Google account (a personal Gmail): Google's sign-in, letting you pick the account. Returns its address
    /// and the token to keep.
    public static async Task<(string Email, string RefreshToken)> SignInAnotherAsync(CancellationToken cancel = default)
    {
        var auth = new GoogleAuth("new");
        var tokens = await auth.AuthorizeAsync(Scopes, cancel, ownSignIn: false, selectAccount: true);
        var refresh = tokens["refresh_token"]?.GetValue<string>()
                      ?? throw new AuthException("Google didn't allow offline access. Try signing in again.");
        var email = tokens["id_token"]?.GetValue<string>() is { } idToken ? EmailInIDToken(idToken) : null;
        return (email ?? throw new AuthException("Google didn't say which account that was."), refresh);
    }

    public sealed class AuthException(string message) : Exception(message);

    public async Task SignInAsync(CancellationToken cancel = default)
    {
        var tokens = await AuthorizeAsync(Scopes, cancel);
        var refresh = tokens["refresh_token"]?.GetValue<string>()
                      ?? throw new AuthException("Google didn't allow offline access. Try signing in again.");
        SecretStore.Write("refreshToken", refresh);
        Store(tokens);
        Email = tokens["id_token"]?.GetValue<string>() is { } idToken ? EmailInIDToken(idToken) : null;
        Settings.Set("accountEmail", Email);
    }

    /// A separate grant to answer invitations on your Google Calendar (events only), asked for the first time you
    /// answer one. Kept apart from the Gmail sign-in, which it never changes.
    string? calendarAccess;
    DateTimeOffset calendarExpiry = DateTimeOffset.MinValue;

    public async Task<string> CalendarTokenAsync()
    {
        if (calendarAccess != null && calendarExpiry - DateTimeOffset.Now > TimeSpan.FromSeconds(60)) return calendarAccess;
        JsonNode tokens;
        if (SecretStore.Read("calendarRefreshToken") is { } refresh)
        {
            try { tokens = await TokenRequestAsync(new() { ["refresh_token"] = refresh, ["grant_type"] = "refresh_token" }, ownSignIn: false); }
            catch
            {
                SecretStore.Delete("calendarRefreshToken");   // withdrawn: ask again next time
                throw;
            }
        }
        else
        {
            tokens = await AuthorizeAsync("https://www.googleapis.com/auth/calendar.events", default, ownSignIn: false);
            SecretStore.Write("calendarRefreshToken", tokens["refresh_token"]?.GetValue<string>()
                                                      ?? throw new AuthException("Google didn't allow offline access."));
        }
        calendarAccess = tokens["access_token"]!.GetValue<string>();
        calendarExpiry = DateTimeOffset.Now.AddSeconds(tokens["expires_in"]?.GetValue<double>() ?? 3600);
        return calendarAccess;
    }

    public void SignOut()
    {
        SecretStore.Delete("calendarRefreshToken");
        calendarAccess = null;
        SecretStore.Delete("refreshToken");
        accessToken = null;
        Email = null;
        Settings.Remove("accountEmail");
    }

    /// A current access token, refreshed when it's about to expire.
    public async Task<string> TokenAsync()
    {
        if (accessToken != null && expiry - DateTimeOffset.Now > TimeSpan.FromSeconds(60)) return accessToken;
        var refresh = RefreshToken ?? throw new AuthException(AccountID == null
            ? "Sign in to your Google account." : $"Sign in to {Email ?? "this Google account"} again (Settings › Account).");
        Store(await TokenRequestAsync(new() { ["refresh_token"] = refresh, ["grant_type"] = "refresh_token" }));
        return accessToken!;
    }

    /// Google's sign-in page in the browser, then the code swapped for tokens.
    async Task<JsonNode> AuthorizeAsync(string scopes, CancellationToken cancel, bool ownSignIn = true, bool selectAccount = false)
    {
        var client = OAuthClient.Value ?? throw new AuthException(
            "Dew Mail needs a Google OAuth client (Desktop app). Put its oauth.json beside DewMail.exe.");
        var verifier = RandomString();
        var challenge = Base64Url(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)));
        var state = RandomString(16);

        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var redirect = $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}";
        var query = new Dictionary<string, string>
        {
            ["client_id"] = client.Id, ["redirect_uri"] = redirect, ["response_type"] = "code", ["scope"] = scopes,
            ["code_challenge"] = challenge, ["code_challenge_method"] = "S256", ["access_type"] = "offline",
            ["prompt"] = selectAccount ? "select_account consent" : "consent", ["state"] = state,
        };
        if (Email != null && !selectAccount) query["login_hint"] = Email;
        var url = "https://accounts.google.com/o/oauth2/v2/auth?" + FormEncode(query);
        Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });

        // Wait (up to five minutes) for the browser to come back with the code.
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        timeout.CancelAfter(TimeSpan.FromMinutes(5));
        string? code = null, error = null;
        while (code == null && error == null)
        {
            using var socket = await listener.AcceptTcpClientAsync(timeout.Token);
            await using var stream = socket.GetStream();
            var buffer = new byte[8192];
            var read = await stream.ReadAsync(buffer, timeout.Token);
            var requestLine = Encoding.ASCII.GetString(buffer, 0, read).Split("\r\n")[0];   // GET /?code=…&state=… HTTP/1.1
            var target = requestLine.Split(' ').ElementAtOrDefault(1) ?? "";
            var fields = ParseQuery(target.Contains('?') ? target[(target.IndexOf('?') + 1)..] : "");
            if (fields.GetValueOrDefault("state") != state)
            {
                await Respond(stream, 404, "");   // a favicon request, or something else knocking
                continue;
            }
            code = fields.GetValueOrDefault("code");
            error = code == null ? fields.GetValueOrDefault("error") ?? "cancelled" : null;
            await Respond(stream, 200, code != null
                ? Page("You're signed in", "You can close this tab and go back to Dew Mail.")
                : Page("Sign-in didn't finish", "Go back to Dew Mail and try again."));
        }
        if (code == null) throw new AuthException(error == "access_denied" ? "Sign-in was cancelled." : $"Sign-in failed ({error}).");
        return await TokenRequestAsync(new()
        {
            ["code"] = code, ["code_verifier"] = verifier, ["grant_type"] = "authorization_code", ["redirect_uri"] = redirect,
        }, ownSignIn);
    }

    static async Task Respond(NetworkStream stream, int status, string html)
    {
        var body = Encoding.UTF8.GetBytes(html);
        var head = $"HTTP/1.1 {status} {(status == 200 ? "OK" : "Not Found")}\r\nContent-Type: text/html; charset=utf-8\r\n" +
                   $"Content-Length: {body.Length}\r\nConnection: close\r\n\r\n";
        await stream.WriteAsync(Encoding.ASCII.GetBytes(head));
        await stream.WriteAsync(body);
    }

    static string Page(string title, string text) =>
        "<!doctype html><meta charset=utf-8><title>Dew Mail</title><body style=\"font:15px 'Segoe UI Variable','Segoe UI',sans-serif;" +
        "background:#f5f4f1;color:#1c1c1c;display:grid;place-items:center;height:90vh\"><div style=\"background:#fff;padding:28px 36px;" +
        $"border-radius:14px;box-shadow:0 1px 6px rgba(0,0,0,.06)\"><h2 style=\"margin:0 0 6px\">{title}</h2><div style=\"color:#666\">{text}</div></div>";

    async Task<JsonNode> TokenRequestAsync(Dictionary<string, string> fields, bool ownSignIn = true)
    {
        var client = OAuthClient.Value ?? throw new AuthException("No Google OAuth client configured.");
        fields["client_id"] = client.Id;
        fields["client_secret"] = client.Secret;
        using var response = await Http.Client.PostAsync("https://oauth2.googleapis.com/token", new FormUrlEncodedContent(fields));
        var text = await response.Content.ReadAsStringAsync();
        if (!response.IsSuccessStatusCode)
        {
            if (ownSignIn && response.StatusCode == HttpStatusCode.BadRequest && fields["grant_type"] == "refresh_token")
                ForgetRefreshToken();   // revoked: sign in again
            throw new AuthException(JsonNode.Parse(text)?["error_description"]?.GetValue<string>() ?? "Google sign-in failed.");
        }
        return JsonNode.Parse(text)!;
    }

    void Store(JsonNode tokens)
    {
        accessToken = tokens["access_token"]!.GetValue<string>();
        expiry = DateTimeOffset.Now.AddSeconds(tokens["expires_in"]?.GetValue<double>() ?? 3600);
        if (AccountID == null && tokens["scope"]?.GetValue<string>() is { } scope) Settings.Set("grantedScope", scope);
    }

    static string? EmailInIDToken(string token)
    {
        var parts = token.Split('.');
        if (parts.Length < 2) return null;
        try { return JsonNode.Parse(Base64UrlDecode(parts[1]))?["email"]?.GetValue<string>(); }
        catch { return null; }
    }

    public static string RandomString(int bytes = 32) => Base64Url(RandomNumberGenerator.GetBytes(bytes));

    public static string Base64Url(byte[] data) =>
        Convert.ToBase64String(data).Replace('+', '-').Replace('/', '_').TrimEnd('=');

    public static byte[] Base64UrlDecode(string text)
    {
        var s = text.Replace('-', '+').Replace('_', '/');
        while (s.Length % 4 != 0) s += "=";
        return Convert.FromBase64String(s);
    }

    static string FormEncode(Dictionary<string, string> fields) =>
        string.Join("&", fields.Select(f => Uri.EscapeDataString(f.Key) + "=" + Uri.EscapeDataString(f.Value)));

    static Dictionary<string, string> ParseQuery(string query) =>
        query.Split('&', StringSplitOptions.RemoveEmptyEntries)
            .Select(pair => pair.Split('=', 2))
            .GroupBy(p => Uri.UnescapeDataString(p[0]))
            .ToDictionary(g => g.Key, g => Uri.UnescapeDataString(g.First().ElementAtOrDefault(1)?.Replace('+', ' ') ?? ""));
}

/// Dew Mail's connection to Google. A request gives up after 20 seconds without an answer (as on the Mac).
public static class Http
{
    public static readonly HttpClient Client = new(new SocketsHttpHandler
    {
        PooledConnectionIdleTimeout = TimeSpan.FromSeconds(50),   // dead connections after sleep aren't reused for long
        ConnectTimeout = TimeSpan.FromSeconds(20),
    }) { Timeout = TimeSpan.FromSeconds(20) };

    /// For sending big emails (attachments): minutes, not seconds.
    public static readonly HttpClient Uploads = new() { Timeout = TimeSpan.FromMinutes(5) };
}

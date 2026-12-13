using System.Text;

namespace DewMail.Model.Mail;

/// Where and as whom to sign in to an SMTP server.
public sealed record SmtpLogin(string Host, int Port, string User, string Password)
{
    /// Port 465 is encrypted from the first byte; the others start plain and upgrade with STARTTLS.
    public bool ImplicitTls => Port == 465;
}

/// Sends email through an ordinary SMTP server signed in with an address and app password: iCloud
/// (smtp.mail.me.com:587, STARTTLS) or Gmail for personal accounts (smtp.gmail.com:465, encrypted from the start).
public static class MailSmtp
{
    static MailException Refused(string reply) => new($"The sending server said no: {reply}", reason: reply);

    static MailException NoTls() => new("The sending server wouldn't encrypt the connection, so nothing was sent.");

    /// Signs in and sends each message to its own recipients (its envelope, Bcc included), then says goodbye.
    public static async Task SendAsync(IEnumerable<(byte[] Raw, List<string> Recipients)> messages, string from, SmtpLogin login)
    {
        using var socket = new MailSocket(login.Host, login.Port, login.ImplicitTls);
        await ReplyAsync(socket, [220], 30);
        var features = await CommandAsync(socket, "EHLO dewmail.app", 250);
        if (!login.ImplicitTls)
        {
            if (!features.Any(f => f.StartsWith("STARTTLS", StringComparison.OrdinalIgnoreCase))) throw NoTls();
            await CommandAsync(socket, "STARTTLS", 220);
            await socket.StartTlsAsync();
            features = await CommandAsync(socket, "EHLO dewmail.app", 250);
        }
        var auth = features.FirstOrDefault(f => f.StartsWith("AUTH", StringComparison.OrdinalIgnoreCase))?.ToUpperInvariant() ?? "AUTH PLAIN LOGIN";
        if (auth.Contains("PLAIN"))
        {
            await CommandAsync(socket, "AUTH PLAIN " + PlainToken(login), 235);
        }
        else
        {
            await CommandAsync(socket, "AUTH LOGIN", 334);
            await CommandAsync(socket, Convert.ToBase64String(Encoding.UTF8.GetBytes(login.User)), 334);
            await CommandAsync(socket, Convert.ToBase64String(Encoding.UTF8.GetBytes(login.Password)), 235);
        }
        foreach (var (raw, recipients) in messages)
        {
            await CommandAsync(socket, $"MAIL FROM:<{from}>", 250);
            foreach (var recipient in recipients) await CommandAsync(socket, $"RCPT TO:<{recipient}>", 250, 251);
            await CommandAsync(socket, "DATA", 354);
            await socket.WriteAsync([.. DotStuffed(raw), .. "\r\n.\r\n"u8]);
            await ReplyAsync(socket, [250], 120);
        }
        try { await CommandAsync(socket, "QUIT", 221); } catch { }
    }

    /// Checks that the address and password sign in, without sending anything.
    public static async Task CheckAsync(SmtpLogin login)
    {
        using var socket = new MailSocket(login.Host, login.Port, login.ImplicitTls);
        await ReplyAsync(socket, [220], 30);
        await CommandAsync(socket, "EHLO dewmail.app", 250);
        if (!login.ImplicitTls)
        {
            await CommandAsync(socket, "STARTTLS", 220);
            await socket.StartTlsAsync();
            await CommandAsync(socket, "EHLO dewmail.app", 250);
        }
        await CommandAsync(socket, "AUTH PLAIN " + PlainToken(login), 235);
        try { await CommandAsync(socket, "QUIT", 221); } catch { }
    }

    static string PlainToken(SmtpLogin login) => Convert.ToBase64String(Encoding.UTF8.GetBytes($"\0{login.User}\0{login.Password}"));

    /// Lines starting with "." get another, so they aren't read as the end of the message.
    public static byte[] DotStuffed(byte[] raw)
    {
        var output = new List<byte>(raw.Length + 64);
        var atLineStart = true;
        foreach (var b in raw)
        {
            if (atLineStart && b == '.') output.Add((byte)'.');
            output.Add(b);
            atLineStart = b == 10;
        }
        return output.ToArray();
    }

    static async Task<List<string>> CommandAsync(MailSocket socket, string line, params int[] codes)
    {
        await socket.WriteAsync(line + "\r\n");
        return await ReplyAsync(socket, codes, 60);
    }

    /// One reply (every line: "250-…" carries on, "250 …" ends), checked against the codes wanted. Returns the lines'
    /// text after the code (EHLO's features).
    static async Task<List<string>> ReplyAsync(MailSocket socket, int[] codes, double timeout)
    {
        var lines = new List<string>();
        while (true)
        {
            var line = Encoding.UTF8.GetString(await socket.ReadLineAsync(timeout));
            lines.Add(line);
            if (line.Length < 4 || line[3] != '-') break;
        }
        var last = lines[^1];
        if (last.Length < 3 || !int.TryParse(last.AsSpan(0, 3), System.Globalization.NumberStyles.None, null, out var code) || !codes.Contains(code))
            throw Refused(string.Join(" ", lines));
        return lines.Select(line => line.Length > 4 ? line[4..] : "").ToList();
    }
}

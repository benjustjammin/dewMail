using System.Net.Security;
using System.Net.Sockets;
using System.Text;

namespace DewMail.Model;

/// A small SMTP client for Gmail (smtp.gmail.com, TLS, signed in with the Google token). Used for per-person tracking:
/// each person gets their own copy (their own tracking image) while every copy shows the same To and Cc, which the
/// Gmail API can't do, as it always delivers to everyone named on the email. Ported from SMTP.swift.
public static class GmailSmtp
{
    public sealed class SmtpException(string message) : Exception(message);

    /// Signs in and sends each message to its own recipients (the envelope), then says goodbye.
    public static async Task SendAsync(List<(byte[] Raw, List<string> Recipients)> messages, string from, string account, string token)
    {
        using var client = new TcpClient();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(120));
        try { await client.ConnectAsync("smtp.gmail.com", 465, timeout.Token); }
        catch (Exception error) { throw new SmtpException("Couldn't reach Gmail's sending server: " + error.Message); }
        await using var tls = new SslStream(client.GetStream());
        await tls.AuthenticateAsClientAsync("smtp.gmail.com");
        using var reader = new StreamReader(tls, Encoding.ASCII, false, 4096, leaveOpen: true);

        async Task<string> Expect(params int[] codes)
        {
            // A reply can run to several lines ("250-…"); the last has a space after the code.
            string line;
            var all = new StringBuilder();
            do
            {
                line = await reader.ReadLineAsync(timeout.Token) ?? throw new SmtpException("Gmail's sending server hung up.");
                all.AppendLine(line);
            } while (line.Length > 3 && line[3] == '-');
            if (!int.TryParse(line.AsSpan(0, Math.Min(3, line.Length)), out var code) || !codes.Contains(code))
                throw new SmtpException("Gmail's sending server said no: " + all.ToString().Trim());
            return line;
        }

        async Task Command(string text, params int[] codes)
        {
            await tls.WriteAsync(Encoding.ASCII.GetBytes(text + "\r\n"), timeout.Token);
            await Expect(codes);
        }

        await Expect(220);
        await Command("EHLO dewmail", 250);
        var auth = Convert.ToBase64String(Encoding.UTF8.GetBytes($"user={account}\u0001auth=Bearer {token}\u0001\u0001"));
        await Command("AUTH XOAUTH2 " + auth, 235);
        foreach (var (raw, recipients) in messages)
        {
            await Command($"MAIL FROM:<{from}>", 250);
            foreach (var recipient in recipients) await Command($"RCPT TO:<{recipient}>", 250, 251);
            await Command("DATA", 354);
            await tls.WriteAsync(DotStuffed(raw), timeout.Token);
            await tls.WriteAsync(Encoding.ASCII.GetBytes("\r\n.\r\n"), timeout.Token);
            await Expect(250);
        }
        try { await Command("QUIT", 221); } catch { }
    }

    /// Lines starting with "." get another, so they aren't read as the end of the message.
    static byte[] DotStuffed(byte[] raw)
    {
        var text = Encoding.UTF8.GetString(raw);
        if (text.StartsWith('.')) text = "." + text;
        return Encoding.UTF8.GetBytes(text.Replace("\r\n.", "\r\n.."));
    }
}

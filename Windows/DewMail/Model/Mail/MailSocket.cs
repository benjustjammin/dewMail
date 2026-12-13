using System.Net.Security;
using System.Net.Sockets;
using System.Text;

namespace DewMail.Model.Mail;

/// Everything that goes wrong talking to a mail server (IMAP or SMTP), in words to show. `Lost` means the connection
/// went (closed, stopped answering, couldn't be made), which is worth one more go on a fresh connection; otherwise the
/// server said no, and asking again wouldn't change its mind. `Reason` is the server's own words, when it gave some.
public sealed class MailException(string message, bool lost = false, string? reason = null, Exception? inner = null)
    : Exception(message, inner)
{
    public bool Lost { get; } = lost;
    public string? Reason { get; } = reason;

    internal static MailException Closed() => new("The mail server closed the connection.", true);
    internal static MailException TimedOut() => new("The mail server stopped answering.", true);
    internal static MailException TooLong() => new("The mail server sent a line that was far too long.", true);

    /// A connection problem rather than the server saying no: anything but a MailException that isn't `Lost`.
    public static bool IsConnectionProblem(Exception error) => error is not MailException { Lost: false };
}

/// A connection to a mail server (IMAP or SMTP) that reads lines and exact byte counts: encrypted from the start
/// (IMAP on 993, Gmail's SMTP on 465), or upgraded part-way with STARTTLS (iCloud's SMTP on 587).
/// One user at a time: the IMAP client runs one command at a time, and SMTP is one conversation.
public sealed class MailSocket : IDisposable
{
    readonly TcpClient client = new();
    /// Connecting starts straight away (as the Mac's stream task does); every read and write waits for it first.
    readonly Task connecting;
    Stream? stream;
    byte[] buffer = new byte[64 * 1024];
    int start, end;
    bool closed;

    public string Host { get; }

    /// `tls`: encrypted from the first byte. Otherwise call `StartTlsAsync()` once the server agrees to STARTTLS.
    public MailSocket(string host, int port, bool tls)
    {
        Host = host;
        connecting = OpenAsync(port, tls);
        // Seen here too, so a connection nobody reads from doesn't leave an unobserved failure behind.
        connecting.ContinueWith(t => _ = t.Exception, TaskContinuationOptions.OnlyOnFaulted);
    }

    async Task OpenAsync(int port, bool tls)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(60));
        try
        {
            await client.ConnectAsync(Host, port, timeout.Token);
            stream = client.GetStream();
            if (tls) await SecureAsync(timeout.Token);
        }
        catch (OperationCanceledException) { throw MailException.TimedOut(); }
        catch (Exception error) when (error is not MailException)
        {
            throw new MailException($"Couldn't reach {Host}: {error.Message}", true, inner: error);
        }
    }

    async Task SecureAsync(CancellationToken token)
    {
        var tls = new SslStream(stream!, leaveInnerStreamOpen: false);
        await tls.AuthenticateAsClientAsync(new SslClientAuthenticationOptions { TargetHost = Host }, token);
        stream = tls;
    }

    /// STARTTLS: everything from here on is encrypted.
    public async Task StartTlsAsync()
    {
        await connecting;
        start = end = 0;
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(60));
        try { await SecureAsync(timeout.Token); }
        catch (OperationCanceledException) { throw MailException.TimedOut(); }
        catch (Exception error) when (error is not MailException)
        {
            throw new MailException($"Couldn't encrypt the connection to {Host}: {error.Message}", true, inner: error);
        }
    }

    public void Close()
    {
        closed = true;
        try { stream?.Dispose(); } catch { }
        try { client.Dispose(); } catch { }
    }

    public void Dispose() => Close();

    public async Task WriteAsync(byte[] data)
    {
        await connecting;
        if (closed || stream == null) throw MailException.Closed();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(60));
        try
        {
            await stream.WriteAsync(data, timeout.Token);
            await stream.FlushAsync(timeout.Token);
        }
        catch (Exception error) { throw Lost(error); }
    }

    public Task WriteAsync(string text) => WriteAsync(Encoding.UTF8.GetBytes(text));

    /// The next line, without its CRLF.
    public async Task<byte[]> ReadLineAsync(double timeout = 60)
    {
        await connecting;
        while (true)
        {
            var at = buffer.AsSpan(start, end - start).IndexOf("\r\n"u8);
            if (at >= 0)
            {
                var line = buffer.AsSpan(start, at).ToArray();
                start += at + 2;
                return line;
            }
            if (end - start >= 50_000_000) throw MailException.TooLong();
            await FillAsync(timeout, 0);
        }
    }

    /// Exactly `count` bytes (an IMAP literal).
    public async Task<byte[]> ReadAsync(int count, double timeout = 120)
    {
        await connecting;
        while (end - start < count) await FillAsync(timeout, count);
        var chunk = buffer.AsSpan(start, count).ToArray();
        start += count;
        return chunk;
    }

    /// Reads whatever has arrived (at least one byte) onto the end of the buffer. `wanted`: room to make for a literal.
    async Task FillAsync(double timeout, int wanted)
    {
        if (closed || stream == null) throw MailException.Closed();
        // Room for at least 64 KB more (or the whole literal): move what's unread to the front, then grow if need be.
        var needed = Math.Max(end - start + 64 * 1024, wanted);
        if (buffer.Length - end < 64 * 1024 || buffer.Length < needed)
        {
            var size = buffer.Length;
            while (size < needed) size *= 2;
            var next = size == buffer.Length ? buffer : new byte[size];
            Buffer.BlockCopy(buffer, start, next, 0, end - start);
            buffer = next;
            end -= start;
            start = 0;
        }
        int count;
        using var cancel = new CancellationTokenSource(TimeSpan.FromSeconds(timeout));
        try { count = await stream.ReadAsync(buffer.AsMemory(end, Math.Min(buffer.Length - end, 1 << 20)), cancel.Token); }
        catch (Exception error) { throw Lost(error); }
        if (count == 0) throw MailException.Closed();
        end += count;
    }

    /// Anything that went wrong reading or writing, as a lost connection (in the system's words, as on the Mac).
    MailException Lost(Exception error) => error switch
    {
        MailException mail => mail,
        OperationCanceledException => MailException.TimedOut(),
        ObjectDisposedException => MailException.Closed(),
        _ => new MailException($"The connection to {Host} was lost: {error.Message}", true, inner: error),
    };
}

using System.Diagnostics;
using System.Text;

namespace DewMail.Model.Mail;

/// One piece of an IMAP reply: a word (`UID`, `\Seen`, `BODY[HEADER]`), a string or literal (bytes), a list, or NIL.
public abstract record ImapValue
{
    public sealed record Atom(string Word) : ImapValue;
    public sealed record String(byte[] Bytes) : ImapValue;
    public sealed record List(IReadOnlyList<ImapValue> Values) : ImapValue;
    public sealed record Nil : ImapValue;

    public static readonly ImapValue None = new Nil();

    public string? Text => this switch
    {
        Atom atom => atom.Word,
        String text => Decode(text.Bytes),
        _ => null,
    };

    public byte[]? Data => this switch
    {
        String text => text.Bytes,
        Atom atom => Encoding.UTF8.GetBytes(atom.Word),
        _ => null,
    };

    public IReadOnlyList<ImapValue> Items => this is List list ? list.Values : [];

    public ulong? Number => ulong.TryParse(Text, out var number) ? number : null;

    static readonly UTF8Encoding StrictUtf8 = new(false, true);

    /// UTF-8, or Latin-1 when it isn't (which can't fail).
    static string Decode(byte[] bytes)
    {
        try { return StrictUtf8.GetString(bytes); }
        catch (DecoderFallbackException) { return Encoding.Latin1.GetString(bytes); }
    }
}

/// Reads IMAP's syntax from a reply's raw bytes (literals included in place: `{12}\r\n` then 12 bytes).
public sealed class ImapParser(byte[] bytes)
{
    int at;

    public bool AtEnd { get { SkipSpaces(); return at >= bytes.Length; } }

    /// Everything left, as values.
    public List<ImapValue> All()
    {
        var output = new List<ImapValue>();
        while (!AtEnd && Next() is { } value) output.Add(value);
        return output;
    }

    public ImapValue? Next()
    {
        SkipSpaces();
        if (at >= bytes.Length) return null;
        switch (bytes[at])
        {
            case (byte)'(':
            {
                at++;
                var items = new List<ImapValue>();
                while (true)
                {
                    SkipSpaces();
                    if (at >= bytes.Length) break;
                    if (bytes[at] == ')') { at++; break; }
                    if (Next() is not { } value) break;
                    items.Add(value);
                }
                return new ImapValue.List(items);
            }
            case (byte)')':
                at++;
                return Next();
            case (byte)'"':
            {
                at++;
                var output = new List<byte>();
                while (at < bytes.Length && bytes[at] != '"')
                {
                    if (bytes[at] == '\\' && at + 1 < bytes.Length) at++;
                    output.Add(bytes[at]);
                    at++;
                }
                at++;
                return new ImapValue.String(output.ToArray());
            }
            case (byte)'{':
            {
                var close = at + 1;
                while (close < bytes.Length && bytes[close] != '}') close++;
                var digits = Encoding.UTF8.GetString(bytes, at + 1, Math.Min(close, bytes.Length) - (at + 1)).Replace("+", "");
                var count = int.TryParse(digits, out var n) ? n : 0;
                at = close + 1;
                if (at < bytes.Length && bytes[at] == 13) at++;
                if (at < bytes.Length && bytes[at] == 10) at++;
                at = Math.Min(at, bytes.Length);
                var stop = Math.Min(at + count, bytes.Length);
                var data = bytes[at..stop];
                at = stop;
                return new ImapValue.String(data);
            }
            default:
            {
                var begin = at;
                var depth = 0;
                while (at < bytes.Length)
                {
                    var b = bytes[at];
                    if (b == '[') depth++;
                    if (b == ']') depth--;
                    // A section's "<0.2048>" partial stays with its word, as does "(" inside "[...]".
                    if (depth <= 0 && (b == ' ' || b == '(' || b == ')' || b == 13 || b == 10)) break;
                    at++;
                }
                var word = Encoding.UTF8.GetString(bytes, begin, at - begin);
                return word.Equals("NIL", StringComparison.OrdinalIgnoreCase) ? ImapValue.None : new ImapValue.Atom(word);
            }
        }
    }

    void SkipSpaces()
    {
        while (at < bytes.Length && (bytes[at] == ' ' || bytes[at] == 13 || bytes[at] == 10)) at++;
    }
}

/// Where and as whom to sign in to an IMAP server.
public sealed record ImapLogin(string Host, int Port, string User, string Password);

/// A connection to an IMAP server (iCloud, Gmail over IMAP, others): signs in with the address and an app password,
/// and runs one command at a time. Reconnects by itself if the connection has gone.
public sealed class ImapClient(ImapLogin login)
{
    /// What SELECT says about a folder.
    public sealed class FolderState
    {
        public int Exists { get; set; }
        public ulong UidValidity { get; set; }
        public ulong UidNext { get; set; }
        public ulong? HighestModSeq { get; set; }
    }

    /// One message's FETCH reply.
    public sealed class Fetched(int sequence)
    {
        public int Sequence { get; set; } = sequence;
        public uint Uid { get; set; }
        /// Lower case, backslashes kept (`\seen`, `\flagged`, `$junk`).
        public HashSet<string> Flags { get; set; } = [];
        public int Size { get; set; }
        public DateTimeOffset? InternalDate { get; set; }
        /// Everything else, by its name as asked for (`BODY[HEADER]`, `BODY[TEXT]<0>`, `X-GM-THRID`…).
        public Dictionary<string, ImapValue> Items { get; } = new(StringComparer.OrdinalIgnoreCase);

        /// A section's bytes, by the start of its name (`BODY[HEADER` matches `BODY[HEADER.FIELDS (…)]`).
        public byte[]? Section(string prefix) =>
            Items.FirstOrDefault(item => item.Key.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)).Value?.Data;
    }

    /// One piece of a command: words sent as they are, a string (quoted if it can be, else a literal: non-ASCII,
    /// line breaks), or raw bytes as a literal. A plain C# string is words.
    public readonly struct Part
    {
        public enum Kinds { Text, String, Literal }
        public Kinds Kind { get; }
        public string Value { get; }
        public byte[] Bytes { get; }

        Part(Kinds kind, string value, byte[] bytes) { Kind = kind; Value = value; Bytes = bytes; }

        public static Part Text(string text) => new(Kinds.Text, text, []);
        /// Sent quoted if it can be, else as a literal (non-ASCII, quotes in passwords…).
        public static Part String(string text) => new(Kinds.String, text, []);
        public static Part Literal(byte[] data) => new(Kinds.Literal, "", data);
        public static implicit operator Part(string text) => Text(text);
    }

    /// One folder as LIST names it.
    public sealed record Folder(string Path, string Name, HashSet<string> Uses, bool Selectable)
    {
        // As the Mac's (Hashable): the same folder whatever set object its uses are in.
        public bool Equals(Folder? other) => other != null && Path == other.Path && Name == other.Name
                                             && Selectable == other.Selectable && Uses.SetEquals(other.Uses);
        public override int GetHashCode() => HashCode.Combine(Path, Name, Selectable, Uses.Count);
    }

    public ImapLogin Login { get; } = login;
    MailSocket? socket;
    int tag;
    /// One command at a time: a reply has to be read to its end before the next command goes.
    readonly SemaphoreSlim gate = new(1, 1);
    public HashSet<string> Capabilities { get; private set; } = [];
    public string? Selected { get; private set; }
    bool selectedReadOnly;

    // Connecting

    public async Task ConnectAsync()
    {
        await gate.WaitAsync();
        try { await ConnectCoreAsync(); }
        finally { gate.Release(); }
    }

    async Task ConnectCoreAsync()
    {
        if (socket != null) return;
        var fresh = new MailSocket(Login.Host, Login.Port, tls: true);
        socket = fresh;
        Selected = null;
        try
        {
            var greeting = Encoding.UTF8.GetString(await fresh.ReadLineAsync(30));
            if (!greeting.StartsWith("* OK", StringComparison.Ordinal) && !greeting.StartsWith("* PREAUTH", StringComparison.Ordinal))
                throw Refused(greeting);
            try
            {
                await CommandAsync(["LOGIN ", Part.String(Login.User), " ", Part.String(Login.Password)]);
            }
            catch (MailException error) when (!error.Lost)
            {
                var why = error.Reason ?? error.Message;
                throw new MailException($"Couldn't sign in to the mail server (check the address and app password): {why}", reason: why);
            }
            var lines = await CommandAsync(["CAPABILITY"]);
            Capabilities = lines.Select(line => Encoding.UTF8.GetString(line))
                .Where(text => text.StartsWith("CAPABILITY", StringComparison.OrdinalIgnoreCase))
                .SelectMany(text => text.Split(' ', StringSplitOptions.RemoveEmptyEntries).Skip(1))
                .Select(word => word.ToUpperInvariant())
                .ToHashSet();
        }
        catch
        {
            socket?.Close();
            socket = null;
            throw;
        }
    }

    public async Task LogoutAsync()
    {
        await gate.WaitAsync();
        try
        {
            if (socket != null)
            {
                try { await CommandAsync(["LOGOUT"]); } catch { }
            }
            socket?.Close();
            socket = null;
            Selected = null;
        }
        finally { gate.Release(); }
    }

    public bool IsGmail => Capabilities.Contains("X-GM-EXT-1");

    // Commands

    /// Runs a command; its untagged replies (without the "* "), with any literals included in place.
    /// Once more on a fresh connection if the old one had gone: closed, stopped answering, or lost from under it
    /// (after the PC has slept, or the network changed, the system reports a network error rather than a close).
    /// The server saying no (a tagged NO or BAD) isn't a connection problem and isn't retried.
    public async Task<List<byte[]>> RunAsync(params Part[] parts)
    {
        await gate.WaitAsync();
        try { return await RunCoreAsync(parts); }
        finally { gate.Release(); }
    }

    async Task<List<byte[]>> RunCoreAsync(Part[] parts)
    {
        var folder = Selected;
        try
        {
            await ConnectCoreAsync();
            return await CommandAsync(parts);
        }
        catch (Exception error) when (MailException.IsConnectionProblem(error))
        {
            Debug.WriteLine($"{Login.Host}: connection lost ({error.Message}); connecting again");
            Drop();
            await ConnectCoreAsync();
            if (folder != null) await SelectCoreAsync(folder, false);
            return await CommandAsync(parts);
        }
    }

    /// Forgets the connection (the next command makes a fresh one): it's gone, or may have (back from sleep).
    public void Drop()
    {
        socket?.Close();
        socket = null;
        Selected = null;
    }

    async Task<List<byte[]>> CommandAsync(Part[] parts)
    {
        try
        {
            return await SendAsync(parts);
        }
        catch (Exception error) when (MailException.IsConnectionProblem(error))
        {
            Drop();   // part-way through a reply, the connection can't be trusted again
            throw;
        }
    }

    static MailException Refused(string why) => new($"The mail server said no: {why}", reason: why);

    async Task<List<byte[]>> SendAsync(Part[] parts)
    {
        var socket = this.socket ?? throw MailException.Closed();
        tag++;
        var tagText = $"D{tag}";
        var literalPlus = Capabilities.Contains("LITERAL+");
        var pending = new MemoryStream();
        Append(pending, tagText + " ");
        foreach (var part in parts)
        {
            switch (part.Kind)
            {
                case Part.Kinds.Text:
                    Append(pending, part.Value);
                    break;
                case Part.Kinds.String:
                    if (part.Value.All(c => c < 128 && c != '\r' && c != '\n' && c != '\0'))
                        Append(pending, "\"" + part.Value.Replace("\\", "\\\\").Replace("\"", "\\\"") + "\"");
                    else
                        await SendLiteralAsync(Encoding.UTF8.GetBytes(part.Value), pending, literalPlus, socket);
                    break;
                case Part.Kinds.Literal:
                    await SendLiteralAsync(part.Bytes, pending, literalPlus, socket);
                    break;
            }
        }
        Append(pending, "\r\n");
        await socket.WriteAsync(pending.ToArray());
        var untagged = new List<byte[]>();
        var tagPrefix = Encoding.ASCII.GetBytes(tagText + " ");
        while (true)
        {
            var line = await socket.ReadLineAsync();
            // A line ending in {n} has n bytes of literal after it, then the rest of the reply.
            if (LiteralCount(line) != null)
            {
                var whole = new MemoryStream();
                whole.Write(line);
                while (LiteralCount(line) is { } count)
                {
                    whole.Write("\r\n"u8);
                    whole.Write(await socket.ReadAsync(count));
                    line = await socket.ReadLineAsync();
                    whole.Write(line);
                }
                line = whole.ToArray();
            }
            if (line.AsSpan().StartsWith("* "u8))
            {
                untagged.Add(line[2..]);
            }
            else if (line.AsSpan().StartsWith(tagPrefix))
            {
                var status = Encoding.UTF8.GetString(line, tagPrefix.Length, line.Length - tagPrefix.Length);
                if (status.StartsWith("OK", StringComparison.OrdinalIgnoreCase)) return untagged;
                throw Refused(status);
            }
            // "+ " continuation lines (IDLE, literals) and anything else are skipped here.
        }
    }

    static void Append(MemoryStream stream, string text) => stream.Write(Encoding.UTF8.GetBytes(text));

    static async Task SendLiteralAsync(byte[] data, MemoryStream pending, bool plus, MailSocket socket)
    {
        Append(pending, $"{{{data.Length}{(plus ? "+" : "")}}}\r\n");
        await socket.WriteAsync(pending.ToArray());
        pending.SetLength(0);
        if (!plus)
        {
            // Wait for the server's go-ahead ("+ …").
            while (true)
            {
                var line = await socket.ReadLineAsync();
                if (line.Length > 0 && line[0] == '+') break;
                if (!line.AsSpan().StartsWith("* "u8)) throw Refused(Encoding.UTF8.GetString(line));
            }
        }
        await socket.WriteAsync(data);
    }

    /// The n of a line ending in "{n}" (or "{n+}"), or null.
    static int? LiteralCount(byte[] line)
    {
        if (line.Length == 0 || line[^1] != '}') return null;
        var open = Array.LastIndexOf(line, (byte)'{');
        if (open < 0) return null;
        var digits = Encoding.UTF8.GetString(line, open + 1, line.Length - 1 - (open + 1)).Replace("+", "");
        return int.TryParse(digits, System.Globalization.NumberStyles.None, null, out var count) ? count : null;
    }

    // Folders

    public async Task<List<Folder>> FoldersAsync()
    {
        var lines = await RunAsync("LIST \"\" \"*\"");
        var folders = new List<Folder>();
        foreach (var line in lines)
        {
            var parser = new ImapParser(line);
            if (!string.Equals(parser.Next()?.Text, "LIST", StringComparison.OrdinalIgnoreCase)) continue;
            var attributes = (parser.Next()?.Items ?? []).Select(item => item.Text?.ToLowerInvariant().Trim('\\'))
                .OfType<string>().ToHashSet();
            parser.Next();   // the hierarchy delimiter
            if (parser.Next()?.Text is not { } path) continue;
            var uses = new HashSet<string>(attributes);
            if (path.Equals("INBOX", StringComparison.OrdinalIgnoreCase)) uses.Add("inbox");
            folders.Add(new Folder(path, DecodeFolderName(path), uses,
                !attributes.Contains("noselect") && !attributes.Contains("nonexistent")));
        }
        return folders;
    }

    public async Task<FolderState> SelectAsync(string folder, bool readOnly = false)
    {
        await gate.WaitAsync();
        try { return await SelectCoreAsync(folder, readOnly); }
        finally { gate.Release(); }
    }

    async Task<FolderState> SelectCoreAsync(string folder, bool readOnly)
    {
        var lines = await RunCoreAsync([Part.Text(readOnly ? "EXAMINE " : "SELECT "), Part.String(folder),
            Part.Text(Capabilities.Contains("CONDSTORE") ? " (CONDSTORE)" : "")]);
        Selected = folder;
        selectedReadOnly = readOnly;
        var state = new FolderState();
        foreach (var line in lines)
        {
            var text = Encoding.UTF8.GetString(line);
            var words = text.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (words.Length >= 2 && words[1].Equals("EXISTS", StringComparison.OrdinalIgnoreCase))
                state.Exists = int.TryParse(words[0], out var exists) ? exists : 0;

            ulong? Code(string name)
            {
                var at = text.IndexOf($"[{name} ", StringComparison.OrdinalIgnoreCase);
                if (at < 0) return null;
                var digits = new string(text[(at + name.Length + 2)..].TakeWhile(char.IsAsciiDigit).ToArray());
                return ulong.TryParse(digits, out var value) ? value : null;
            }
            state.UidValidity = Code("UIDVALIDITY") ?? state.UidValidity;
            state.UidNext = Code("UIDNEXT") ?? state.UidNext;
            state.HighestModSeq = Code("HIGHESTMODSEQ") ?? state.HighestModSeq;
        }
        return state;
    }

    /// Opens a folder for reading and changing, unless it's already the open one.
    public async Task UseAsync(string folder)
    {
        await gate.WaitAsync();
        try
        {
            if (Selected != folder || selectedReadOnly) await SelectCoreAsync(folder, false);
        }
        finally { gate.Release(); }
    }

    // Messages

    public async Task<List<uint>> UidSearchAsync(params Part[] criteria)
    {
        var lines = await RunAsync([Part.Text("UID SEARCH "), .. criteria]);
        return lines.SelectMany(line =>
        {
            var words = Encoding.UTF8.GetString(line).Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (words.Length == 0 || !words[0].Equals("SEARCH", StringComparison.OrdinalIgnoreCase)) return Enumerable.Empty<uint>();
            return words.Skip(1).Select(word => uint.TryParse(word, out var uid) ? uid : (uint?)null).OfType<uint>();
        }).ToList();
    }

    /// `items` goes inside the parentheses as it is ("UID FLAGS BODY.PEEK[HEADER]"); a modifier can be slipped in
    /// after them the Mac's way ("UID FLAGS) (CHANGEDSINCE 123").
    public async Task<List<Fetched>> UidFetchAsync(string set, string items)
    {
        if (set.Length == 0) return [];
        var lines = await RunAsync(Part.Text($"UID FETCH {set} ({items})"));
        return lines.Select(ParseFetched).OfType<Fetched>().ToList();
    }

    /// One untagged FETCH reply ("12 FETCH (UID 345 FLAGS (\Seen) …)"), or null if it's something else.
    public static Fetched? ParseFetched(byte[] line)
    {
        var parser = new ImapParser(line);
        if (parser.Next()?.Number is not { } sequence
            || !string.Equals(parser.Next()?.Text, "FETCH", StringComparison.OrdinalIgnoreCase)) return null;
        var output = new Fetched((int)sequence);
        var values = parser.Next()?.Items ?? [];
        for (var i = 0; i + 1 < values.Count; i += 2)
        {
            var key = values[i].Text ?? "";
            var value = values[i + 1];
            switch (key.ToUpperInvariant())
            {
                case "UID": output.Uid = (uint)(value.Number ?? 0); break;
                case "FLAGS": output.Flags = value.Items.Select(flag => flag.Text?.ToLowerInvariant()).OfType<string>().ToHashSet(); break;
                case "RFC822.SIZE": output.Size = (int)(value.Number ?? 0); break;
                case "INTERNALDATE": output.InternalDate = value.Text is { } text ? ParseInternalDate(text) : null; break;
                default: output.Items[key] = value; break;
            }
        }
        return output;
    }

    /// `change`: "+FLAGS.SILENT (\Seen)" and the like.
    public async Task UidStoreAsync(string set, string change)
    {
        if (set.Length == 0) return;
        await RunAsync(Part.Text($"UID STORE {set} {change}"));
    }

    /// Moves messages to another folder (MOVE where the server has it; otherwise copy, mark deleted and expunge).
    public async Task UidMoveAsync(string set, string folder)
    {
        if (set.Length == 0) return;
        if (Capabilities.Contains("MOVE"))
        {
            await RunAsync(Part.Text($"UID MOVE {set} "), Part.String(folder));
        }
        else
        {
            await RunAsync(Part.Text($"UID COPY {set} "), Part.String(folder));
            await UidStoreAsync(set, "+FLAGS.SILENT (\\Deleted)");
            await ExpungeAsync(set);
        }
    }

    public async Task UidCopyAsync(string set, string folder)
    {
        if (set.Length == 0) return;
        await RunAsync(Part.Text($"UID COPY {set} "), Part.String(folder));
    }

    /// UID EXPUNGE of just these where the server can (UIDPLUS); otherwise EXPUNGE, of everything marked deleted.
    public async Task ExpungeAsync(string set)
    {
        if (Capabilities.Contains("UIDPLUS")) await RunAsync(Part.Text($"UID EXPUNGE {set}"));
        else await RunAsync("EXPUNGE");
    }

    /// Adds a message to a folder (a draft to Drafts, a sent email to Sent). Returns its UID when the server says
    /// (it never does yet: always null, as on the Mac).
    public async Task<uint?> AppendAsync(byte[] message, string folder, IEnumerable<string> flags)
    {
        await RunAsync(Part.Text("APPEND "), Part.String(folder), Part.Text($" ({string.Join(" ", flags)}) "), Part.Literal(message));
        return null;
    }

    // Names and dates

    /// IMAP's folder names are "modified UTF-7" ("Entw&APw-rfe" is "Entwürfe").
    public static string DecodeFolderName(string path)
    {
        var output = new StringBuilder();
        var rest = path;
        while (rest.IndexOf('&') is var amp and >= 0)
        {
            output.Append(rest, 0, amp);
            var dash = rest.IndexOf('-', amp);
            if (dash < 0) { output.Append(rest, amp, rest.Length - amp); return output.ToString(); }
            var encoded = rest[(amp + 1)..dash];
            if (encoded.Length == 0)
            {
                output.Append('&');
            }
            else
            {
                var base64 = encoded.Replace(',', '/');
                while (base64.Length % 4 != 0) base64 += "=";
                try { output.Append(Encoding.BigEndianUnicode.GetString(Convert.FromBase64String(base64))); }
                catch (FormatException) { }
            }
            rest = rest[(dash + 1)..];
        }
        return output.Append(rest).ToString();
    }

    public static string EncodeFolderName(string name)
    {
        var output = new StringBuilder();
        var pending = new StringBuilder();
        void Flush()
        {
            if (pending.Length == 0) return;
            var data = Encoding.BigEndianUnicode.GetBytes(pending.ToString());
            output.Append('&').Append(Convert.ToBase64String(data).Replace('/', ',').Replace("=", "")).Append('-');
            pending.Clear();
        }
        foreach (var character in name)
        {
            if (character == '&') { Flush(); output.Append("&-"); }
            else if (character is >= (char)0x20 and <= (char)0x7E) { Flush(); output.Append(character); }
            else pending.Append(character);
        }
        Flush();
        return output.ToString();
    }

    /// "17-Jul-1996 02:44:25 -0700"
    public static DateTimeOffset? ParseInternalDate(string text)
    {
        var words = text.Trim().Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (words.Length != 3) return null;
        var date = words[0].Split('-');
        return date.Length == 3 ? Mime.DateFromParts(date[0], date[1], date[2], words[1], words[2]) : null;
    }
}

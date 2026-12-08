using System.Globalization;

namespace DewMail.Model;

/// A calendar invitation inside an email (iCalendar, as Google Calendar, Outlook and Apple send them): what, when,
/// where, who from, and enough to answer it. Ported from Invite.swift.
public sealed class Invite
{
    public enum InviteKind { Request, Cancelled, Other }

    public enum Answer { Accepted, Tentative, Declined }

    public InviteKind Kind { get; private init; }
    public string Uid { get; private init; } = "";
    public string Summary { get; private init; } = "";
    public string? Location { get; private init; }
    public Person? Organizer { get; private init; }
    public DateTime? Start { get; private init; }   // local time
    public DateTime? End { get; private init; }
    public bool AllDay { get; private init; }
    public int Sequence { get; private init; }
    /// Which occurrence of a repeating event this is about (null: the event, or all of it).
    public DateTime? Occurrence { get; private init; }
    /// The event's lines as they came, copied into a reply (start, end, which occurrence, organizer).
    Dictionary<string, string> lines = [];

    public static string Title(Answer a) => a switch { Answer.Accepted => "Accept", Answer.Tentative => "Maybe", _ => "Decline" };
    public static string Done(Answer a) => a switch { Answer.Accepted => "Going", Answer.Tentative => "Maybe", _ => "Not going" };
    public static string Glyph(Answer a) => a switch { Answer.Accepted => "\uE73E", Answer.Tentative => "\uE897", _ => "\uE711" };
    /// Google Calendar's and iCalendar's words.
    public static string Status(Answer a) => a switch { Answer.Accepted => "accepted", Answer.Tentative => "tentative", _ => "declined" };
    static string PartStat(Answer a) => a switch { Answer.Accepted => "ACCEPTED", Answer.Tentative => "TENTATIVE", _ => "DECLINED" };
    public static string SubjectWord(Answer a) => a switch { Answer.Accepted => "Accepted", Answer.Tentative => "Tentatively Accepted", _ => "Declined" };

    public static Invite? Parse(string text)
    {
        // Long lines are folded onto the next, which starts with a space or tab.
        var unfolded = text.Replace("\r\n", "\n").Replace("\n ", "").Replace("\n\t", "");
        string method = "", uid = "", summary = "";
        string? location = null;
        Person? organizer = null;
        DateTime? start = null, end = null, occurrence = null;
        bool allDay = false, inEvent = false, found = false;
        var sequence = 0;
        var lines = new Dictionary<string, string>();
        foreach (var line in unfolded.Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            if (ValueStart(line) is not { } colon) continue;
            var head = line[..colon];
            var value = line[(colon + 1)..];
            var name = head.Split(';')[0].ToUpperInvariant();
            if (name == "METHOD") { method = value.ToUpperInvariant(); continue; }
            if (name == "BEGIN" && value.Equals("VEVENT", StringComparison.OrdinalIgnoreCase)) { if (found) break; inEvent = found = true; continue; }
            if (name == "END" && value.Equals("VEVENT", StringComparison.OrdinalIgnoreCase)) { inEvent = false; continue; }
            if (!inEvent) continue;
            switch (name)
            {
                case "UID": uid = value; break;
                case "SUMMARY": summary = Unescape(value); break;
                case "LOCATION": location = Unescape(value) is { Length: > 0 } l ? l : null; break;
                case "SEQUENCE": int.TryParse(value, out sequence); break;
                case "ORGANIZER":
                    organizer = new Person(Parameter("CN", head) ?? "", value.Replace("mailto:", "", StringComparison.OrdinalIgnoreCase));
                    lines[name] = line;
                    break;
                case "DTSTART": (start, allDay) = Date(value, head); lines[name] = line; break;
                case "DTEND": end = Date(value, head).Item1; lines[name] = line; break;
                case "RECURRENCE-ID": occurrence = Date(value, head).Item1; lines[name] = line; break;
            }
        }
        if (!found || uid.Length == 0) return null;
        return new Invite
        {
            Kind = method == "CANCEL" ? InviteKind.Cancelled : method is "REQUEST" or "" ? InviteKind.Request : InviteKind.Other,
            Uid = uid, Summary = summary.Length == 0 ? "(No title)" : summary, Location = location, Organizer = organizer,
            Start = start, End = end, AllDay = allDay, Sequence = sequence, Occurrence = occurrence, lines = lines,
        };
    }

    /// When, in words: "Wed 3 Dec, 14:00 – 15:00", or the day(s) for an all-day event.
    public string When
    {
        get
        {
            if (Start is not { } start) return "";
            static string Day(DateTime d) => d.ToString("ddd d MMM", CultureInfo.CurrentCulture);
            static string Time(DateTime d) => d.ToString("t", CultureInfo.CurrentCulture);
            if (AllDay)
            {
                var last = End?.AddSeconds(-1) ?? start;   // all-day ends are exclusive
                return start.Date == last.Date ? $"{Day(start)}, all day" : $"{Day(start)} – {Day(last)}";
            }
            if (End is not { } end) return $"{Day(start)}, {Time(start)}";
            var to = start.Date == end.Date ? Time(end) : $"{Day(end)} {Time(end)}";
            return $"{Day(start)}, {Time(start)} – {to}";
        }
    }

    /// An emailed answer (iCalendar REPLY), for organizers whose calendars take answers by email.
    public string Reply(Answer answer, Person me)
    {
        var stamp = DateTime.UtcNow.ToString("yyyyMMdd'T'HHmmss'Z'", CultureInfo.InvariantCulture);
        var name = me.Name.Length == 0 ? "" : $";CN=\"{me.Name.Replace("\"", "")}\"";
        var body = new List<string>
        {
            "BEGIN:VCALENDAR", "PRODID:-//Dew Mail//EN", "VERSION:2.0", "METHOD:REPLY", "BEGIN:VEVENT",
            $"UID:{Uid}", $"DTSTAMP:{stamp}", $"SEQUENCE:{Sequence}", $"SUMMARY:{Escape(Summary)}",
        };
        body.AddRange(new[] { "DTSTART", "DTEND", "RECURRENCE-ID", "ORGANIZER" }.Where(lines.ContainsKey).Select(k => lines[k]));
        body.Add($"ATTENDEE;PARTSTAT={PartStat(answer)}{name}:mailto:{me.Email}");
        body.AddRange(["END:VEVENT", "END:VCALENDAR"]);
        return string.Join("\r\n", body) + "\r\n";
    }

    // Reading iCalendar

    /// Where the value starts: the first colon outside a quoted parameter.
    static int? ValueStart(string line)
    {
        var quoted = false;
        for (var i = 0; i < line.Length; i++)
        {
            if (line[i] == '"') quoted = !quoted;
            else if (line[i] == ':' && !quoted) return i;
        }
        return null;
    }

    static string? Parameter(string name, string head)
    {
        foreach (var part in head.Split(';').Skip(1))
        {
            var pair = part.Split('=', 2);
            if (pair.Length == 2 && pair[0].Equals(name, StringComparison.OrdinalIgnoreCase)) return pair[1].Trim('"');
        }
        return null;
    }

    /// "20261203T140000Z", "20261203T140000" in a named time zone, or "20261203" (all day). Returned in local time.
    static (DateTime?, bool) Date(string value, string head)
    {
        var invariant = CultureInfo.InvariantCulture;
        if (value.Length == 8)
            return (DateTime.TryParseExact(value, "yyyyMMdd", invariant, DateTimeStyles.None, out var day) ? day : null, true);
        if (value.EndsWith('Z'))
            return (DateTime.TryParseExact(value, "yyyyMMdd'T'HHmmss'Z'", invariant, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out var utc)
                ? utc.ToLocalTime() : null, false);
        if (!DateTime.TryParseExact(value, "yyyyMMdd'T'HHmmss", invariant, DateTimeStyles.None, out var wall)) return (null, false);
        if (Parameter("TZID", head) is { } id && Zone(id) is { } zone)
        {
            try { return (TimeZoneInfo.ConvertTime(DateTime.SpecifyKind(wall, DateTimeKind.Unspecified), zone, TimeZoneInfo.Local), false); }
            catch { }
        }
        return (wall, false);
    }

    /// iCalendar time zones: usually IANA names ("Europe/London"); Outlook uses Windows ones. Windows knows both.
    static TimeZoneInfo? Zone(string id)
    {
        try { return TimeZoneInfo.FindSystemTimeZoneById(id); }
        catch { return null; }
    }

    static string Unescape(string text) =>
        text.Replace("\\n", "\n").Replace("\\N", "\n").Replace("\\,", ",").Replace("\\;", ";").Replace("\\\\", "\\");

    static string Escape(string text) =>
        text.Replace("\\", "\\\\").Replace(";", "\\;").Replace(",", "\\,").Replace("\n", "\\n");
}

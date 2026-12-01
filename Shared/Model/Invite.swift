import Foundation

/// A calendar invitation inside an email (iCalendar, as Google Calendar, Outlook and Apple send them): what, when,
/// where, who from, and enough to answer it.
struct Invite: Hashable {
    enum Kind { case request, cancelled, other }
    enum Answer: String, CaseIterable, Identifiable {
        case accepted, tentative, declined
        var id: String { rawValue }
        var title: String { switch self { case .accepted: "Accept"; case .tentative: "Maybe"; case .declined: "Decline" } }
        var done: String { switch self { case .accepted: "Going"; case .tentative: "Maybe"; case .declined: "Not going" } }
        var symbol: String { switch self { case .accepted: "checkmark"; case .tentative: "questionmark"; case .declined: "xmark" } }
        /// iCalendar's word, for a reply by email.
        var partstat: String { switch self { case .accepted: "ACCEPTED"; case .tentative: "TENTATIVE"; case .declined: "DECLINED" } }
        /// The reply's subject, as calendar apps write it.
        var subjectWord: String { switch self { case .accepted: "Accepted"; case .tentative: "Tentatively Accepted"; case .declined: "Declined" } }
    }

    var kind: Kind
    var uid: String
    var summary: String
    var location: String?
    var organizer: Person?
    var start: Date?
    var end: Date?
    var allDay = false
    var sequence = 0
    /// Which occurrence of a repeating event this is about (nil: the event, or all of it).
    var occurrence: Date?
    /// The event's lines as they came, copied into a reply (start, end, which occurrence, organizer).
    var lines: [String: String] = [:]

    init?(_ text: String) {
        // Long lines are folded onto the next, which starts with a space or tab.
        let unfolded = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n ", with: "").replacingOccurrences(of: "\n\t", with: "")
        var method = "", inEvent = false, found = false
        var uid = "", summary = "", location: String?, organizer: Person?, start: Date?, end: Date?, allDay = false, sequence = 0
        var occurrence: Date?
        var lines: [String: String] = [:]
        for line in unfolded.split(separator: "\n").map(String.init) {
            guard let colon = Self.valueStart(line) else { continue }
            let head = String(line[..<colon]), value = String(line[line.index(after: colon)...])
            let name = head.split(separator: ";").first.map { String($0).uppercased() } ?? ""
            if name == "METHOD" { method = value.uppercased(); continue }
            if name == "BEGIN", value.uppercased() == "VEVENT" { if found { break }; inEvent = true; found = true; continue }
            if name == "END", value.uppercased() == "VEVENT" { inEvent = false; continue }
            guard inEvent else { continue }
            switch name {
            case "UID": uid = value
            case "SUMMARY": summary = Self.unescape(value)
            case "LOCATION": location = Self.unescape(value).nilIfEmpty
            case "SEQUENCE": sequence = Int(value) ?? 0
            case "ORGANIZER":
                let address = value.replacingOccurrences(of: "mailto:", with: "", options: .caseInsensitive)
                organizer = Person(name: Self.parameter("CN", in: head) ?? "", email: address)
                lines[name] = line
            case "DTSTART":
                (start, allDay) = Self.date(value, head)
                lines[name] = line
            case "DTEND":
                end = Self.date(value, head).0
                lines[name] = line
            case "RECURRENCE-ID":
                occurrence = Self.date(value, head).0
                lines[name] = line
            default: break
            }
        }
        guard found, !uid.isEmpty else { return nil }
        kind = method == "CANCEL" ? .cancelled : (method == "REQUEST" || method.isEmpty) ? .request : .other
        (self.uid, self.summary, self.location, self.organizer, self.start, self.end, self.allDay, self.sequence, self.lines)
            = (uid, summary.isEmpty ? "(No title)" : summary, location, organizer, start, end, allDay, sequence, lines)
        self.occurrence = occurrence
    }

    /// When, in words: "Wed 3 Dec, 14:00 – 15:00", or the day(s) for an all-day event.
    var when: String {
        guard let start else { return "" }
        if allDay {
            let last = end.map { $0.addingTimeInterval(-1) } ?? start   // all-day ends are exclusive
            let day = start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            return Calendar.current.isDate(start, inSameDayAs: last) ? "\(day), all day"
                : "\(day) – \(last.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))"
        }
        let day = start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        let from = start.formatted(date: .omitted, time: .shortened)
        guard let end else { return "\(day), \(from)" }
        let to = Calendar.current.isDate(start, inSameDayAs: end) ? end.formatted(date: .omitted, time: .shortened)
            : end.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
        return "\(day), \(from) – \(to)"
    }

    /// An emailed answer (iCalendar REPLY), for organizers whose calendars take answers by email.
    func reply(_ answer: Answer, from me: Person) -> String {
        let stamp = Self.utc.string(from: .now)
        let name = me.name.isEmpty ? "" : ";CN=\"\(me.name.replacingOccurrences(of: "\"", with: ""))\""
        var body = ["BEGIN:VCALENDAR", "PRODID:-//Dew Mail//EN", "VERSION:2.0", "METHOD:REPLY", "BEGIN:VEVENT",
                    "UID:\(uid)", "DTSTAMP:\(stamp)", "SEQUENCE:\(sequence)", "SUMMARY:\(Self.escape(summary))"]
        body += ["DTSTART", "DTEND", "RECURRENCE-ID", "ORGANIZER"].compactMap { lines[$0] }
        body.append("ATTENDEE;PARTSTAT=\(answer.partstat)\(name):mailto:\(me.email)")
        body += ["END:VEVENT", "END:VCALENDAR"]
        return body.joined(separator: "\r\n") + "\r\n"
    }

    // MARK: Reading iCalendar

    /// Where the value starts: the first colon outside a quoted parameter.
    private static func valueStart(_ line: String) -> String.Index? {
        var quoted = false
        for index in line.indices {
            if line[index] == "\"" { quoted.toggle() } else if line[index] == ":", !quoted { return index }
        }
        return nil
    }

    private static func parameter(_ name: String, in head: String) -> String? {
        for part in head.split(separator: ";").dropFirst() {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2, pair[0].uppercased() == name { return pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        }
        return nil
    }

    private static let utc: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter
    }()

    /// "20261203T140000Z", "20261203T140000" in a named time zone, or "20261203" (all day).
    private static func date(_ value: String, _ head: String) -> (Date?, Bool) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if value.count == 8 {
            formatter.dateFormat = "yyyyMMdd"
            formatter.timeZone = .current
            return (formatter.date(from: value), true)
        }
        if value.hasSuffix("Z") { return (utc.date(from: value), false) }
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        formatter.timeZone = parameter("TZID", in: head).flatMap(zone) ?? .current
        return (formatter.date(from: value), false)
    }

    /// iCalendar time zones: usually standard names; Outlook uses Windows ones.
    private static func zone(_ id: String) -> TimeZone? {
        if let zone = TimeZone(identifier: id) { return zone }
        let windows = ["GMT Standard Time": "Europe/London", "Greenwich Standard Time": "Atlantic/Reykjavik",
                       "W. Europe Standard Time": "Europe/Berlin", "Romance Standard Time": "Europe/Paris",
                       "Central Europe Standard Time": "Europe/Budapest", "E. Europe Standard Time": "Europe/Chisinau",
                       "Eastern Standard Time": "America/New_York", "Central Standard Time": "America/Chicago",
                       "Mountain Standard Time": "America/Denver", "Pacific Standard Time": "America/Los_Angeles",
                       "India Standard Time": "Asia/Kolkata", "AUS Eastern Standard Time": "Australia/Sydney", "UTC": "UTC"]
        return windows[id].flatMap(TimeZone.init(identifier:))
    }

    private static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\,", with: ",").replacingOccurrences(of: "\\;", with: ";")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: "\n", with: "\\n")
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

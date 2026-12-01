import Foundation

/// Answering an invitation on your Google Calendar: finds the event (by the invitation's ID) and sets your answer,
/// and Google tells the organizer, as Gmail's own Yes / Maybe / No do.
@MainActor
struct CalendarAPI {
    let auth: GoogleAuth
    private static let events = "https://www.googleapis.com/calendar/v3/calendars/primary/events"

    enum CalendarError: Error { case unavailable }

    /// Sets your answer. `false`: the event isn't on your calendar (or you're not on its guest list), so it needs
    /// answering by email instead.
    func answer(_ invite: Invite, _ answer: Invite.Answer) async throws -> Bool {
        var search = URLComponents(string: Self.events)!
        search.queryItems = [.init(name: "iCalUID", value: invite.uid)]
        let items = try await request(URLRequest(url: search.url!))["items"] as? [[String: Any]] ?? []
        let event: [String: Any]?
        if let occurrence = invite.occurrence {
            event = items.first { item in
                let original = item["originalStartTime"] as? [String: Any]
                let when = (original?["dateTime"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
                return when.map { abs($0.timeIntervalSince(occurrence)) < 1 } ?? false
            }
        } else {
            event = items.first { $0["recurringEventId"] == nil } ?? items.first
        }
        guard let event, let id = event["id"] as? String,
              var attendees = event["attendees"] as? [[String: Any]],
              let mine = attendees.firstIndex(where: { $0["self"] as? Bool == true }) else { return false }
        attendees[mine]["responseStatus"] = answer.rawValue
        var update = URLRequest(url: URL(string: "\(Self.events)/\(id)?sendUpdates=all")!)
        update.httpMethod = "PATCH"
        update.setValue("application/json", forHTTPHeaderField: "Content-Type")
        update.httpBody = try JSONSerialization.data(withJSONObject: ["attendees": attendees])
        _ = try await request(update)
        return true
    }

    private func request(_ request: URLRequest) async throws -> [String: Any] {
        var request = request
        request.setValue("Bearer " + (try await auth.calendarToken()), forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0) else { throw CalendarError.unavailable }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

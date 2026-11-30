import SwiftUI

/// Newton-style avatar: the initial in the person's colour, inside a thin ring of it.
struct Avatar: View {
    let person: Person
    var size: CGFloat = 30

    var body: some View {
        Text(String(person.initials.prefix(1)))
            .font(.system(size: size * 0.44, weight: .medium))
            .foregroundStyle(person.color)
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(person.color.opacity(0.7), lineWidth: max(1.2, size * 0.045)))
            .accessibilityHidden(true)
    }
}

/// How a sent email is doing, in words and a small icon (only for emails sent with Track on).
struct TrackingBadge: View {
    let tracking: Tracking
    var long = false

    var body: some View {
        Label(text, systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .font(.system(size: long ? 12 : 11, weight: .medium))
            .foregroundStyle(tracking.status >= .opened ? Theme.opened : Color.secondary)
            .lineLimit(1)
    }

    private var symbol: String {
        switch tracking.status {
        case .sent, .delivered: "drop"
        case .opened: "drop.fill"
        case .clicked: "arrow.up.right.circle.fill"
        }
    }

    private var text: String {
        switch tracking.status {
        case .sent: return "Sent"
        case .delivered: return "Delivered"
        case .opened, .clicked:
            var words = tracking.status == .clicked ? "Clicked" : "Opened"
            if long, let opened = tracking.openedAt { words += " " + opened.formatted(.relative(presentation: .named)) }
            if long, tracking.opens > 1 { words += " · \(tracking.opens) times" }
            if long, let link = tracking.clicked { words += " · \(link)" }
            return words
        }
    }
}

/// A key shown on a button, Orvia-style ("Archive  E").
struct KeyHint: View {
    let key: String
    var body: some View {
        #if os(macOS)
        Text(key)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 16)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        #endif
    }
}

extension Date {
    /// Newton-style list time: 9:41 today, Yesterday, Mon this week, else 12 Nov.
    var listTime: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) { return formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(self) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: self, to: .now).day, days < 7 { return formatted(.dateTime.weekday(.abbreviated)) }
        return formatted(.dateTime.day().month(.abbreviated))
    }
}

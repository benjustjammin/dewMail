import Foundation

/// Made-up mail for judging the design before Gmail is connected (no real people or addresses).
enum SampleMail {
    /// A reply started in the "Cable for Thursday" conversation (sample mode's draft card).
    static let sampleDrafts = [DraftSummary(id: "d1", threadID: "t3", to: "tom@hughes-electrical.example", subject: "Re: Cable for Thursday",
                                            snippet: "Yes please, grab the RCBOs too. I'll settle up with you on", date: .now.addingTimeInterval(-600))]

    static let me = Person(name: "Ben", email: "ben@example.com")

    static func threads() -> [MailThread] {
        let now = Date.now
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        let sarah = Person(name: "Sarah Mitchell", email: "sarah@northfield-build.example")
        let tom = Person(name: "Tom Hughes", email: "tom@hughes-electrical.example")
        let priya = Person(name: "Priya Shah", email: "priya@ledgerline.example")
        let site = Person(name: "Site Bookings", email: "bookings@kettering-depot.example")
        let james = Person(name: "James Carter", email: "james.carter@example.net")
        let news = Person(name: "Trade Weekly", email: "news@tradeweekly.example")
        let anna = Person(name: "Anna Lewis", email: "anna@lewis-homes.example")

        return [
            MailThread(id: "t1", subject: "Signed quote: Grafton Underwood rewire", messages: [
                Message(id: "m1", from: me, to: [sarah], date: ago(30),
                        body: "Hi Sarah,\n\nAttached is the quote for the full rewire, including the new consumer unit and EV charger. Happy to walk through it on site Thursday.\n\nThanks,\nBen",
                        isFromMe: true, tracking: Tracking(status: .clicked, openedAt: ago(26), opens: 3, clicked: "Quote-1142.pdf", recipients: [
                            RecipientTracking(trackID: "r1", name: "Sarah Mitchell", email: "sarah@northfield-build.example", status: .clicked,
                                              openedAt: ago(26), opens: 2, repliedAt: ago(2.1)),
                            RecipientTracking(trackID: "r2", name: "Mark Hill", email: "mark@northfield-build.example", status: .opened,
                                              openedAt: ago(6), opens: 1),
                            RecipientTracking(trackID: "r3", name: "Accounts", email: "accounts@northfield-build.example")],
                        events: [
                            TrackEvent(kind: .delivered, at: ago(29.9), device: "apple-private", who: "accounts@northfield-build.example"), TrackEvent(kind: .opened, at: ago(26), device: "gmail", who: "sarah@northfield-build.example"),
                            TrackEvent(kind: .clicked, at: ago(25.9), detail: "https://example.com/Quote-1142.pdf", device: "iphone", who: "sarah@northfield-build.example"),
                            TrackEvent(kind: .opened, at: ago(6), device: "pc", who: "mark@northfield-build.example"), TrackEvent(kind: .opened, at: ago(1.5), device: "mac", who: "sarah@northfield-build.example")])),
                Message(id: "m2", from: sarah, to: [me], date: ago(2.1),
                        body: "Hi Ben,\n\nAll looks good, signed copy attached. Can you start on the 8th? The kitchen fitters are in from the 15th so we'd need first fix done by then.\n\nSarah\n\nOn Sun, 29 Nov 2026 at 07:41, Ben <ben@example.com> wrote:\n> Hi Sarah,\n>\n> Attached is the quote for the full rewire, including the new consumer unit and EV charger.\n>\n> Thanks,\n> Ben",
                        attachments: [
                            MailAttachment(id: "a1", messageID: "m2", name: "Signed quote 1142.txt", type: "text/plain", size: 214,
                                           data: Data("Quote 1142: Grafton Underwood rewire\nSigned: Sarah Mitchell\nStart: 8th\n".utf8)),
                            MailAttachment(id: "a2", messageID: "m2", name: "Kitchen layout.txt", type: "text/plain", size: 96,
                                           data: Data("Kitchen layout: sockets on the island, under-cabinet lights, cooker on 6mm.\n".utf8)),
                        ]),
            ], isStarred: true, isUnread: true),
            MailThread(id: "t2", subject: "Invoice 3381 overdue", messages: [
                Message(id: "m3", from: priya, to: [me], date: ago(5),
                        body: "Hi Ben, a quick reminder that invoice 3381 (£1,240.00) was due last Friday. Could you let me know when we can expect payment? Many thanks, Priya"),
            ], isStarred: true),
            MailThread(id: "t3", subject: "Re: Cable for Thursday", messages: [
                Message(id: "m4", from: me, to: [tom], date: ago(9), body: "Tom, can you bring 2 drums of 2.5mm T&E and the 6mm for the cooker? Cheers", isFromMe: true,
                        tracking: Tracking(status: .opened, openedAt: ago(8), opens: 1)),
                Message(id: "m5", from: tom, to: [me], date: ago(1.2), body: "Yep sorted, I'll be there for 7:30. Do you want me to pick up the RCBOs as well?"),
            ], isUnread: true),
            MailThread(id: "t4", subject: "Your slot is confirmed: Mon 9:00", messages: [
                Message(id: "m6", from: site, to: [me], date: ago(3.5), body: "Your collection slot at Kettering depot is confirmed for Monday at 9:00. Bring your booking reference KD-55821."),
            ]),
            MailThread(id: "t5", subject: "Fault on the garage circuit", messages: [
                Message(id: "m7", from: james, to: [me], date: ago(20), body: "Hi, the garage circuit keeps tripping when the freezer kicks in. Any chance you could have a look this week? I'm in most afternoons."),
            ], isUnread: true),
            MailThread(id: "t6", subject: "Proposal for the new build, plots 4–7", messages: [
                Message(id: "m8", from: me, to: [anna], date: ago(28), body: "Hi Anna, as promised here's the proposal for plots 4–7. Let me know if you'd like any changes. Ben", isFromMe: true,
                        tracking: Tracking(status: .delivered)),
            ], isArchived: true, labels: ["SENT"]),   // sent and not replied to: only in the inbox when Sent is shown there
            MailThread(id: "t8", subject: "Invitation: Site meeting: plots 4–7", messages: [
                Message(id: "m12", from: anna, to: [me], date: ago(3), body: "Anna Lewis has invited you to a site meeting on Thursday.",
                        calendar: "BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:sample-site-meeting\r\nSUMMARY:Site meeting: plots 4–7\r\nDTSTART;TZID=Europe/London:20261203T100000\r\nDTEND;TZID=Europe/London:20261203T110000\r\nLOCATION:Plot 4\\, Kettering Road\r\nORGANIZER;CN=Anna Lewis:mailto:anna@lewis-homes.example\r\nSEQUENCE:0\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"),
            ], isUnread: true),
            MailThread(id: "t7", subject: "This week: price rises on copper cable", messages: [
                Message(id: "m9", from: news, to: [me], date: ago(40), body: "Copper prices jumped again this month. Here's what it means for your quotes, plus five tools worth a look.",
                        html: "<h2 style='margin:0 0 8px;font:600 18px -apple-system'>Copper's up again</h2><img src='https://example.com/tracker.png' width='1' height='1'><p>Copper prices jumped <b>8%</b> this month. Here's what it means for your quotes, plus <a href='https://example.com/tools'>five tools worth a look</a>.</p><table style='border-collapse:collapse'><tr><td style='padding:4px 10px;border:1px solid #ddd'>2.5mm T&amp;E</td><td style='padding:4px 10px;border:1px solid #ddd'>£74.10</td></tr><tr><td style='padding:4px 10px;border:1px solid #ddd'>6mm T&amp;E</td><td style='padding:4px 10px;border:1px solid #ddd'>£162.00</td></tr></table><table width='640' style='margin-top:12px;background:#eef3fb'><tr><td style='padding:12px'>A designed newsletter block, 640 pixels wide, as many are: it shrinks to fit rather than being cut off at the edge of the screen.</td></tr></table>",
                        unsubscribe: Unsubscribe(header: "<https://example.com/unsubscribe>", post: "List-Unsubscribe=One-Click")),
            ]),
        ]
    }
}

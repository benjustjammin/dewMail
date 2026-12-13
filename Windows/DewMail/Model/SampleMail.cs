namespace DewMail.Model;

/// Made-up mail for judging the design before Gmail is connected (no real people or addresses). The same as the Mac's.
public static class SampleMail
{
    public static readonly Person Me = new("Ben", "ben@example.com");

    public static List<MailThread> Threads()
    {
        var now = DateTimeOffset.Now;
        DateTimeOffset Ago(double hours) => now.AddHours(-hours);
        var sarah = new Person("Sarah Mitchell", "sarah@northfield-build.example");
        var tom = new Person("Tom Hughes", "tom@hughes-electrical.example");
        var priya = new Person("Priya Shah", "priya@ledgerline.example");
        var site = new Person("Site Bookings", "bookings@kettering-depot.example");
        var james = new Person("James Carter", "james.carter@example.net");
        var news = new Person("Trade Weekly", "news@tradeweekly.example");
        var anna = new Person("Anna Lewis", "anna@lewis-homes.example");

        return
        [
            new MailThread
            {
                Id = "t1", Subject = "Signed quote: Grafton Underwood rewire", IsStarred = true, IsUnread = true,
                Messages =
                [
                    new Message
                    {
                        Id = "m1", From = Me, To = [sarah], Date = Ago(30), IsFromMe = true,
                        Body = "Hi Sarah,\n\nAttached is the quote for the full rewire, including the new consumer unit and EV charger. Happy to walk through it on site Thursday.\n\nThanks,\nBen",
                        Tracking = new Tracking
                        {
                            Status = TrackStatus.Clicked, OpenedAt = Ago(26), Opens = 3, Clicked = "Quote-1142.pdf",
                            Recipients =
                            [
                                new RecipientTracking { TrackID = "r1", Name = "Sarah Mitchell", Email = "sarah@northfield-build.example", Status = TrackStatus.Clicked, OpenedAt = Ago(26), Opens = 2, RepliedAt = Ago(2.1) },
                                new RecipientTracking { TrackID = "r2", Name = "Mark Hill", Email = "mark@northfield-build.example", Status = TrackStatus.Opened, OpenedAt = Ago(6), Opens = 1 },
                                new RecipientTracking { TrackID = "r3", Name = "Accounts", Email = "accounts@northfield-build.example" },
                            ],
                            Events =
                            [
                                new TrackEvent { Kind = TrackEventKind.Delivered, At = Ago(29.9), Device = "apple-private", Who = "accounts@northfield-build.example" },
                                new TrackEvent { Kind = TrackEventKind.Opened, At = Ago(26), Device = "gmail", Who = "sarah@northfield-build.example" },
                                new TrackEvent { Kind = TrackEventKind.Clicked, At = Ago(25.9), Detail = "https://example.com/Quote-1142.pdf", Device = "iphone", Who = "sarah@northfield-build.example" },
                                new TrackEvent { Kind = TrackEventKind.Opened, At = Ago(6), Device = "pc", Who = "mark@northfield-build.example" },
                                new TrackEvent { Kind = TrackEventKind.Opened, At = Ago(1.5), Device = "mac", Who = "sarah@northfield-build.example" },
                            ],
                        },
                    },
                    new Message
                    {
                        Id = "m2", From = sarah, To = [Me], Date = Ago(2.1),
                        Body = "Hi Ben,\n\nAll looks good, signed copy attached. Can you start on the 8th? The kitchen fitters are in from the 15th so we'd need first fix done by then.\n\nSarah\n\nOn Sun, 29 Nov 2026 at 07:41, Ben <ben@example.com> wrote:\n> Hi Sarah,\n>\n> Attached is the quote for the full rewire, including the new consumer unit and EV charger.\n>\n> Thanks,\n> Ben",
                        Attachments =
                        [
                            new MailAttachment { Id = "a1", MessageID = "m2", Name = "Signed quote 1142.txt", Type = "text/plain", Size = 214 },
                            new MailAttachment { Id = "a2", MessageID = "m2", Name = "Kitchen layout.txt", Type = "text/plain", Size = 96 },
                        ],
                    },
                ],
            },
            new MailThread
            {
                Id = "t2", Subject = "Invoice 3381 overdue", IsStarred = true,
                Messages = [new Message { Id = "m3", From = priya, To = [Me], Date = Ago(5), Body = "Hi Ben, a quick reminder that invoice 3381 (£1,240.00) was due last Friday. Could you let me know when we can expect payment? Many thanks, Priya" }],
            },
            new MailThread
            {
                Id = "t3", Subject = "Re: Cable for Thursday", IsUnread = true,
                Messages =
                [
                    new Message { Id = "m4", From = Me, To = [tom], Date = Ago(9), IsFromMe = true, Body = "Tom, can you bring 2 drums of 2.5mm T&E and the 6mm for the cooker? Cheers", Tracking = new Tracking { Status = TrackStatus.Opened, OpenedAt = Ago(8), Opens = 1 } },
                    new Message { Id = "m5", From = tom, To = [Me], Date = Ago(1.2), Body = "Yep sorted, I'll be there for 7:30. Do you want me to pick up the RCBOs as well?" },
                ],
            },
            new MailThread
            {
                Id = "t4", Subject = "Your slot is confirmed: Mon 9:00",
                Messages = [new Message { Id = "m6", From = site, To = [Me], Date = Ago(3.5), Body = "Your collection slot at Kettering depot is confirmed for Monday at 9:00. Bring your booking reference KD-55821." }],
            },
            new MailThread
            {
                Id = "t5", Subject = "Fault on the garage circuit", IsUnread = true,
                Messages = [new Message { Id = "m7", From = james, To = [Me], Date = Ago(20), Body = "Hi, the garage circuit keeps tripping when the freezer kicks in. Any chance you could have a look this week? I'm in most afternoons." }],
            },
            new MailThread
            {
                Id = "t6", Subject = "Proposal for the new build, plots 4–7", IsArchived = true, Labels = ["SENT"],
                Messages = [new Message { Id = "m8", From = Me, To = [anna], Date = Ago(28), IsFromMe = true, Body = "Hi Anna, as promised here's the proposal for plots 4–7. Let me know if you'd like any changes. Ben", Tracking = new Tracking { Status = TrackStatus.Delivered } }],
            },
            new MailThread
            {
                Id = "t8", Subject = "Invitation: Site meeting: plots 4–7", IsUnread = true,
                Messages =
                [
                    new Message
                    {
                        Id = "m12", From = anna, To = [Me], Date = Ago(3), Body = "Anna Lewis has invited you to a site meeting on Thursday.",
                        Calendar = "BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:sample-site-meeting\r\nSUMMARY:Site meeting: plots 4–7\r\nDTSTART;TZID=Europe/London:20261203T100000\r\nDTEND;TZID=Europe/London:20261203T110000\r\nLOCATION:Plot 4\\, Kettering Road\r\nORGANIZER;CN=Anna Lewis:mailto:anna@lewis-homes.example\r\nSEQUENCE:0\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n",
                    },
                ],
            },
            new MailThread
            {
                Id = "t7", Subject = "This week: price rises on copper cable",
                Messages =
                [
                    new Message
                    {
                        Id = "m9", From = news, To = [Me], Date = Ago(40),
                        Body = "Copper prices jumped again this month 📈. Here's what it means for your quotes, plus five tools worth a look.",
                        Html = "<h2 style='margin:0 0 8px;font:600 18px sans-serif'>Copper's up again <img data-emoji='📈' class='an1' alt='📈' aria-label='📈' src='https://fonts.gstatic.com/s/e/notoemoji/16.0/1f4c8/32.png' loading='lazy'></h2><img src='https://example.com/tracker.png' width='1' height='1'><p>Copper prices jumped <b>8%</b> this month. Here's what it means for your quotes, plus <a href='https://example.com/tools'>five tools worth a look</a>. &#55357;&#56911;&#55356;&#57339;</p><table style='border-collapse:collapse'><tr><td style='padding:4px 10px;border:1px solid #ddd'>2.5mm T&amp;E</td><td style='padding:4px 10px;border:1px solid #ddd'>£74.10</td></tr><tr><td style='padding:4px 10px;border:1px solid #ddd'>6mm T&amp;E</td><td style='padding:4px 10px;border:1px solid #ddd'>£162.00</td></tr></table><table width='640' style='margin-top:12px;background:#eef3fb'><tr><td style='padding:12px'>A designed newsletter block, 640 pixels wide, as many are: it shrinks to fit rather than being cut off at the edge of the screen.</td></tr></table>",
                        Unsubscribe = Unsubscribe.From("<https://example.com/unsubscribe>", "List-Unsubscribe=One-Click"),
                    },
                ],
            },
            // Sample mode's other two accounts (an iCloud and a Gmail), so the switcher and the accounts' dots show.
            new MailThread
            {
                Id = "~icl001~t~s1", Subject = "Your allotment plot renewal", IsUnread = true, IsArchived = false, Labels = ["INBOX", "UNREAD"],
                Messages =
                [
                    new Message
                    {
                        Id = "~icl001~m~s1", From = new Person("Parish Allotments", "plots@allotments.example"), To = [new Person("Ben", "ben@icloud.example")],
                        Date = Ago(1.2), Body = "Hi Ben,\n\nIt's that time again: plot 14 is yours for another year if you'd like it. Reply by Friday to keep it.\n\nMargaret",
                    },
                ],
            },
            new MailThread
            {
                Id = "~gml002~t~s2", Subject = "Five-a-side on Wednesday?", Labels = ["INBOX"],
                Messages =
                [
                    new Message
                    {
                        Id = "~gml002~m~s2", From = new Person("Dan Price", "dan.price@example.org"), To = [new Person("Ben", "ben.personal@gmail.example")],
                        Date = Ago(5), Body = "We're one short for Wednesday at 7. You in?",
                    },
                ],
            },
        ];
    }

    /// Sample mode's other accounts (made up, never connected).
    public static List<MailAccount> Accounts() =>
    [
        MailAccount.New(MailAccount.AccountKind.ICloud, "ben@icloud.example", "Ben") with { Id = "icl001", ColorIndex = 0 },
        MailAccount.New(MailAccount.AccountKind.Gmail, "ben.personal@gmail.example", "Ben") with { Id = "gml002", ColorIndex = 1 },
    ];

    public static List<Alias> Aliases() =>
    [
        new(Me.Email, Me.Name, null, true),
        new("ben@icloud.example", "Ben", null, false),
        new("ben.personal@gmail.example", "Ben", null, false),
    ];
}

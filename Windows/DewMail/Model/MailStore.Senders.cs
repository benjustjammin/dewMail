namespace DewMail.Model;

/// Blocked and muted senders, carried out here (as the Mac's MailStore does): blocked senders' new mail goes to the
/// Bin, muted ones arrive quietly. The list itself is shared through Dew's server (SenderRules).
public sealed partial class MailStore
{
    SenderRules? senders;
    public SenderRules Senders
    {
        get
        {
            if (senders != null) return senders;
            senders = new SenderRules(Tracker);
            senders.Changed += () => { UpdateBadge(); Notify(); };
            return senders;
        }
    }

    /// The newest email in a conversation from someone else (who Mute and Block are about).
    public Person? LastSender(MailThread thread) => thread.Messages.LastOrDefault(m => !m.IsFromMe)?.From;

    /// Its newest email is from someone muted or blocked: no notification, not on the badge.
    public bool IsQuiet(MailThread thread) => !thread.Latest.IsFromMe && Senders.RuleFor(thread.Latest.From.Email) != null;

    /// Blocks a sender: their conversations in the inbox go to the Bin now (with Undo), and anything new from them
    /// goes straight there.
    public void BlockSender(Person person)
    {
        Senders.Set(SenderRules.Block, person.Email);
        var email = person.Email.ToLowerInvariant();
        var theirs = Threads.Where(t => IsInInbox(t) && !hiddenIDs.Contains(t.Id) && !t.Latest.IsFromMe
                                        && t.Latest.From.Email.ToLowerInvariant() == email).Select(t => t.Id).ToArray();
        if (theirs.Length > 0) Delete(theirs);
        UpdateBadge();
    }

    /// Mutes a sender (or unmutes or unblocks, with null).
    public void SetSenderRule(string? rule, Person person)
    {
        if (rule == SenderRules.Block) { BlockSender(person); return; }
        Senders.Set(rule, person.Email);
    }

    /// New mail from blocked senders, out of the inbox and into the Bin (quietly: you asked for it). Its notification
    /// goes with it (Housekeeping takes away notifications for conversations no longer waiting).
    void BinBlocked()
    {
        var blocked = Threads.Where(t => IsInInbox(t) && !t.Latest.IsFromMe && Senders.IsBlocked(t.Latest.From.Email)).ToList();
        if (blocked.Count == 0) return;
        foreach (var thread in blocked)
        {
            thread.Labels.Add("TRASH");
            thread.Labels.Remove("INBOX");
            thread.IsArchived = true;
            Remote(new Change("trash", thread.Id));
        }
        UpdateBadge();
        Notify();
    }
}

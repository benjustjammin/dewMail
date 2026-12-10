using System.Text.Json.Nodes;

namespace DewMail.Model;

/// Senders you've blocked (their emails go straight to the Bin) or muted (they still arrive, but quietly: no
/// notification, and they don't count on the badge). Not Gmail filters: the list is kept on Dew's server, so the Mac,
/// iPhone and Windows share it and the server's new-mail alerts leave these senders out, and each app carries it out
/// with whichever email provider the account is on. A copy stays on the PC, and changes made without a connection
/// wait there until the server can be told. Ported from SenderRules.swift.
public sealed class SenderRules(Tracker tracker)
{
    public const string Block = "block", Mute = "mute";

    /// By address (lower case): "block" or "mute".
    Dictionary<string, string> rules = Settings.Get("senderRules", new Dictionary<string, string>());

    public string? RuleFor(string address) => rules.GetValueOrDefault(address.Trim().ToLowerInvariant());
    public bool IsBlocked(string address) => RuleFor(address) == Block;
    public bool IsMuted(string address) => RuleFor(address) == Mute;

    /// Sorted for Settings.
    public List<(string Address, string Rule)> List => rules.OrderBy(p => p.Key, StringComparer.Ordinal).Select(p => (p.Key, p.Value)).ToList();

    /// The list changed (here or from another device).
    public event Action? Changed;

    /// Changes not yet on the server (address → rule, "" for neither).
    static Dictionary<string, string> Unsent
    {
        get => Settings.Get("senderRulesUnsent", new Dictionary<string, string>());
        set => Settings.Set("senderRulesUnsent", value);
    }

    /// Blocks or mutes a sender, or neither (null): here at once, on the server as soon as it can be told.
    public void Set(string? rule, string address)
    {
        address = address.Trim().ToLowerInvariant();
        if (!address.Contains('@')) return;
        if (rule == null) rules.Remove(address); else rules[address] = rule;
        Save();
        var unsent = Unsent;
        unsent[address] = rule ?? "";
        Unsent = unsent;
        Changed?.Invoke();
        _ = SyncAsync();
    }

    bool syncing;

    /// Gives the server any changes made here, then takes its list (changes from your other devices). True if the
    /// list here changed.
    public async Task<bool> SyncAsync()
    {
        // Sample mail's senders stay with the sample (never on your real list).
        if (syncing || !tracker.IsSetUp || MailStore.SampleOnly) return false;
        syncing = true;
        try
        {
            var waiting = Unsent;
            if (waiting.Count > 0)
            {
                var body = new JsonObject
                {
                    ["senders"] = new JsonArray(waiting.Select(p => (JsonNode)new JsonObject
                    {
                        ["address"] = p.Key, ["rule"] = p.Value.Length == 0 ? null : p.Value,
                    }).ToArray()),
                };
                if (await tracker.ServerJsonAsync("/v1/senders", body) == null) return false;
                // Only what was sent (a change made meanwhile stays waiting).
                var left = Unsent;
                foreach (var (address, rule) in waiting)
                    if (left.GetValueOrDefault(address) == rule) left.Remove(address);
                Unsent = left;
            }
            if (await tracker.ServerJsonAsync("/v1/senders") is not JsonObject json || json["senders"] is not JsonObject senders) return false;
            var fresh = new Dictionary<string, string>();
            foreach (var (address, value) in senders)
                if (value?.GetValueKind() == System.Text.Json.JsonValueKind.String && value.GetValue<string>() is Block or Mute)
                    fresh[address.ToLowerInvariant()] = value.GetValue<string>();
            // Anything changed here meanwhile wins until the server has it.
            foreach (var (address, rule) in Unsent)
                if (rule.Length == 0) fresh.Remove(address); else fresh[address] = rule;
            if (fresh.Count == rules.Count && fresh.All(p => rules.GetValueOrDefault(p.Key) == p.Value)) return false;
            rules = fresh;
            Save();
            Changed?.Invoke();
            return true;
        }
        catch { return false; }
        finally { syncing = false; }
    }

    void Save() => Settings.Set("senderRules", rules);
}

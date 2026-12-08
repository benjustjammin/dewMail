using System.Net.Http.Headers;
using System.Text;
using System.Text.Json.Nodes;

namespace DewMail.Model;

/// Answering an invitation on your Google Calendar: finds the event (by the invitation's ID) and sets your answer,
/// and Google tells the organizer, as Gmail's own Yes / Maybe / No do. Ported from CalendarAPI.swift.
public sealed class CalendarApi(GoogleAuth auth)
{
    const string Events = "https://www.googleapis.com/calendar/v3/calendars/primary/events";

    public sealed class UnavailableException() : Exception("Google Calendar didn't take the answer.");

    /// Sets your answer. `false`: the event isn't on your calendar (or you're not on its guest list), so it needs
    /// answering by email instead.
    public async Task<bool> AnswerAsync(Invite invite, Invite.Answer answer)
    {
        var items = (await RequestAsync(new HttpRequestMessage(HttpMethod.Get, $"{Events}?iCalUID={Uri.EscapeDataString(invite.Uid)}")))["items"] as JsonArray ?? [];
        JsonObject? found;
        if (invite.Occurrence is { } occurrence)
        {
            found = items.OfType<JsonObject>().FirstOrDefault(item =>
                item["originalStartTime"]?["dateTime"]?.GetValue<string>() is { } text
                && DateTimeOffset.TryParse(text, out var when) && Math.Abs((when.LocalDateTime - occurrence).TotalSeconds) < 1);
        }
        else found = items.OfType<JsonObject>().FirstOrDefault(i => i["recurringEventId"] == null) ?? items.OfType<JsonObject>().FirstOrDefault();
        if (found?["id"]?.GetValue<string>() is not { } id || found["attendees"] is not JsonArray attendees) return false;
        var mine = attendees.OfType<JsonObject>().FirstOrDefault(a => a["self"]?.GetValue<bool>() == true);
        if (mine == null) return false;
        mine["responseStatus"] = Invite.Status(answer);
        var update = new HttpRequestMessage(HttpMethod.Patch, $"{Events}/{id}?sendUpdates=all")
        {
            Content = new StringContent(new JsonObject { ["attendees"] = attendees.DeepClone() }.ToJsonString(), Encoding.UTF8, "application/json"),
        };
        await RequestAsync(update);
        return true;
    }

    async Task<JsonObject> RequestAsync(HttpRequestMessage request)
    {
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", await auth.CalendarTokenAsync());
        using var response = await Http.Client.SendAsync(request);
        if (!response.IsSuccessStatusCode) throw new UnavailableException();
        return JsonNode.Parse(await response.Content.ReadAsStringAsync()) as JsonObject ?? [];
    }
}

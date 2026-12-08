using DewMail.Model;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace DewMail.Views;

/// Small pieces shared by the inbox and the conversation, as on the Mac (Parts.swift).
public static class Parts
{
    /// Newton-style avatar: the initial in the person's colour, inside a thin ring of it.
    public static FrameworkElement Avatar(Person person, double size = 30)
    {
        var color = person.Color;
        var grid = new Grid { Width = size, Height = size, VerticalAlignment = VerticalAlignment.Top };
        grid.Children.Add(new Ellipse
        {
            Stroke = new SolidColorBrush(Theme.WithOpacity(color, 0.7)),
            StrokeThickness = Math.Max(1.2, size * 0.045),
        });
        grid.Children.Add(new TextBlock
        {
            Text = person.Initial,
            FontFamily = Theme.Text,
            FontSize = Theme.Size(size * 0.44),
            FontWeight = FontWeights.Medium,
            Foreground = new SolidColorBrush(color),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 0, 1),
        });
        return grid;
    }

    /// A key shown on a button, Orvia-style ("Archive  E").
    public static FrameworkElement KeyHint(string key, Brush? foreground = null, Brush? background = null) => new Border
    {
        Background = background ?? Theme.Chip,
        CornerRadius = new CornerRadius(4),
        MinWidth = 16,
        Height = 16,
        Padding = new Thickness(4, 0, 4, 0),
        VerticalAlignment = VerticalAlignment.Center,
        Child = new TextBlock
        {
            Text = key, FontSize = Theme.Size(10), FontWeight = FontWeights.Medium, FontFamily = Theme.Text,
            Foreground = foreground ?? Theme.Secondary,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        },
    };

    /// A plain button: no chrome of its own, just what's inside (the look comes from the content).
    public static Button Plain(UIElement content, Action onClick, string? tooltip = null)
    {
        var button = new Button
        {
            Content = content,
            Padding = new Thickness(0),
            BorderThickness = new Thickness(0),
            Background = Theme.Transparent,
            MinWidth = 0,
            MinHeight = 0,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Stretch,
            Style = (Style)Application.Current.Resources["DewPlainButton"],
        };
        button.Click += (_, _) => onClick();
        if (tooltip != null) ToolTipService.SetToolTip(button, tooltip);
        return button;
    }

    /// The capsule buttons above a conversation: icon, word and key ("Reply  R").
    public static Button Capsule(string glyph, string? title, string? key, Action onClick, string? tooltip = null)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        row.Children.Add(Theme.Icon(glyph, 12.5));
        if (title != null) row.Children.Add(Theme.Label(title, 12, FontWeights.Medium));
        if (key != null) row.Children.Add(KeyHint(key));
        var border = new Border
        {
            Background = Theme.Card,
            BorderBrush = Theme.CardBorder,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(13),
            Height = 26,
            Padding = new Thickness(key != null ? 9 : title != null ? 10 : 7, 0, key != null ? 6 : title != null ? 10 : 7, 0),
            Child = row,
        };
        Hoverable(border, Theme.Card, Theme.Chip);
        return Plain(border, onClick, tooltip ?? (key != null ? $"{title} ({key})" : title));
    }

    /// A round icon button (the title's actions).
    public static Button IconButton(string glyph, string tooltip, Action onClick, double size = 34, double glyphSize = 14, Brush? color = null)
    {
        var border = new Border
        {
            Width = size, Height = size, CornerRadius = new CornerRadius(size / 2), Background = Theme.Transparent,
            Child = Theme.Icon(glyph, glyphSize, color ?? Theme.Secondary),
        };
        ((FontIcon)border.Child).HorizontalAlignment = HorizontalAlignment.Center;
        Hoverable(border, Theme.Transparent, Theme.Chip);
        return Plain(border, onClick, tooltip);
    }

    /// Lightens a background under the pointer.
    public static void Hoverable(Border border, Brush normal, Brush hover)
    {
        border.PointerEntered += (_, _) => border.Background = hover;
        border.PointerExited += (_, _) => border.Background = normal;
    }

    /// Dew's read status on a sent email, Newton's ticks reimagined as a drop: grey outline = delivered, blue =
    /// opened, blue with an arrow = a link was clicked. Hover shows every open and click, and when.
    public static FrameworkElement ReadDrop(Tracking tracking, double size = 11)
    {
        var opened = tracking.Status >= TrackStatus.Opened;
        var grid = new Grid { Width = 14, Height = 14, VerticalAlignment = VerticalAlignment.Center, Background = Theme.Transparent };
        grid.Children.Add(Drop(size, opened, tracking.Status == TrackStatus.Sent ? Theme.Tertiary : Theme.Secondary));
        if (tracking.Status == TrackStatus.Clicked)
        {
            grid.Children.Add(new FontIcon
            {
                Glyph = "", FontFamily = Theme.Icons, FontSize = Theme.Size(6.5), Foreground = Theme.Blue, FontWeight = FontWeights.Bold,
                HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom,
                Margin = new Thickness(0, 0, -4, -1),
            });
        }
        // The details are made when the popup first opens, not for every row up front.
        var tip = new ToolTip { Padding = new Thickness(0), MaxWidth = 340 };
        tip.Opened += (_, _) => tip.Content ??= TrackingDetails(tracking);
        ToolTipService.SetToolTip(grid, tip);
        AutomationProperties(grid, Description(tracking));
        return grid;
    }

    static void AutomationProperties(UIElement element, string name) =>
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(element, name);

    /// The drop itself (SF Symbols' "drop" and "drop.fill").
    public static Microsoft.UI.Xaml.Shapes.Path Drop(double size, bool filled, Brush outline)
    {
        // A teardrop in a 10×13 box: the point at the top, round at the bottom.
        var figure = new PathFigure { StartPoint = new Point(5, 0.6), IsClosed = true };
        figure.Segments.Add(new BezierSegment { Point1 = new Point(5, 0.6), Point2 = new Point(0.7, 5.6), Point3 = new Point(0.7, 8.4) });
        figure.Segments.Add(new ArcSegment { Point = new Point(9.3, 8.4), Size = new Size(4.3, 4.3), SweepDirection = SweepDirection.Counterclockwise });
        figure.Segments.Add(new BezierSegment { Point1 = new Point(9.3, 5.6), Point2 = new Point(5, 0.6), Point3 = new Point(5, 0.6) });
        var geometry = new PathGeometry();
        geometry.Figures.Add(figure);
        return new Microsoft.UI.Xaml.Shapes.Path
        {
            Data = geometry,
            Fill = filled ? Theme.Blue : null,
            Stroke = filled ? Theme.Blue : outline,
            StrokeThickness = 1.3,
            Stretch = Stretch.Uniform,
            Height = size,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
    }

    public static string Description(Tracking tracking)
    {
        if (tracking.Recipients is { Count: > 1 } people)
            return tracking.OpenedCount == 0 ? $"Not opened yet by any of {people.Count}" : $"Opened by {tracking.OpenedCount} of {people.Count}";
        switch (tracking.Status)
        {
            case TrackStatus.Sent: return "Sent, not yet delivered";
            case TrackStatus.Delivered: return "Delivered, not opened yet";
            default:
                var text = tracking.Status == TrackStatus.Clicked ? "Clicked" : "Opened";
                if (tracking.OpenedAt is { } at) text += " " + Format.Time(at);
                if (tracking.Opens > 1) text += $" · {tracking.Opens} times";
                if (tracking.Clicked != null) text += " · " + tracking.Clicked;
                return text;
        }
    }

    /// The popup: a headline (opened 3 times), first and last open, each person, and the timeline.
    public static FrameworkElement TrackingDetails(Tracking tracking)
    {
        var panel = new StackPanel { Spacing = 10, Width = 290, Padding = new Thickness(14) };
        var opened = tracking.Status >= TrackStatus.Opened;

        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        head.Children.Add(Drop(13, opened, Theme.Secondary));
        var titles = new StackPanel { Spacing = 1 };
        titles.Children.Add(Theme.Label(Headline(tracking), 13, FontWeights.SemiBold));
        if (Sub(tracking) is { } sub)
        {
            var line = Theme.Label(sub, 11, color: Theme.Secondary);
            line.TextWrapping = TextWrapping.Wrap;
            titles.Children.Add(line);
        }
        head.Children.Add(titles);
        panel.Children.Add(head);

        if (tracking.Recipients is { Count: > 0 } people)
        {
            panel.Children.Add(Rule());
            var list = new StackPanel { Spacing = 7 };
            foreach (var person in people)
            {
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(14) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var personOpened = person.Status >= TrackStatus.Opened;
                row.Children.Add(Drop(11, personOpened, Theme.Secondary));
                var name = Theme.Label(person.DisplayName, 12, FontWeights.Medium);
                Grid.SetColumn(name, 1);
                row.Children.Add(name);
                var status = Theme.Label(PersonStatus(person), 11, color: personOpened ? Theme.Blue : Theme.Secondary);
                Grid.SetColumn(status, 2);
                row.Children.Add(status);
                list.Children.Add(row);
            }
            panel.Children.Add(list);
        }

        var events = (tracking.Events ?? []).AsEnumerable().Reverse().ToList();
        if (events.Count > 0)
        {
            panel.Children.Add(Rule());
            var list = new StackPanel { Spacing = 6 };
            foreach (var e in events.Take(12))
            {
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(14) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var glyph = e.Kind switch { TrackEventKind.Delivered => Glyphs.Delivered, TrackEventKind.Opened => Glyphs.Eye, _ => Glyphs.Click };
                var icon = Theme.Icon(glyph, 12, e.Kind == TrackEventKind.Delivered ? Theme.Secondary : Theme.Blue);
                icon.VerticalAlignment = VerticalAlignment.Top;
                icon.Margin = new Thickness(0, 2, 0, 0);
                row.Children.Add(icon);
                var words = new StackPanel();
                words.Children.Add(Theme.Label(EventLabel(tracking, e), 12, color: IsQuietOpen(tracking, e) ? Theme.Secondary : Theme.Primary));
                if (e.Kind == TrackEventKind.Clicked && e.Detail != null) words.Children.Add(Theme.Label(e.Detail, 10.5, color: Theme.Secondary));
                Grid.SetColumn(words, 1);
                row.Children.Add(words);
                if (DeviceGlyph(e.Device) is { } device)
                {
                    var deviceIcon = Theme.Icon(device, 11, Theme.Secondary);
                    deviceIcon.VerticalAlignment = VerticalAlignment.Top;
                    deviceIcon.Margin = new Thickness(0, 2, 0, 0);
                    Grid.SetColumn(deviceIcon, 2);
                    row.Children.Add(deviceIcon);
                }
                var when = Theme.Label(e.At.LocalDateTime.ToString("d MMM") + " at " + Format.Time(e.At), 11, color: Theme.Secondary);
                when.VerticalAlignment = VerticalAlignment.Top;
                Grid.SetColumn(when, 3);
                row.Children.Add(when);
                list.Children.Add(row);
            }
            if (events.Count > 12) list.Children.Add(Theme.Label($"and {events.Count - 12} earlier", 11, color: Theme.Tertiary));
            panel.Children.Add(list);
        }

        if (tracking.Status == TrackStatus.Delivered || tracking.Events?.Any(e => e.Kind == TrackEventKind.Delivered) == true)
        {
            var note = Theme.Label("Delivered means their mail app fetched the email (Apple Mail does this for privacy) but nobody has opened it for certain yet.",
                10.5, color: Theme.Tertiary);
            note.TextWrapping = TextWrapping.Wrap;
            panel.Children.Add(note);
        }
        return panel;
    }

    static Rectangle Rule() => new() { Height = 1, Fill = Theme.Divider };

    static string Headline(Tracking tracking)
    {
        if (tracking.Recipients is { Count: > 1 } people)
            return tracking.OpenedCount == 0 ? "Not opened yet" : $"Opened by {tracking.OpenedCount} of {people.Count}";
        return tracking.Status switch
        {
            TrackStatus.Sent => "Not opened yet",
            TrackStatus.Delivered => "Delivered",
            TrackStatus.Opened => tracking.Opens > 1 ? $"Opened {tracking.Opens} times" : "Opened",
            _ => "Opened and clicked",
        };
    }

    static string? Sub(Tracking tracking)
    {
        var opens = (tracking.Events ?? []).Where(e => e.Kind != TrackEventKind.Delivered).Select(e => e.At).ToList();
        DateTimeOffset? first = opens.Count > 0 ? opens.Min() : tracking.OpenedAt;
        if (first == null) return tracking.Status == TrackStatus.Sent ? "You'll see it here when they open it." : null;
        static string Style(DateTimeOffset d) => d.LocalDateTime.ToString("ddd d MMM") + " at " + Format.Time(d);
        if (opens.Count > 0 && (opens.Max() - first.Value).TotalSeconds > 60)
            return $"First {Style(first.Value)} · last {Style(opens.Max())}";
        return $"First opened {Style(first.Value)}";
    }

    static RecipientTracking? PersonFor(Tracking tracking, TrackEvent e) =>
        e.Who == null ? null : tracking.Recipients?.FirstOrDefault(r => r.Email == e.Who);

    static string EventLabel(Tracking tracking, TrackEvent e)
    {
        var person = PersonFor(tracking, e);
        var who = person != null ? person.FirstName + " " : "";
        switch (e.Kind)
        {
            case TrackEventKind.Delivered: return person == null ? "Delivered" : $"Delivered to {person.FirstName}";
            case TrackEventKind.Clicked: return who + (who.Length == 0 ? "Clicked a link" : "clicked a link");
            default:
                if (person == null) return "Opened";
                if (person.RepliedAt is { } replied && e.At > replied) return $"In the thread ({person.FirstName})";
                var earlier = (tracking.Events ?? []).Any(x => x.Who == e.Who && x.Kind == TrackEventKind.Opened && x.At < e.At);
                return earlier ? $"{person.FirstName} opened again (probably)" : $"{person.FirstName} opened";
        }
    }

    static bool IsQuietOpen(Tracking tracking, TrackEvent e)
    {
        if (e.Kind != TrackEventKind.Opened || PersonFor(tracking, e) is not { } person) return false;
        if (person.RepliedAt is { } replied && e.At > replied) return true;
        return (tracking.Events ?? []).Any(x => x.Who == e.Who && x.Kind == TrackEventKind.Opened && x.At < e.At);
    }

    static string PersonStatus(RecipientTracking person)
    {
        if (person.RepliedAt is { } replied && (person.Status < TrackStatus.Opened || (person.OpenedAt ?? replied) <= replied))
            return "Replied " + Format.Time(replied);
        return person.Status switch
        {
            TrackStatus.Sent => "Not opened yet",
            TrackStatus.Delivered => "Delivered",
            _ => (person.Status == TrackStatus.Clicked ? "Clicked " : "Opened ")
                 + (person.OpenedAt is { } at ? Format.Time(at) : "") + (person.Opens > 1 ? $" · {person.Opens}×" : ""),
        };
    }

    /// Segoe Fluent stand-ins for the device symbols.
    static string? DeviceGlyph(string? device) => device switch
    {
        "iphone" or "android" => "",   // CellPhone
        "ipad" => "",                  // Tablet
        "mac" => "",                   // Laptop
        "pc" => "",                    // TVMonitor
        "gmail" => "",                 // Mail
        "apple-private" => "",         // Lock
        "unknown" => "",               // Unknown
        _ => null,
    };
}

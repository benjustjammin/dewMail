using DewMail.Model;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.UI;

namespace DewMail.Views;

/// The pieces several accounts need, as the Mac's AccountViews.swift: the switcher under the inbox title, the dot on a
/// row in All Inboxes, each provider's mark, and the colour swatches.
public static class AccountViews
{
    public static Color ColorOf(uint rgb) => Color.FromArgb(255, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);

    public static Ellipse Dot(uint rgb, double size = 7) => new()
    {
        Width = size, Height = size, Fill = new SolidColorBrush(ColorOf(rgb)), VerticalAlignment = VerticalAlignment.Center,
    };

    /// Next to the inbox's summary, with more than one account: which inbox is showing (all together, or one
    /// account's), to switch.
    public static FrameworkElement? Switcher(MailStore store)
    {
        if (!store.HasSeveralAccounts) return null;
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        if (store.AccountFilter is { } key) row.Children.Add(Dot(store.AccountColorForKey(key)));
        else row.Children.Add(Theme.Icon("", 10.5, Theme.Secondary));   // stacked trays
        var name = Theme.Label(store.AccountName(store.AccountFilter), 12, FontWeights.Medium, Theme.Secondary);
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        name.MaxWidth = 240;
        row.Children.Add(name);
        row.Children.Add(Theme.Icon("", 8.5, Theme.Secondary));
        var pill = new Border
        {
            Padding = new Thickness(8, 3, 8, 3), CornerRadius = new CornerRadius(10), Background = Theme.Chip, Child = row,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var button = Parts.Plain(pill, () => { }, "Show every account's mail together, or one account's");
        var menu = new MenuFlyout();
        void Add(string? id, string title, uint? color)
        {
            var item = new ToggleMenuFlyoutItem { Text = title, IsChecked = store.AccountFilter == id };
            if (color is { } c) item.Icon = new FontIcon { Glyph = "", Foreground = new SolidColorBrush(ColorOf(c)), FontSize = 10 };
            item.Click += (_, _) => store.AccountFilter = id;
            menu.Items.Add(item);
        }
        Add(null, "All Inboxes", null);
        menu.Items.Add(new MenuFlyoutSeparator());
        foreach (var choice in store.AccountChoices) Add(choice.Id, choice.Name, choice.Color);
        button.Flyout = menu;
        return button;
    }

    /// A small dot in the account's colour, on an avatar in All Inboxes (with a ring of the card's colour).
    public static FrameworkElement? AvatarDot(MailStore store, string threadID)
    {
        if (store.AccountFilter != null || store.AccountColor(threadID) is not { } color) return null;
        return new Ellipse
        {
            Width = 10, Height = 10, Fill = new SolidColorBrush(ColorOf(color)), Stroke = Theme.Card, StrokeThickness = 1.5,
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, -2, -2),
        };
    }

    /// A provider's mark: iCloud's cloud on blue, Google's G, an envelope for anything else. null kind: Google.
    public static FrameworkElement ProviderIcon(MailAccount.AccountKind? kind, double size = 28)
    {
        var box = new Border { Width = size, Height = size, CornerRadius = new CornerRadius(size * 0.24) };
        switch (kind)
        {
            case MailAccount.AccountKind.ICloud:
                box.Background = Gradient(Color.FromArgb(255, 92, 176, 255), Color.FromArgb(255, 26, 120, 242));
                box.Child = Glyph("", size * 0.5);   // a cloud
                break;
            case MailAccount.AccountKind.Other:
                box.Background = Gradient(Color.FromArgb(255, 153, 153, 153), Color.FromArgb(255, 115, 115, 115));
                box.Child = Glyph("", size * 0.44);   // an envelope
                break;
            default:
                box.Background = new SolidColorBrush(Colors.White);
                box.BorderBrush = new SolidColorBrush(Color.FromArgb(26, 0, 0, 0));
                box.BorderThickness = new Thickness(0.5);
                box.Child = GoogleMark(size * 0.6);
                break;
        }
        return box;
    }

    static class Colors { public static readonly Color White = Color.FromArgb(255, 255, 255, 255); }

    static LinearGradientBrush Gradient(Color top, Color bottom)
    {
        var brush = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(0, 1) };
        brush.GradientStops.Add(new GradientStop { Color = top, Offset = 0 });
        brush.GradientStops.Add(new GradientStop { Color = bottom, Offset = 1 });
        return brush;
    }

    static FontIcon Glyph(string glyph, double size) => new()
    {
        Glyph = glyph, FontSize = size, Foreground = new SolidColorBrush(Colors.White),
        FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"),
        HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
    };

    /// Google's four-colour G, drawn: clockwise from three o'clock blue, green, yellow, red, then the opening, and the
    /// bar into the middle.
    static FrameworkElement GoogleMark(double side)
    {
        var canvas = new Canvas { Width = side, Height = side, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        var line = side * 0.2;
        var radius = (side - line) / 2;
        var centre = side / 2;
        var blue = Color.FromArgb(255, 66, 133, 245);
        (double From, double To, Color Color)[] arcs =
        [
            (0.0, 0.13, blue), (0.13, 0.37, Color.FromArgb(255, 52, 168, 84)),
            (0.37, 0.6, Color.FromArgb(255, 251, 188, 5)), (0.6, 0.88, Color.FromArgb(255, 235, 67, 53)),
        ];
        Point At(double turn) => new(centre + radius * Math.Cos(turn * 2 * Math.PI), centre + radius * Math.Sin(turn * 2 * Math.PI));
        foreach (var (from, to, color) in arcs)
        {
            var figure = new PathFigure { StartPoint = At(from), IsClosed = false };
            figure.Segments.Add(new ArcSegment
            {
                Point = At(to), Size = new Size(radius, radius), SweepDirection = SweepDirection.Clockwise, IsLargeArc = to - from > 0.5,
            });
            var geometry = new PathGeometry();
            geometry.Figures.Add(figure);
            canvas.Children.Add(new Microsoft.UI.Xaml.Shapes.Path { Data = geometry, Stroke = new SolidColorBrush(color), StrokeThickness = line });
        }
        var bar = new Rectangle { Width = side / 2 - line / 4, Height = line, Fill = new SolidColorBrush(blue) };
        Canvas.SetLeft(bar, centre);
        Canvas.SetTop(bar, centre - line / 2);
        canvas.Children.Add(bar);
        return canvas;
    }

    /// A row of the 12 colour swatches; the chosen one ringed.
    public static FrameworkElement Swatches(int selected, Action<int> choose)
    {
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        var rings = new List<Ellipse>();
        for (var i = 0; i < MailAccount.Palette.Length; i++)
        {
            var index = i;
            var grid = new Grid { Width = 30, Height = 30 };
            var ring = new Ellipse { Stroke = Theme.Primary, StrokeThickness = 2, Opacity = i == selected ? 0.85 : 0 };
            rings.Add(ring);
            grid.Children.Add(ring);
            grid.Children.Add(new Ellipse { Width = 22, Height = 22, Fill = new SolidColorBrush(ColorOf(MailAccount.Palette[i])) });
            var button = Parts.Plain(grid, () =>
            {
                for (var r = 0; r < rings.Count; r++) rings[r].Opacity = r == index ? 0.85 : 0;
                choose(index);
            }, MailAccount.PaletteNames[i]);
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, MailAccount.PaletteNames[i]);
            panel.Children.Add(button);
        }
        return panel;
    }

    /// What an account is, under its address in Settings.
    public static string KindDescription(MailAccount account) => account.Kind switch
    {
        MailAccount.AccountKind.Google => "Gmail",
        MailAccount.AccountKind.Other => account.ImapHost,
        _ => account.KindName,
    };
}

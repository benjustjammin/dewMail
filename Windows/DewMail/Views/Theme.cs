using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using Windows.UI.Text;

namespace DewMail.Views;

/// The Mac's Theme, for the parts built in code: light or dark, set from the window's actual theme (the list is
/// rebuilt when it changes).
public static class Theme
{
    public static bool IsDark { get; set; }

    static Color Rgb(byte r, byte g, byte b, byte a = 255) => Color.FromArgb(a, r, g, b);
    static SolidColorBrush Brush(Color c) => new(c);

    public static Color BackgroundColor => IsDark ? Rgb(0x1A, 0x19, 0x18) : Rgb(0xF5, 0xF4, 0xF1);
    public static SolidColorBrush Background => Brush(BackgroundColor);
    public static SolidColorBrush Card => Brush(IsDark ? Rgb(0x27, 0x25, 0x24) : Colors.White);
    public static SolidColorBrush Compose => Brush(IsDark ? Rgb(0xF0, 0xED, 0xE8) : Rgb(0x1C, 0x1C, 0x1C));
    public static SolidColorBrush ComposeText => Brush(IsDark ? Rgb(0x14, 0x14, 0x14) : Colors.White);
    /// Unread times, opened drops, links: Dew's blue.
    public static readonly Color BlueColor = Rgb(0x29, 0x73, 0xF2);
    public static SolidColorBrush Blue => Brush(BlueColor);
    public static SolidColorBrush Orange => Brush(Rgb(0xFF, 0x95, 0x00));
    public static SolidColorBrush Red => Brush(Rgb(0xE5, 0x48, 0x3E));
    public static SolidColorBrush Green => Brush(Rgb(0x34, 0xC7, 0x59));

    /// SwiftUI's primary, secondary and tertiary label colours.
    public static SolidColorBrush Primary => Brush(IsDark ? Rgb(0xF2, 0xF2, 0xF2) : Rgb(0x1C, 0x1C, 0x1E));
    public static SolidColorBrush PrimaryFaded(double opacity) => Brush(WithOpacity(Primary.Color, opacity));
    public static SolidColorBrush Secondary => Brush(IsDark ? Rgb(0xEB, 0xEB, 0xF5, 0x99) : Rgb(0x3C, 0x3C, 0x43, 0x99));
    public static SolidColorBrush SecondaryFaded => Brush(IsDark ? Rgb(0xEB, 0xEB, 0xF5, 0x7A) : Rgb(0x3C, 0x3C, 0x43, 0x7A));
    public static SolidColorBrush Tertiary => Brush(IsDark ? Rgb(0xEB, 0xEB, 0xF5, 0x4D) : Rgb(0x3C, 0x3C, 0x43, 0x4D));
    /// The light grey fill behind counts and key caps.
    public static SolidColorBrush Chip => Brush(IsDark ? Rgb(0x76, 0x76, 0x80, 0x3D) : Rgb(0x74, 0x74, 0x80, 0x1F));
    public static SolidColorBrush Divider => Brush(IsDark ? Rgb(0xFF, 0xFF, 0xFF, 0x1F) : Rgb(0, 0, 0, 0x1A));
    /// The edge of a card: as faint as the Mac's shadow (white cards on the paper background need just a hint).
    public static SolidColorBrush CardEdge => Brush(IsDark ? Rgb(0xFF, 0xFF, 0xFF, 0x08) : Rgb(0, 0, 0, 0x0A));
    public static SolidColorBrush CardBorder =>Brush(IsDark ? Rgb(0xFF, 0xFF, 0xFF, 0x14) : Rgb(0, 0, 0, 0x12));
    public static SolidColorBrush Hover => Brush(WithOpacity(Primary.Color, 0.03));
    public static SolidColorBrush SelectedTab => Brush(WithOpacity(Primary.Color, 0.08));
    public static SolidColorBrush OpenRow => Brush(WithOpacity(BlueColor, 0.09));
    public static SolidColorBrush Transparent => Brush(Colors.Transparent);

    public static Color WithOpacity(Color c, double opacity) => Color.FromArgb((byte)(c.A * opacity), c.R, c.G, c.B);

    public static readonly FontFamily Text = new("Segoe UI Variable Text, Segoe UI, Segoe UI Emoji");
    public static readonly FontFamily Display = new("Segoe UI Variable Display, Segoe UI, Segoe UI Emoji");
    public static readonly FontFamily Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");

    /// A font size at the app's text size (Settings → Appearance), as the Mac's .dm(size:) does.
    public static double Size(double size) => Math.Round(size * TextScale.Factor * 2) / 2;

    /// The Mac's .dm(size:weight:) font. Sizes are the same numbers (the Mac's points are Windows' pixels at 100%).
    public static TextBlock Label(string text, double size, FontWeight? weight = null, Brush? color = null, bool display = false)
    {
        var block = new TextBlock
        {
            Text = text,
            FontSize = Size(size + 0.5),   // Segoe sits a touch smaller than SF at the same size
            FontFamily = display ? Display : Text,
            FontWeight = weight ?? FontWeights.Normal,
            Foreground = color ?? Primary,
            TextTrimming = TextTrimming.CharacterEllipsis,
            TextWrapping = TextWrapping.NoWrap,
            VerticalAlignment = VerticalAlignment.Center,
        };
        return block;
    }

    public static FontIcon Icon(string glyph, double size, Brush? color = null) => new()
    {
        Glyph = glyph,
        FontFamily = Icons,
        FontSize = Size(size),
        Foreground = color ?? Primary,
        VerticalAlignment = VerticalAlignment.Center,
    };
}

/// How big the app's text is (the Mac's TextScale): the Text size choice (Settings → Appearance), and, as on the Mac, a
/// little bigger in a big window (a large display), in steps so resizing doesn't redraw at every pixel. Every font in
/// the app goes through Theme.Size, so it all scales together, emails and the editor included.
public static class TextScale
{
    public static readonly (string Id, string Title, double Factor)[] Choices =
        [("smaller", "Smaller", 0.9), ("standard", "Standard", 1), ("larger", "Larger", 1.12), ("largest", "Largest", 1.25)];

    public static string Choice
    {
        get => Model.Settings.Get("textSize", "standard");
        set { Model.Settings.Set("textSize", value); Update(); }
    }

    static double fit = 1;
    public static double Factor { get; private set; } = Compute();
    /// The size changed: everything showing text redraws.
    public static event Action? Changed;

    static double Compute()
    {
        var choice = Choices.FirstOrDefault(c => c.Id == Model.Settings.Get("textSize", "standard")).Factor;
        if (choice == 0) choice = 1;
        // The window's growth and the choice together stay within what the layout can take.
        return Math.Min(choice * fit, Math.Max(choice, 1.4));
    }

    static void Update()
    {
        var next = Compute();
        if (Math.Abs(next - Factor) < 0.001) return;
        Factor = next;
        Changed?.Invoke();
    }

    /// Normal up to a 1440-wide window, then up to 30% bigger by 2560 (a 27-inch display, full screen).
    public static void Fit(double width)
    {
        var grown = 1 + 0.3 * Math.Clamp((width - 1440) / 1120, 0, 1);
        var stepped = Math.Floor(grown * 10) / 10;
        if (Math.Abs(stepped - fit) < 0.001) return;
        fit = stepped;
        Update();
    }
}

/// Segoe Fluent Icons code points standing in for the Mac's SF Symbols.
public static class Glyphs
{
    public const string Star = "";
    public const string StarFill = "";
    public const string Refresh = "";
    public const string CheckCircle = "";
    public const string Clock = "";
    public const string Compose = "";
    public const string Reply = "\uE97A";
    public const string ReplyAll = "\uE97A";
    public const string Forward = "\uEE35";
    public const string Unread = "";
    public const string Delete = "";
    public const string Close = "";
    public const string Search = "";
    public const string Settings = "";
    public const string Attach = "";
    public const string Document = "";
    public const string Download = "";
    public const string Tag = "";
    public const string More = "";
    public const string Eye = "";
    public const string Delivered = "";
    public const string Click = "";
    public const string Spam = "";
}

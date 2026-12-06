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

    public static readonly FontFamily Text = new("Segoe UI Variable Text, Segoe UI");
    public static readonly FontFamily Display = new("Segoe UI Variable Display, Segoe UI");
    public static readonly FontFamily Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");

    /// The Mac's .dm(size:weight:) font. Sizes are the same numbers (the Mac's points are Windows' pixels at 100%).
    public static TextBlock Label(string text, double size, FontWeight? weight = null, Brush? color = null, bool display = false)
    {
        var block = new TextBlock
        {
            Text = text,
            FontSize = size + 0.5,   // Segoe sits a touch smaller than SF at the same size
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
        FontSize = size,
        Foreground = color ?? Primary,
        VerticalAlignment = VerticalAlignment.Center,
    };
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

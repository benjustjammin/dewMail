using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace DewMail.Model;

/// A picture placed in what you write (pasted, or added with the picture button). It goes out the standard way, as an
/// image inside the email (multipart/related, shown with <img src="cid:…">), which every mail program shows, at the
/// width it has in the editor (which you change from its menu). Ported from InlinePicture.swift.
public sealed class InlinePicture
{
    /// Its Content-ID in the email ("dew-<16 hex>@dewmail").
    public required string Id { get; init; }
    public required byte[] Data { get; init; }
    public required string MimeType { get; init; }
    /// Its own size, in pixels.
    public required int PixelWidth { get; init; }
    public required int PixelHeight { get; init; }
    /// How wide it starts (CSS pixels).
    public int StartWidth { get; init; }

    /// The widths offered in its menu.
    public static readonly (string Title, int Width)[] Sizes = [("Small", 160), ("Medium", 320), ("Large", 480), ("Full Width", 640)];
    public const int DefaultWidth = 480;

    public static string NewID() => "dew-" + Guid.NewGuid().ToString("N")[..16] + "@dewmail";

    /// The file name it goes out with ("picture-1a2b3c4d5e6f.jpg").
    public string FileName
    {
        get
        {
            var ext = MimeType switch { "image/png" => "png", "image/gif" => "gif", "image/heic" => "heic", "image/webp" => "webp", _ => "jpg" };
            return $"picture-{(Id.Length > 16 ? Id[..16] : Id).Replace("dew-", "")}.{ext}";
        }
    }

    /// For the editor: the picture itself, as a data: address.
    public string DataUrl => $"data:{MimeType};base64,{Convert.ToBase64String(Data)}";

    /// A picture ready for an email, from a file's or the clipboard's contents (null if it isn't a picture Windows can
    /// read). Photos are made no bigger than 1,600 pixels and sent as JPEG (phone photos are often HEIC, which many
    /// mail programs can't show); PNGs (screenshots, drawings, transparency) and GIFs (animation) stay as they are
    /// unless they're big.
    public static async Task<InlinePicture?> MakeAsync(byte[] data)
    {
        try
        {
            using var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(data.AsBuffer());
            stream.Seek(0);
            var decoder = await BitmapDecoder.CreateAsync(stream);
            var codec = decoder.DecoderInformation.CodecId;
            var png = codec == BitmapDecoder.PngDecoderId;
            var gif = codec == BitmapDecoder.GifDecoderId;
            var jpeg = codec == BitmapDecoder.JpegDecoderId;
            var tiff = codec == BitmapDecoder.TiffDecoderId;
            // Turned the right way (a photo's orientation flag can swap width and height).
            int width = (int)decoder.OrientedPixelWidth, height = (int)decoder.OrientedPixelHeight;
            if (width <= 0 || height <= 0) return null;
            var upright = decoder.OrientedPixelWidth == decoder.PixelWidth && await OrientationAsync(decoder) <= 1;
            var longest = Math.Max(width, height);
            var keep = (png && data.Length < 3_000_000 && longest <= 2400)
                       || (gif && data.Length < 3_000_000)
                       || (jpeg && data.Length < 1_500_000 && longest <= 1600 && upright);
            if (keep)
            {
                var type = png ? "image/png" : gif ? "image/gif" : "image/jpeg";
                return new InlinePicture { Id = NewID(), Data = data, MimeType = type, PixelWidth = width, PixelHeight = height,
                    StartWidth = ScreenWidth(width, png) };
            }

            // Smaller, upright and as JPEG (PNG if it's a drawing with transparency: JPEG can't be see-through).
            using var bitmap = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied,
                new BitmapTransform(), ExifOrientationMode.RespectExifOrientation, ColorManagementMode.ColorManageToSRgb);
            var transparent = (png || tiff || gif) && HasTransparency(bitmap);
            var scale = Math.Min(1.0, 1600.0 / longest);
            int outWidth = Math.Max(1, (int)Math.Round(bitmap.PixelWidth * scale)), outHeight = Math.Max(1, (int)Math.Round(bitmap.PixelHeight * scale));
            using var output = new InMemoryRandomAccessStream();
            BitmapEncoder encoder;
            if (transparent) encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, output);
            else
            {
                var quality = new BitmapPropertySet { ["ImageQuality"] = new BitmapTypedValue(0.82, Windows.Foundation.PropertyType.Single) };
                encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.JpegEncoderId, output, quality);
            }
            encoder.SetSoftwareBitmap(transparent ? bitmap : SoftwareBitmap.Convert(bitmap, BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore));
            if (scale < 1)
            {
                encoder.BitmapTransform.ScaledWidth = (uint)outWidth;
                encoder.BitmapTransform.ScaledHeight = (uint)outHeight;
                encoder.BitmapTransform.InterpolationMode = BitmapInterpolationMode.Fant;
            }
            await encoder.FlushAsync();
            var bytes = new byte[output.Size];
            output.Seek(0);
            await output.ReadAsync(bytes.AsBuffer(), (uint)bytes.Length, InputStreamOptions.None);
            return new InlinePicture { Id = NewID(), Data = bytes, MimeType = transparent ? "image/png" : "image/jpeg",
                PixelWidth = outWidth, PixelHeight = outHeight, StartWidth = ScreenWidth(outWidth, transparent) };
        }
        catch { return null; }
    }

    /// One back from a saved draft, as it was (its ID, so the email keeps referring to it).
    public static async Task<InlinePicture?> ReopenedAsync(byte[] data, string type, string id)
    {
        try
        {
            using var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(data.AsBuffer());
            stream.Seek(0);
            var decoder = await BitmapDecoder.CreateAsync(stream);
            return new InlinePicture { Id = id, Data = data, MimeType = type.ToLowerInvariant(),
                PixelWidth = (int)decoder.OrientedPixelWidth, PixelHeight = (int)decoder.OrientedPixelHeight,
                StartWidth = Math.Min((int)decoder.OrientedPixelWidth, DefaultWidth) };
        }
        catch { return null; }
    }

    /// How wide it starts: a screenshot at the size it was on screen (half its pixels), anything else up to 480.
    static int ScreenWidth(int pixels, bool png) => Math.Max(24, Math.Min(png && pixels >= 400 ? pixels / 2 : pixels, DefaultWidth));

    static async Task<int> OrientationAsync(BitmapDecoder decoder)
    {
        try
        {
            var found = await decoder.BitmapProperties.GetPropertiesAsync(["System.Photo.Orientation"]);
            return found.TryGetValue("System.Photo.Orientation", out var value) ? Convert.ToInt32(value.Value) : 1;
        }
        catch { return 1; }
    }

    static bool HasTransparency(SoftwareBitmap bitmap)
    {
        var buffer = new Windows.Storage.Streams.Buffer((uint)(bitmap.PixelWidth * bitmap.PixelHeight * 4));
        bitmap.CopyToBuffer(buffer);
        var pixels = buffer.ToArray();
        for (var i = 3; i < pixels.Length; i += 4)
            if (pixels[i] < 255) return true;
        return false;
    }
}

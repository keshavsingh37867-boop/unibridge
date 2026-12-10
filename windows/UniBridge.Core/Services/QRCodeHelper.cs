using QRCoder;

namespace UniBridge.Core.Services;

/// <summary>
/// Generates crisp PNG QR codes for Wi-Fi/LAN pairing links without GDI+ platform constraints.
/// </summary>
public static class QRCodeHelper
{
    public static byte[]? TryGeneratePngBytes(string payload, int pixelsPerModule = 10)
    {
        if (string.IsNullOrWhiteSpace(payload)) return null;
        try
        {
            using var generator = new QRCodeGenerator();
            using var data = generator.CreateQrCode(payload, QRCodeGenerator.ECCLevel.M);
            var png = new PngByteQRCode(data);
            return png.GetGraphic(Math.Clamp(pixelsPerModule, 4, 24));
        }
        catch
        {
            return null;
        }
    }
}

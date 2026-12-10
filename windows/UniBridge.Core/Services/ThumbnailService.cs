using System.Collections.Concurrent;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Security.Cryptography;
using System.Text;
using UniBridge.Core.Models;

namespace UniBridge.Core.Services;

/// <summary>
/// Generates downsampled JPEG thumbnails across local PC, pendrives, Wi-Fi/LAN peers, and USB phones,
/// with bounded memory and disk caching.
/// </summary>
public sealed class ThumbnailService
{
    private static readonly HashSet<string> SupportedImageExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".jpg", ".jpeg", ".png", ".bmp", ".gif", ".tif", ".tiff"
    };

    private static readonly ImageCodecInfo? JpegCodec = ImageCodecInfo
        .GetImageEncoders()
        .FirstOrDefault(c => c.FormatID == ImageFormat.Jpeg.Guid);

    private readonly ConcurrentDictionary<string, byte[]> _memoryCache = new(StringComparer.Ordinal);
    private readonly SemaphoreSlim _remoteSemaphore = new(3, 3);

    public ThumbnailService(string? customCacheDir = null)
    {
        CacheDirectory = customCacheDir ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "UniBridge",
            "Thumbnails");
        Directory.CreateDirectory(CacheDirectory);
    }

    public string CacheDirectory { get; }

    public static bool SupportsThumbnail(string fileName, bool isDirectory)
    {
        if (isDirectory) return false;
        var ext = Path.GetExtension(fileName);
        return SupportedImageExtensions.Contains(ext);
    }

    public static byte[]? GenerateLocalImageThumbnailJpeg(string filePath, int maxPixelSize = 192)
    {
        if (!File.Exists(filePath)) return null;
        try
        {
            var ext = Path.GetExtension(filePath);
            if (!SupportedImageExtensions.Contains(ext)) return null;

            using var src = Image.FromFile(filePath, useEmbeddedColorManagement: true);
            return ResizeImageToJpeg(src, maxPixelSize);
        }
        catch
        {
            return null;
        }
    }

    public static byte[]? ResizeImageToJpeg(Image src, int maxPixelSize = 192)
    {
        if (src.Width <= 0 || src.Height <= 0) return null;
        maxPixelSize = Math.Clamp(maxPixelSize, 32, 1024);

        double scale = Math.Min((double)maxPixelSize / src.Width, (double)maxPixelSize / src.Height);
        if (scale > 1.0) scale = 1.0;

        int targetW = Math.Max(1, (int)Math.Round(src.Width * scale));
        int targetH = Math.Max(1, (int)Math.Round(src.Height * scale));

        using var dest = new Bitmap(targetW, targetH, PixelFormat.Format24bppRgb);
        using (var g = Graphics.FromImage(dest))
        {
            g.Clear(Color.FromArgb(22, 27, 34));
            g.CompositingQuality = CompositingQuality.HighQuality;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.SmoothingMode = SmoothingMode.HighQuality;
            g.DrawImage(src, new Rectangle(0, 0, targetW, targetH));
        }

        using var ms = new MemoryStream();
        if (JpegCodec is not null)
        {
            using var encParams = new EncoderParameters(1);
            encParams.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, 82L);
            dest.Save(ms, JpegCodec, encParams);
        }
        else
        {
            dest.Save(ms, ImageFormat.Jpeg);
        }
        return ms.ToArray();
    }

    public async Task<byte[]?> GetThumbnailJpegAsync(
        BrowserEntry entry,
        UnifiedTransferService transferService,
        int maxPixelSize = 192,
        CancellationToken ct = default)
    {
        if (entry.IsDirectory || !SupportsThumbnail(entry.Name, false))
        {
            return null;
        }

        var key = BuildCacheKey(entry, maxPixelSize);
        if (_memoryCache.TryGetValue(key, out var cachedMem))
        {
            return cachedMem;
        }

        var diskPath = Path.Combine(CacheDirectory, key + ".jpg");
        if (File.Exists(diskPath))
        {
            try
            {
                var diskBytes = await File.ReadAllBytesAsync(diskPath, ct).ConfigureAwait(false);
                if (diskBytes.Length > 0)
                {
                    CacheInMemory(key, diskBytes);
                    return diskBytes;
                }
            }
            catch
            {
                // Ignore read race and regenerate
            }
        }

        byte[]? generated = null;
        switch (entry.Location.Platform)
        {
            case EndpointPlatform.WindowsPC:
            case EndpointPlatform.Pendrive:
                generated = await Task.Run(() => GenerateLocalImageThumbnailJpeg(entry.Location.Path, maxPixelSize), ct)
                    .ConfigureAwait(false);
                break;

            case EndpointPlatform.WiFiLAN:
                if (!string.IsNullOrWhiteSpace(entry.Location.BaseUrl))
                {
                    await _remoteSemaphore.WaitAsync(ct).ConfigureAwait(false);
                    try
                    {
                        generated = await transferService.WifiClient
                            .FetchThumbnailAsync(entry.Location.BaseUrl, entry.Location.Token ?? string.Empty, entry.Location.Path, maxPixelSize, ct)
                            .ConfigureAwait(false);
                    }
                    finally
                    {
                        _remoteSemaphore.Release();
                    }
                }
                break;

            case EndpointPlatform.AndroidMTP:
            case EndpointPlatform.AndroidADB:
            case EndpointPlatform.IOSMedia:
            case EndpointPlatform.IOSApp:
                if (entry.Size > 20L * 1024 * 1024) return null; // avoid multi-hundred MB video staging on thumbnail scroll
                await _remoteSemaphore.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    var tmpDir = Path.Combine(Path.GetTempPath(), "unibridge-thumb-" + Guid.NewGuid().ToString("N")[..8]);
                    Directory.CreateDirectory(tmpDir);
                    try
                    {
                        var tmpFile = Path.Combine(tmpDir, entry.Name);
                        var control = new TransferControl();
                        using var reg = ct.Register(control.Cancel);

                        if (entry.Location.Platform == EndpointPlatform.AndroidMTP)
                        {
                            await transferService.MtpService
                                .DownloadFileAsync(entry.Location.DeviceId, entry.Location.Path, tmpFile, entry.Size, control, _ => { })
                                .ConfigureAwait(false);
                        }
                        else if (entry.Location.Platform == EndpointPlatform.AndroidADB)
                        {
                            await transferService.AdbService
                                .PullFileAsync(entry.Location.DeviceId, entry.Location.Path, tmpFile, entry.Size, control, _ => { })
                                .ConfigureAwait(false);
                        }
                        else
                        {
                            await transferService.IosService
                                .DownloadFileAsync(entry.Location.DeviceId, entry.Location.AppBundleId, entry.Location.Path, tmpFile, entry.Size, control, _ => { })
                                .ConfigureAwait(false);
                        }

                        generated = GenerateLocalImageThumbnailJpeg(tmpFile, maxPixelSize);
                    }
                    finally
                    {
                        try { Directory.Delete(tmpDir, true); } catch { /* ignore */ }
                    }
                }
                catch
                {
                    return null;
                }
                finally
                {
                    _remoteSemaphore.Release();
                }
                break;
        }

        if (generated is { Length: > 0 })
        {
            CacheInMemory(key, generated);
            try { await File.WriteAllBytesAsync(diskPath, generated, ct).ConfigureAwait(false); } catch { /* ignore */ }
        }
        return generated;
    }

    public void ClearCache()
    {
        _memoryCache.Clear();
        try
        {
            if (Directory.Exists(CacheDirectory))
            {
                foreach (var file in Directory.EnumerateFiles(CacheDirectory, "*.jpg"))
                {
                    try { File.Delete(file); } catch { /* ignore */ }
                }
            }
        }
        catch
        {
            // Ignore cleanup errors
        }
    }

    private void CacheInMemory(string key, byte[] bytes)
    {
        if (_memoryCache.Count > 500)
        {
            _memoryCache.Clear();
        }
        _memoryCache[key] = bytes;
    }

    private static string BuildCacheKey(BrowserEntry entry, int maxSize)
    {
        var raw = $"{entry.Location.Platform}|{entry.Location.DeviceId}|{entry.Location.Path}|{entry.Size}|{entry.ModifiedDate.Ticks}|{maxSize}";
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(raw))).ToLowerInvariant();
    }
}

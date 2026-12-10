using System.Security.Cryptography;
using UniBridge.Core.Models;

namespace UniBridge.Core.Services;

/// <summary>
/// Streaming SHA-256 checksum computation and end-to-end file verification across local and connected endpoints.
/// </summary>
public sealed class ChecksumService
{
    public const int BufferSize = 1024 * 1024;

    public static async Task<string> Sha256HexAsync(string filePath, CancellationToken ct = default)
    {
        using var hasher = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        var buffer = new byte[BufferSize];
        await using var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.Read, BufferSize, useAsync: true);
        while (true)
        {
            ct.ThrowIfCancellationRequested();
            int read = await fs.ReadAsync(buffer.AsMemory(0, buffer.Length), ct).ConfigureAwait(false);
            if (read <= 0) break;
            hasher.AppendData(buffer, 0, read);
        }
        return Convert.ToHexString(hasher.GetHashAndReset()).ToLowerInvariant();
    }

    public static async Task<bool> VerifyLocalFileAsync(string filePath, string expectedSha256, CancellationToken ct = default)
    {
        var actual = await Sha256HexAsync(filePath, ct).ConfigureAwait(false);
        return string.Equals(actual, expectedSha256.Trim(), StringComparison.OrdinalIgnoreCase);
    }

    public async Task<string> ComputeSha256Async(
        UnifiedTransferService transferService,
        RemoteLocation location,
        CancellationToken ct = default)
    {
        switch (location.Platform)
        {
            case EndpointPlatform.WindowsPC:
            case EndpointPlatform.Pendrive:
                return await Sha256HexAsync(location.Path, ct).ConfigureAwait(false);

            case EndpointPlatform.WiFiLAN:
                if (string.IsNullOrWhiteSpace(location.BaseUrl))
                    throw new IOException("Wi-Fi peer endpoint URL is missing.");
                return await transferService.WifiClient
                    .FetchRemoteSha256Async(location.BaseUrl, location.Token ?? string.Empty, location.Path, ct)
                    .ConfigureAwait(false);

            case EndpointPlatform.AndroidADB:
                return await transferService.AdbService
                    .ComputeRemoteSha256Async(location.DeviceId, location.Path, ct)
                    .ConfigureAwait(false);

            case EndpointPlatform.AndroidMTP:
            case EndpointPlatform.IOSMedia:
            case EndpointPlatform.IOSApp:
                var tempDir = Path.Combine(Path.GetTempPath(), "unibridge-hash-" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(tempDir);
                try
                {
                    var name = Path.GetFileName(location.Path.TrimEnd('\\', '/'));
                    if (string.IsNullOrWhiteSpace(name)) name = "item.bin";
                    var tempFile = Path.Combine(tempDir, name);
                    var control = new TransferControl();
                    using var reg = ct.Register(control.Cancel);

                    if (location.Platform == EndpointPlatform.AndroidMTP)
                    {
                        await transferService.MtpService
                            .DownloadFileAsync(location.DeviceId, location.Path, tempFile, 0, control, _ => { })
                            .ConfigureAwait(false);
                    }
                    else
                    {
                        await transferService.IosService
                            .DownloadFileAsync(location.DeviceId, location.AppBundleId, location.Path, tempFile, 0, control, _ => { })
                            .ConfigureAwait(false);
                    }

                    return await Sha256HexAsync(tempFile, ct).ConfigureAwait(false);
                }
                finally
                {
                    try { Directory.Delete(tempDir, recursive: true); } catch { /* ignore cleanup failure */ }
                }

            default:
                throw new NotSupportedException($"SHA-256 verification unsupported for {location.Platform}.");
        }
    }
}

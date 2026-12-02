using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Text;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using UniBridge.Core.Models;

namespace UniBridge.App.ViewModels;

public enum PreviewContentKind
{
    Image,
    Video,
    Audio,
    Pdf,
    Text,
    Archive,
    Binary
}

public sealed record ZipEntryPreview(string Name, bool IsDirectory, string SizeText);

public static class PreviewContentHelper
{
    private static readonly HashSet<string> ImageExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp", ".tif", ".tiff", ".ico"
    };

    private static readonly HashSet<string> VideoExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".mp4", ".mov", ".m4v", ".mkv", ".avi", ".wmv", ".webm"
    };

    private static readonly HashSet<string> AudioExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".mp3", ".wav", ".flac", ".aac", ".m4a", ".ogg", ".wma"
    };

    private static readonly HashSet<string> TextExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".txt", ".md", ".markdown", ".log", ".json", ".xml", ".yaml", ".yml", ".csv", ".tsv",
        ".cs", ".swift", ".c", ".h", ".cpp", ".hpp", ".py", ".js", ".ts", ".tsx", ".jsx",
        ".html", ".htm", ".css", ".scss", ".sh", ".ps1", ".bat", ".cmd", ".java", ".kt",
        ".go", ".rs", ".rb", ".php", ".sql", ".ini", ".conf", ".toml", ".rtf", ".config",
        ".csproj", ".xaml"
    };

    public static PreviewContentKind ClassifyFile(string fileNameOrPath)
    {
        var ext = Path.GetExtension(fileNameOrPath);
        if (string.IsNullOrEmpty(ext)) return PreviewContentKind.Binary;
        if (ImageExtensions.Contains(ext)) return PreviewContentKind.Image;
        if (VideoExtensions.Contains(ext)) return PreviewContentKind.Video;
        if (AudioExtensions.Contains(ext)) return PreviewContentKind.Audio;
        if (ext.Equals(".pdf", StringComparison.OrdinalIgnoreCase)) return PreviewContentKind.Pdf;
        if (ext.Equals(".zip", StringComparison.OrdinalIgnoreCase)) return PreviewContentKind.Archive;
        if (TextExtensions.Contains(ext)) return PreviewContentKind.Text;
        return PreviewContentKind.Binary;
    }

    public static ImageSource? LoadBitmapOnLoad(string path, int? decodeWidth, out int pixelWidth, out int pixelHeight)
    {
        pixelWidth = 0;
        pixelHeight = 0;
        try
        {
            if (!File.Exists(path)) return null;
            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
            if (decodeWidth is int w && w > 0)
            {
                bmp.DecodePixelWidth = w;
            }
            bmp.UriSource = new Uri(path);
            bmp.EndInit();
            bmp.Freeze();
            pixelWidth = bmp.PixelWidth;
            pixelHeight = bmp.PixelHeight;
            return bmp;
        }
        catch
        {
            return null;
        }
    }

    public static (string text, int lineCount, bool truncated) ReadTextPreview(string path, int maxBytes = 512 * 1024)
    {
        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            var buffer = new byte[Math.Min(maxBytes + 1, fs.Length)];
            int totalRead = 0;
            while (totalRead < buffer.Length)
            {
                int read = fs.Read(buffer, totalRead, buffer.Length - totalRead);
                if (read == 0) break;
                totalRead += read;
            }

            bool truncated = totalRead > maxBytes || fs.Length > maxBytes;
            int len = Math.Min(totalRead, maxBytes);

            int nullBytes = 0;
            int sampleLen = Math.Min(len, 4096);
            for (int i = 0; i < sampleLen; i++)
            {
                if (buffer[i] == 0) nullBytes++;
            }

            if (sampleLen > 0 && nullBytes > sampleLen / 4)
            {
                return ($"Binary content detected ({FormattingHelpers.FormatByteCount(fs.Length)}).", 1, false);
            }

            string decoded;
            if (len >= 2 && buffer[0] == 0xFF && buffer[1] == 0xFE)
            {
                decoded = Encoding.Unicode.GetString(buffer, 2, len - 2);
            }
            else if (len >= 2 && buffer[0] == 0xFE && buffer[1] == 0xFF)
            {
                decoded = Encoding.BigEndianUnicode.GetString(buffer, 2, len - 2);
            }
            else if (len >= 3 && buffer[0] == 0xEF && buffer[1] == 0xBB && buffer[2] == 0xBF)
            {
                decoded = Encoding.UTF8.GetString(buffer, 3, len - 3);
            }
            else
            {
                decoded = Encoding.UTF8.GetString(buffer, 0, len);
            }

            int lines = string.IsNullOrEmpty(decoded) ? 1 : decoded.Split('\n').Length;
            return (decoded, lines, truncated);
        }
        catch (Exception ex)
        {
            return ($"Unable to read file preview: {ex.Message}", 1, false);
        }
    }

    public static IReadOnlyList<ZipEntryPreview> ReadZipEntries(string path, int maxEntries = 250)
    {
        var items = new List<ZipEntryPreview>();
        try
        {
            using var archive = ZipFile.OpenRead(path);
            foreach (var entry in archive.Entries)
            {
                bool isDir = entry.FullName.EndsWith('/') || (entry.Length == 0 && string.IsNullOrEmpty(entry.Name));
                items.Add(new ZipEntryPreview(
                    entry.FullName,
                    isDir,
                    isDir ? "Folder" : FormattingHelpers.FormatByteCount(entry.Length)));
                if (items.Count >= maxEntries) break;
            }
        }
        catch
        {
            // Ignore malformed or encrypted archive headers gracefully
        }
        return items;
    }

    public static void OpenWithDefaultApp(string localPath)
    {
        Process.Start(new ProcessStartInfo(localPath) { UseShellExecute = true });
    }
}

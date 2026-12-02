using System.IO;
using System.Windows;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Threading;
using UniBridge.App.ViewModels;
using UniBridge.Core.Models;
using UniBridge.Core.Services;

namespace UniBridge.App.Dialogs;

public partial class QuickReviewWindow : Window
{
    private readonly MainViewModel _viewModel;
    private readonly PaneViewModel _pane;
    private readonly DispatcherTimer _mediaTimer;

    private BrowserEntry _currentEntry;
    private string? _resolvedPath;
    private TransferControl? _activeControl;
    private CancellationTokenSource? _loadCts;
    private bool _isDraggingSlider;

    public QuickReviewWindow(MainViewModel viewModel, PaneViewModel pane, BrowserEntry initialEntry, bool autoFetchAnySize = true)
    {
        InitializeComponent();
        _viewModel = viewModel;
        _pane = pane;
        _currentEntry = initialEntry;

        _mediaTimer = new DispatcherTimer
        {
            Interval = TimeSpan.FromMilliseconds(250)
        };
        _mediaTimer.Tick += MediaTimer_Tick;

        Loaded += async (_, _) => await LoadEntryAsync(_currentEntry, forceDownload: autoFetchAnySize);
    }

    protected override void OnClosed(EventArgs e)
    {
        StopAndDetachMedia();
        CancelActiveFetch();
        base.OnClosed(e);
    }

    private List<BrowserEntry> ReviewableEntries =>
        _pane.VisibleEntries
            .Select(vm => vm.Entry)
            .Where(e => !e.IsDirectory)
            .ToList();

    private void UpdateHeaderAndNav()
    {
        var items = ReviewableEntries;
        int idx = items.FindIndex(e => e.Id == _currentEntry.Id);
        PrevButton.IsEnabled = idx > 0;
        NextButton.IsEnabled = idx >= 0 && idx < items.Count - 1;

        var epName = _pane.SelectedEndpoint?.Name ?? "Connected Device";
        var sizeText = FormattingHelpers.FormatByteCount(_currentEntry.Size);
        FileNameText.Text = _currentEntry.Name;
        MetadataText.Text = $"{epName}  •  {sizeText}  •  {_currentEntry.Location.Path}";

        var otherPane = ReferenceEquals(_pane, _viewModel.LeftPane) ? _viewModel.RightPane : _viewModel.LeftPane;
        var otherEp = otherPane.SelectedEndpoint;
        var otherName = otherEp?.Name ?? "Other Pane";
        SaveCopyButton.Content = $"Save Copy to {otherName}";
        SaveCopyButton.IsEnabled = otherEp is not null && !otherEp.IsReadOnly && !otherEp.RequiresAttention && otherPane.CurrentLocation is not null;
    }

    private void HideAllPanels()
    {
        LoadingPanel.Visibility = Visibility.Collapsed;
        PromptPanel.Visibility = Visibility.Collapsed;
        ImagePanel.Visibility = Visibility.Collapsed;
        MediaPanel.Visibility = Visibility.Collapsed;
        TextPanel.Visibility = Visibility.Collapsed;
        ArchivePanel.Visibility = Visibility.Collapsed;
    }

    private void StopAndDetachMedia()
    {
        _mediaTimer.Stop();
        try
        {
            MediaPlayer.Stop();
            MediaPlayer.Source = null;
        }
        catch
        {
            // Ignore WPF MediaElement shutdown errors
        }
        MediaErrorBanner.Visibility = Visibility.Collapsed;
        MediaTimeText.Text = "00:00 / 00:00";
        MediaSeekSlider.Value = 0;
    }

    private void CancelActiveFetch()
    {
        _activeControl?.Cancel();
        _loadCts?.Cancel();
        _activeControl = null;
        _loadCts = null;
    }

    private async Task LoadEntryAsync(BrowserEntry entry, bool forceDownload)
    {
        CancelActiveFetch();
        StopAndDetachMedia();

        _currentEntry = entry;
        _resolvedPath = null;
        PreviewImageControl.Source = null;
        TextPreviewBox.Text = string.Empty;
        ArchiveEntriesList.ItemsSource = null;

        UpdateHeaderAndNav();

        var existingPath = _viewModel.PreviewCache.GetExistingReadablePath(entry);
        if (existingPath is not null)
        {
            _resolvedPath = existingPath;
            await RenderResolvedFileAsync(entry, existingPath);
            return;
        }

        if (!forceDownload && entry.Size > MainViewModel.AutoPreviewMaxBytes)
        {
            ShowPromptPanel(
                iconGlyph: "\uE896",
                title: "Preview Large File on Demand",
                subtitle: $"'{entry.Name}' is {FormattingHelpers.FormatByteCount(entry.Size)} on your connected device. Click below to stream a temporary copy for instant review without adding it to your destination folder.",
                showFetchButton: true);
            return;
        }

        await FetchAndRenderAsync(entry);
    }

    private async Task FetchAndRenderAsync(BrowserEntry entry)
    {
        CancelActiveFetch();
        HideAllPanels();
        LoadingPanel.Visibility = Visibility.Visible;

        var totalBytes = Math.Max(0, entry.Size);
        LoadingTitleText.Text = $"Fetching '{entry.Name}' into temporary review cache...";
        FetchProgressBar.IsIndeterminate = totalBytes <= 0;
        FetchProgressBar.Value = 0;
        FetchStatusText.Text = totalBytes > 0
            ? $"0 B / {FormattingHelpers.FormatByteCount(totalBytes)}"
            : "Transferring from device...";

        var control = new TransferControl();
        var cts = new CancellationTokenSource();
        _activeControl = control;
        _loadCts = cts;

        try
        {
            var resolved = await _viewModel.PreviewCache.ResolvePreviewPathAsync(
                entry,
                control,
                (downloaded, total) =>
                {
                    Dispatcher.BeginInvoke(() =>
                    {
                        if (_currentEntry.Id != entry.Id) return;
                        var denom = total > 0 ? total : totalBytes;
                        if (denom > 0)
                        {
                            FetchProgressBar.IsIndeterminate = false;
                            FetchProgressBar.Value = Math.Clamp(downloaded * 100.0 / denom, 0, 100);
                            FetchStatusText.Text = $"{FormattingHelpers.FormatByteCount(downloaded)} / {FormattingHelpers.FormatByteCount(denom)}";
                        }
                        else
                        {
                            FetchStatusText.Text = $"{FormattingHelpers.FormatByteCount(downloaded)} received...";
                        }
                    });
                });

            if (cts.IsCancellationRequested || _currentEntry.Id != entry.Id) return;
            _resolvedPath = resolved;
            await RenderResolvedFileAsync(entry, resolved);
        }
        catch (OperationCanceledException)
        {
            if (_currentEntry.Id == entry.Id)
            {
                ShowPromptPanel(
                    iconGlyph: "\uE711",
                    title: "Preview Cancelled",
                    subtitle: "Temporary preview download was stopped. Your device files were not modified.",
                    showFetchButton: true);
            }
        }
        catch (Exception ex)
        {
            if (_currentEntry.Id == entry.Id)
            {
                ShowPromptPanel(
                    iconGlyph: "\uE7BA",
                    title: "Unable to Load Content Preview",
                    subtitle: ex.Message,
                    showFetchButton: true);
            }
        }
        finally
        {
            if (ReferenceEquals(_activeControl, control))
            {
                _activeControl = null;
                _loadCts = null;
            }
        }
    }

    private async Task RenderResolvedFileAsync(BrowserEntry entry, string localPath)
    {
        HideAllPanels();
        var kind = PreviewContentHelper.ClassifyFile(entry.Name);

        switch (kind)
        {
            case PreviewContentKind.Image:
            {
                var bitmap = await Task.Run(() =>
                {
                    var img = PreviewContentHelper.LoadBitmapOnLoad(localPath, null, out int w, out int h);
                    return (img, w, h);
                });

                if (_currentEntry.Id != entry.Id) return;
                if (bitmap.img is not null)
                {
                    PreviewImageControl.Source = bitmap.img;
                    ImageResolutionText.Text = $"{bitmap.w} × {bitmap.h} px";
                    ImagePanel.Visibility = Visibility.Visible;
                    return;
                }
                ShowPromptPanel("\uEB9F", "Image Format Not Directly Renderable", "Click 'Open in Default App' to open it with Windows Photos.", showFetchButton: false);
                break;
            }

            case PreviewContentKind.Video:
            case PreviewContentKind.Audio:
            {
                AudioArtBadge.Visibility = kind == PreviewContentKind.Audio ? Visibility.Visible : Visibility.Collapsed;
                MediaErrorBanner.Visibility = Visibility.Collapsed;
                MediaPanel.Visibility = Visibility.Visible;
                MediaPlayer.Source = new Uri(localPath);
                MediaPlayer.Play();
                _mediaTimer.Start();
                break;
            }

            case PreviewContentKind.Text:
            {
                var result = await Task.Run(() => PreviewContentHelper.ReadTextPreview(localPath));
                if (_currentEntry.Id != entry.Id) return;
                TextPreviewBox.Text = result.text;
                TextStatsLabel.Text = result.truncated
                    ? $"{result.lineCount:N0} lines shown (preview capped at 512 KB)"
                    : $"{result.lineCount:N0} lines";
                TextPanel.Visibility = Visibility.Visible;
                break;
            }

            case PreviewContentKind.Archive:
            {
                var items = await Task.Run(() => PreviewContentHelper.ReadZipEntries(localPath));
                if (_currentEntry.Id != entry.Id) return;
                ArchiveEntriesList.ItemsSource = items;
                ArchiveHeaderLabel.Text = $"ZIP Archive Contents ({items.Count} entries shown)";
                ArchivePanel.Visibility = Visibility.Visible;
                break;
            }

            case PreviewContentKind.Pdf:
                ShowPromptPanel(
                    iconGlyph: "\uEA90",
                    title: $"PDF Ready to Open ({FormattingHelpers.FormatByteCount(entry.Size)})",
                    subtitle: "A temporary copy is cached and ready. Click 'Open in Default App' to read it in Microsoft Edge or your default PDF viewer.",
                    showFetchButton: false);
                break;

            default:
                ShowPromptPanel(
                    iconGlyph: "\uE8A5",
                    title: $"Ready to Open Externally ({FormattingHelpers.FormatByteCount(entry.Size)})",
                    subtitle: "Inline preview isn't available for this binary format. Open it directly in your default Windows application or save a copy to your destination folder.",
                    showFetchButton: false);
                break;
        }
    }

    private void ShowPromptPanel(string iconGlyph, string title, string subtitle, bool showFetchButton)
    {
        HideAllPanels();
        PromptIcon.Text = iconGlyph;
        PromptTitleText.Text = title;
        PromptSubtitleText.Text = subtitle;
        FetchNowButton.Visibility = showFetchButton ? Visibility.Visible : Visibility.Collapsed;
        PromptPanel.Visibility = Visibility.Visible;
    }

    private async void PrevButton_Click(object sender, RoutedEventArgs e) => await StepAsync(-1);
    private async void NextButton_Click(object sender, RoutedEventArgs e) => await StepAsync(1);

    private async Task StepAsync(int delta)
    {
        var items = ReviewableEntries;
        int idx = items.FindIndex(e => e.Id == _currentEntry.Id);
        int target = idx + delta;
        if (idx < 0 || target < 0 || target >= items.Count) return;
        var next = items[target];
        _pane.UpdateSelection([new BrowserEntryViewModel(next)]);
        await LoadEntryAsync(next, forceDownload: false);
    }

    private async void FetchNowButton_Click(object sender, RoutedEventArgs e) =>
        await FetchAndRenderAsync(_currentEntry);

    private void CancelFetchButton_Click(object sender, RoutedEventArgs e) =>
        CancelActiveFetch();

    private async void OpenExternalButton_Click(object sender, RoutedEventArgs e)
    {
        var ready = _resolvedPath ?? _viewModel.PreviewCache.GetExistingReadablePath(_currentEntry);
        if (ready is not null && File.Exists(ready))
        {
            try
            {
                PreviewContentHelper.OpenWithDefaultApp(ready);
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, ex.Message, "Open Failed", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
            return;
        }

        await FetchAndRenderAsync(_currentEntry);
        if (_resolvedPath is not null && File.Exists(_resolvedPath))
        {
            try
            {
                PreviewContentHelper.OpenWithDefaultApp(_resolvedPath);
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, ex.Message, "Open Failed", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        }
    }

    private void SaveCopyButton_Click(object sender, RoutedEventArgs e)
    {
        var otherPane = ReferenceEquals(_pane, _viewModel.LeftPane) ? _viewModel.RightPane : _viewModel.LeftPane;
        _ = _viewModel.TransferBetweenPanesAsync(_pane, otherPane, [_currentEntry], TransferMode.Copy);
        Close();
    }

    private void CopyTextButton_Click(object sender, RoutedEventArgs e)
    {
        if (!string.IsNullOrEmpty(TextPreviewBox.Text))
        {
            Clipboard.SetText(TextPreviewBox.Text);
            _viewModel.ShowToast("Text Copied", _currentEntry.Name, "\uE8C8", "#3B82F6");
        }
    }

    private void MediaPlayer_MediaOpened(object sender, RoutedEventArgs e)
    {
        if (MediaPlayer.NaturalDuration.HasTimeSpan)
        {
            var total = MediaPlayer.NaturalDuration.TimeSpan;
            MediaSeekSlider.Maximum = Math.Max(1, total.TotalSeconds);
            MediaTimeText.Text = $"00:00 / {FormatDuration(total)}";
        }
    }

    private void MediaPlayer_MediaEnded(object sender, RoutedEventArgs e)
    {
        MediaPlayer.Stop();
        MediaSeekSlider.Value = 0;
    }

    private void MediaPlayer_MediaFailed(object? sender, ExceptionRoutedEventArgs e)
    {
        _mediaTimer.Stop();
        MediaErrorText.Text = $"Built-in media decoder couldn't play this codec ({e.ErrorException.Message}). You can open the cached file in VLC / Windows Media Player instead.";
        MediaErrorBanner.Visibility = Visibility.Visible;
    }

    private void MediaTimer_Tick(object? sender, EventArgs e)
    {
        if (_isDraggingSlider || !MediaPlayer.NaturalDuration.HasTimeSpan) return;
        var pos = MediaPlayer.Position;
        var total = MediaPlayer.NaturalDuration.TimeSpan;
        MediaSeekSlider.Value = pos.TotalSeconds;
        MediaTimeText.Text = $"{FormatDuration(pos)} / {FormatDuration(total)}";
    }

    private void MediaPlay_Click(object sender, RoutedEventArgs e)
    {
        MediaPlayer.Play();
        _mediaTimer.Start();
    }

    private void MediaPause_Click(object sender, RoutedEventArgs e) => MediaPlayer.Pause();

    private void MediaStop_Click(object sender, RoutedEventArgs e)
    {
        MediaPlayer.Stop();
        MediaSeekSlider.Value = 0;
    }

    private void MediaSeekSlider_DragStarted(object sender, DragStartedEventArgs e) => _isDraggingSlider = true;

    private void MediaSeekSlider_DragCompleted(object sender, DragCompletedEventArgs e)
    {
        _isDraggingSlider = false;
        MediaPlayer.Position = TimeSpan.FromSeconds(MediaSeekSlider.Value);
    }

    private async void Window_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            Close();
            e.Handled = true;
        }
        else if (e.Key == Key.Left && PrevButton.IsEnabled)
        {
            await StepAsync(-1);
            e.Handled = true;
        }
        else if (e.Key == Key.Right && NextButton.IsEnabled)
        {
            await StepAsync(1);
            e.Handled = true;
        }
    }

    private static string FormatDuration(TimeSpan span) =>
        span.TotalHours >= 1
            ? span.ToString(@"hh\:mm\:ss")
            : span.ToString(@"mm\:ss");
}

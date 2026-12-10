using System.Collections.ObjectModel;
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using UniBridge.Core.Models;
using UniBridge.Core.Services;

namespace UniBridge.App.ViewModels;

public enum PaneViewMode
{
    List,
    Grid
}

public enum EntryCategory
{
    All,
    Folders,
    Images,
    Videos,
    Audio,
    Documents,
    Archives
}

public sealed record BreadcrumbSegment(string Title, RemoteLocation Location);

public sealed record QuickFolderItem(string Title, string IconGlyph, string Path);

public sealed record ConflictPolicyOption(ConflictPolicy Policy, string DisplayName)
{
    public override string ToString() => DisplayName;
}

public sealed record SortFieldOption(SortField Field, string DisplayName)
{
    public override string ToString() => DisplayName;
}

public sealed class CategoryChipViewModel
{
    public EntryCategory Category { get; init; }
    public required string Title { get; init; }
    public required string IconGlyph { get; init; }
    public int Count { get; init; }
    public bool IsSelected { get; init; }
    public string CountText => Count > 0 && Category != EntryCategory.All ? Count.ToString() : "";
    public bool ShowCount => Category != EntryCategory.All && Count > 0;
}

public sealed class DeviceChipViewModel
{
    public required StorageEndpoint Endpoint { get; init; }
    public required string IconGlyph { get; init; }
    public required string AccentColor { get; init; }
    public string StatusDotColor => Endpoint.RequiresAttention ? "#F59E0B" : "#10B981";
    public bool IsLeft { get; init; }
    public bool IsRight { get; init; }
    public bool IsAssigned => IsLeft || IsRight;
    public bool IsPendrive => Endpoint.Platform == EndpointPlatform.Pendrive && Endpoint.Drive is not null;
    public bool HasCapacity => Endpoint.TotalBytes > 0;
    public double UsagePercent => Endpoint.UsageFraction * 100.0;
    public string SubtitleText => Endpoint.TotalBytes > 0
        ? $"{FormattingHelpers.FormatByteCount(Endpoint.AvailableBytes)} free"
        : (Endpoint.RequiresAttention ? "Action needed" : Endpoint.DetailBadge);
    public string BorderColor => IsAssigned ? AccentColor : "#30363D";
}

public sealed class BrowserEntryViewModel : ObservableObject
{
    private static readonly HashSet<string> ImageExts = new(StringComparer.OrdinalIgnoreCase)
        { "jpg", "jpeg", "png", "gif", "webp", "bmp" };
    private static readonly HashSet<string> VideoExts = new(StringComparer.OrdinalIgnoreCase)
        { "mp4", "mov", "mkv", "avi", "webm", "m4v", "wmv" };
    private static readonly HashSet<string> AudioExts = new(StringComparer.OrdinalIgnoreCase)
        { "mp3", "wav", "flac", "aac", "m4a", "ogg", "wma" };
    private static readonly HashSet<string> DocExts = new(StringComparer.OrdinalIgnoreCase)
        { "pdf", "doc", "docx", "txt", "md", "rtf", "csv", "xls", "xlsx", "ppt", "pptx", "json", "xml" };
    private static readonly HashSet<string> ArchiveExts = new(StringComparer.OrdinalIgnoreCase)
        { "zip", "rar", "7z", "tar", "gz", "iso", "apk", "ipa" };

    public BrowserEntry Entry { get; }
    public string Name => Entry.Name;
    public bool IsDirectory => Entry.IsDirectory;
    public long Size => Entry.Size;
    public DateTime ModifiedDate => Entry.ModifiedDate;
    public string KindDescription => Entry.KindDescription;
    public string DisplaySize => Entry.IsDirectory ? "--" : FormattingHelpers.FormatByteCount(Entry.Size);
    public string ShortSizeLabel => Entry.IsDirectory ? "Folder" : FormattingHelpers.FormatByteCount(Entry.Size);
    public string DisplayDate => Entry.ModifiedDate == DateTime.MinValue
        ? "--"
        : Entry.ModifiedDate.ToString("yyyy-MM-dd HH:mm");

    public bool HasRelativeSearchPath => !string.IsNullOrEmpty(Entry.RelativeSearchPath);
    public string RelativeSearchPathText => string.IsNullOrEmpty(Entry.RelativeSearchPath)
        ? string.Empty
        : $"in {Entry.RelativeSearchPath}";
    public string ExtensionBadge => !Entry.IsDirectory && !string.IsNullOrEmpty(Entry.FileExtension)
        ? Entry.FileExtension.ToUpperInvariant()
        : "";
    public bool HasExtensionBadge => !string.IsNullOrEmpty(ExtensionBadge);
    public bool IsImageFile => !Entry.IsDirectory && ImageExts.Contains(Entry.FileExtension);

    public string IconGlyph { get; }
    public string IconColor { get; }

    private ImageSource? _thumbnail;
    private bool _thumbnailLoaded;
    public ImageSource? Thumbnail
    {
        get
        {
            if (!_thumbnailLoaded && IsImageFile && Entry.Location.IsLocal)
            {
                _thumbnailLoaded = true;
                _thumbnail = TryLoadThumbnail(Entry.Location.Path, 140);
            }
            return _thumbnail;
        }
    }

    public bool HasThumbnail => Thumbnail is not null;

    public void SetThumbnailBytes(byte[] jpegBytes)
    {
        try
        {
            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.DecodePixelWidth = 140;
            bmp.StreamSource = new MemoryStream(jpegBytes);
            bmp.EndInit();
            bmp.Freeze();

            _thumbnail = bmp;
            _thumbnailLoaded = true;
            OnPropertyChanged(nameof(Thumbnail));
            OnPropertyChanged(nameof(HasThumbnail));
        }
        catch
        {
            _thumbnailLoaded = true;
        }
    }

    public BrowserEntryViewModel(BrowserEntry entry)
    {
        Entry = entry;
        (IconGlyph, IconColor) = ResolveIcon(entry);
    }

    public static bool MatchesCategory(BrowserEntry entry, EntryCategory category) => category switch
    {
        EntryCategory.All => true,
        EntryCategory.Folders => entry.IsDirectory,
        EntryCategory.Images => !entry.IsDirectory && (ImageExts.Contains(entry.FileExtension) || entry.FileExtension.Equals("heic", StringComparison.OrdinalIgnoreCase) || entry.FileExtension.Equals("svg", StringComparison.OrdinalIgnoreCase)),
        EntryCategory.Videos => !entry.IsDirectory && VideoExts.Contains(entry.FileExtension),
        EntryCategory.Audio => !entry.IsDirectory && AudioExts.Contains(entry.FileExtension),
        EntryCategory.Documents => !entry.IsDirectory && DocExts.Contains(entry.FileExtension),
        EntryCategory.Archives => !entry.IsDirectory && ArchiveExts.Contains(entry.FileExtension),
        _ => true
    };

    public static ImageSource? TryLoadThumbnail(string path, int decodeWidth)
    {
        try
        {
            if (!File.Exists(path)) return null;
            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.UriSource = new Uri(path);
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.DecodePixelWidth = decodeWidth;
            bmp.EndInit();
            bmp.Freeze();
            return bmp;
        }
        catch
        {
            return null;
        }
    }

    private static (string glyph, string color) ResolveIcon(BrowserEntry entry)
    {
        if (entry.IsDirectory) return ("\uE8B7", "#60A5FA");
        if (ImageExts.Contains(entry.FileExtension) || entry.FileExtension is "heic" or "svg") return ("\uEB9F", "#F472B6");
        if (VideoExts.Contains(entry.FileExtension)) return ("\uE8B2", "#C084FC");
        if (AudioExts.Contains(entry.FileExtension)) return ("\uE8D6", "#34D399");
        if (ArchiveExts.Contains(entry.FileExtension)) return ("\uE7B8", "#FBBF24");
        if (DocExts.Contains(entry.FileExtension)) return ("\uE8A5", "#93C5FD");
        if (entry.FileExtension is "exe" or "msi" or "ps1" or "bat" or "sh") return ("\uE756", "#FB923C");
        return ("\uE7C3", "#9CA3AF");
    }
}

public sealed class TransferJobViewModel : ObservableObject
{
    public Guid Id { get; } = Guid.NewGuid();
    public TransferControl Control { get; } = new();

    private string _title;
    public string Title
    {
        get => _title;
        set => SetProperty(ref _title, value);
    }

    private string _subtitle;
    public string Subtitle
    {
        get => _subtitle;
        set => SetProperty(ref _subtitle, value);
    }

    private TransferState _state = TransferState.Preparing;
    public TransferState State
    {
        get => _state;
        set
        {
            if (SetProperty(ref _state, value))
            {
                OnPropertyChanged(nameof(IsActive));
                OnPropertyChanged(nameof(IsPaused));
                OnPropertyChanged(nameof(CanPause));
                OnPropertyChanged(nameof(CanResume));
                OnPropertyChanged(nameof(CanCancel));
                OnPropertyChanged(nameof(StateLabel));
                OnPropertyChanged(nameof(StateColor));
            }
        }
    }

    private double _progressPercent;
    public double ProgressPercent
    {
        get => _progressPercent;
        set => SetProperty(ref _progressPercent, value);
    }

    private string _currentFileName = "Preparing...";
    public string CurrentFileName
    {
        get => _currentFileName;
        set => SetProperty(ref _currentFileName, value);
    }

    private string _statsLine = "";
    public string StatsLine
    {
        get => _statsLine;
        set => SetProperty(ref _statsLine, value);
    }

    private string? _errorMessage;
    public string? ErrorMessage
    {
        get => _errorMessage;
        set
        {
            if (SetProperty(ref _errorMessage, value))
            {
                OnPropertyChanged(nameof(HasError));
            }
        }
    }

    private bool _isSyncMode;
    public bool IsSyncMode
    {
        get => _isSyncMode;
        set
        {
            if (SetProperty(ref _isSyncMode, value))
            {
                OnPropertyChanged(nameof(ModeBadgeText));
            }
        }
    }

    private bool _verifySha256;
    public bool VerifySha256
    {
        get => _verifySha256;
        set
        {
            if (SetProperty(ref _verifySha256, value))
            {
                OnPropertyChanged(nameof(HasVerifiedBadge));
                OnPropertyChanged(nameof(VerifiedBadgeText));
            }
        }
    }

    private int _filesVerified;
    public int FilesVerified
    {
        get => _filesVerified;
        set
        {
            if (SetProperty(ref _filesVerified, value))
            {
                OnPropertyChanged(nameof(HasVerifiedBadge));
                OnPropertyChanged(nameof(VerifiedBadgeText));
            }
        }
    }

    private string? _lastVerifiedSha256;
    public string? LastVerifiedSha256
    {
        get => _lastVerifiedSha256;
        set => SetProperty(ref _lastVerifiedSha256, value);
    }

    public string ModeBadgeText => IsSyncMode ? "SYNC" : string.Empty;
    public bool HasVerifiedBadge => VerifySha256 && (_filesVerified > 0 || State == TransferState.Completed);
    public string VerifiedBadgeText => _filesVerified > 0 ? $"SHA-256 ({_filesVerified})" : "SHA-256";

    public bool HasError => !string.IsNullOrEmpty(ErrorMessage);
    public bool IsActive => State is TransferState.Queued or TransferState.Preparing or TransferState.Transferring or TransferState.Paused;
    public bool IsPaused => State == TransferState.Paused;
    public bool CanPause => State == TransferState.Transferring || State == TransferState.Preparing;
    public bool CanResume => State == TransferState.Paused;
    public bool CanCancel => IsActive;

    public string StateLabel => State switch
    {
        TransferState.Queued => "Queued",
        TransferState.Preparing => "Preparing",
        TransferState.Transferring => "Transferring",
        TransferState.Paused => "Paused",
        TransferState.Completed => "Completed",
        TransferState.CompletedWithSkips => "Done (with skips)",
        TransferState.Cancelled => "Cancelled",
        TransferState.Failed => "Failed",
        _ => State.ToString()
    };

    public string StateColor => State switch
    {
        TransferState.Completed => "#10B981",
        TransferState.CompletedWithSkips => "#F59E0B",
        TransferState.Paused => "#F59E0B",
        TransferState.Failed or TransferState.Cancelled => "#EF4444",
        _ => "#3B82F6"
    };

    public ICommand PauseCommand { get; }
    public ICommand ResumeCommand { get; }
    public ICommand CancelCommand { get; }

    public TransferJobViewModel(string title, string subtitle)
    {
        _title = title;
        _subtitle = subtitle;
        PauseCommand = new RelayCommand(() =>
        {
            Control.Pause();
            State = TransferState.Paused;
        }, () => CanPause);
        ResumeCommand = new RelayCommand(() =>
        {
            Control.Resume();
            State = TransferState.Transferring;
        }, () => CanResume);
        CancelCommand = new RelayCommand(() =>
        {
            Control.Cancel();
            State = TransferState.Cancelled;
        }, () => CanCancel);
    }

    public void UpdateProgress(TransferProgressSnapshot snap)
    {
        if (State == TransferState.Preparing)
        {
            State = TransferState.Transferring;
        }
        ProgressPercent = snap.TotalBytes > 0
            ? Math.Clamp(100.0 * snap.BytesTransferred / snap.TotalBytes, 0.0, 100.0)
            : (snap.TotalFiles > 0 ? 100.0 * snap.FilesCompleted / snap.TotalFiles : 0.0);

        CurrentFileName = string.IsNullOrEmpty(snap.CurrentFileName) ? "Working..." : snap.CurrentFileName;
        var bytesPart = $"{FormattingHelpers.FormatByteCount(snap.BytesTransferred)} / {FormattingHelpers.FormatByteCount(snap.TotalBytes)}";
        var filesPart = $"{snap.FilesCompleted}/{snap.TotalFiles} files";
        var speedPart = FormattingHelpers.FormatSpeed(snap.SpeedBytesPerSecond);
        var etaPart = FormattingHelpers.FormatDuration(snap.EstimatedSecondsRemaining);
        StatsLine = $"{bytesPart}  •  {filesPart}  •  {speedPart}  •  ETA {etaPart}";
        if (snap.FilesVerified > _filesVerified)
        {
            FilesVerified = snap.FilesVerified;
        }
        if (!string.IsNullOrEmpty(snap.LastVerifiedSha256))
        {
            LastVerifiedSha256 = snap.LastVerifiedSha256;
        }
    }
}

public sealed class PaneViewModel : ObservableObject
{
    private readonly UnifiedTransferService _transferService;
    private readonly ThumbnailService _thumbnailService;
    private readonly DeepSearchService _deepSearchService;
    private readonly List<RemoteLocation> _backStack = [];
    private readonly List<RemoteLocation> _forwardStack = [];
    private List<BrowserEntry> _rawEntries = [];
    private CancellationTokenSource? _loadCts;
    private CancellationTokenSource? _deepSearchCts;
    private CancellationTokenSource? _thumbCts;
    private bool _suppressEndpointSelection;

    public string PaneTitle { get; }
    public bool IsLeftPane { get; }
    public string PaneAccentColor => IsLeftPane ? "#3B82F6" : "#14B8A6";
    public ObservableCollection<StorageEndpoint> Endpoints { get; } = [];
    public ObservableCollection<BrowserEntryViewModel> VisibleEntries { get; } = [];
    public ObservableCollection<BreadcrumbSegment> Breadcrumbs { get; } = [];
    public ObservableCollection<QuickFolderItem> QuickFolders { get; } = [];
    public ObservableCollection<CategoryChipViewModel> CategoryChips { get; } = [];
    public List<BrowserEntry> SelectedEntries { get; private set; } = [];

    public static IReadOnlyList<SortFieldOption> SortOptions { get; } =
    [
        new(SortField.Name, "Name"),
        new(SortField.Size, "Size"),
        new(SortField.DateModified, "Modified"),
        new(SortField.Kind, "Kind")
    ];

    public event Action<PaneViewModel>? SelectionChanged;
    public event Action<PaneViewModel>? EndpointChanged;

    private bool _isActivePane;
    public bool IsActivePane
    {
        get => _isActivePane;
        set
        {
            if (SetProperty(ref _isActivePane, value))
            {
                OnPropertyChanged(nameof(PaneBorderColor));
                OnPropertyChanged(nameof(PaneBorderThicknessValue));
            }
        }
    }

    public string PaneBorderColor => IsActivePane ? PaneAccentColor : "#30363D";
    public Thickness PaneBorderThicknessValue => IsActivePane ? new Thickness(1.5) : new Thickness(1);

    private PaneViewMode _viewMode = PaneViewMode.List;
    public PaneViewMode ViewMode
    {
        get => _viewMode;
        set
        {
            if (SetProperty(ref _viewMode, value))
            {
                OnPropertyChanged(nameof(IsListView));
                OnPropertyChanged(nameof(IsGridView));
            }
        }
    }

    public bool IsListView => ViewMode == PaneViewMode.List;
    public bool IsGridView => ViewMode == PaneViewMode.Grid;

    private EntryCategory _activeCategory = EntryCategory.All;
    public EntryCategory ActiveCategory
    {
        get => _activeCategory;
        set
        {
            if (SetProperty(ref _activeCategory, value))
            {
                ApplyFilter();
            }
        }
    }

    private StorageEndpoint? _selectedEndpoint;
    public StorageEndpoint? SelectedEndpoint
    {
        get => _selectedEndpoint;
        set
        {
            if (SetProperty(ref _selectedEndpoint, value))
            {
                OnPropertyChanged(nameof(ShowQuickFolders));
                OnPropertyChanged(nameof(CanEject));
                OnPropertyChanged(nameof(ShowAttentionOverlay));
                OnPropertyChanged(nameof(CanModifyFilesystem));
                OnPropertyChanged(nameof(EndpointSubtitle));
                OnPropertyChanged(nameof(FreeSpaceSummary));
                OnPropertyChanged(nameof(AttentionGuideSteps));
                OnPropertyChanged(nameof(IsEmpty));
                EndpointChanged?.Invoke(this);

                if (!_suppressEndpointSelection && value is not null)
                {
                    _backStack.Clear();
                    _forwardStack.Clear();
                    _activeCategory = EntryCategory.All;
                    OnPropertyChanged(nameof(ActiveCategory));
                    _ = NavigateToAsync(value.RootLocation, recordHistory: false);
                }
            }
        }
    }

    private RemoteLocation? _currentLocation;
    public RemoteLocation? CurrentLocation
    {
        get => _currentLocation;
        private set
        {
            if (SetProperty(ref _currentLocation, value))
            {
                RebuildBreadcrumbs();
                OnPropertyChanged(nameof(CanNavigateUp));
            }
        }
    }

    private string _searchQuery = string.Empty;
    public string SearchQuery
    {
        get => _searchQuery;
        set
        {
            if (SetProperty(ref _searchQuery, value))
            {
                OnPropertyChanged(nameof(HasFiltersActive));
                if (IsDeepSearch && !string.IsNullOrWhiteSpace(_searchQuery))
                {
                    TriggerDeepSearch();
                }
                else
                {
                    _deepSearchCts?.Cancel();
                    DeepSearchStatusText = null;
                    IsDeepSearching = false;
                    ApplyFilter();
                }
            }
        }
    }

    private bool _isDeepSearch;
    public bool IsDeepSearch
    {
        get => _isDeepSearch;
        set
        {
            if (SetProperty(ref _isDeepSearch, value))
            {
                OnPropertyChanged(nameof(HasDeepSearchStatus));
                if (_isDeepSearch && !string.IsNullOrWhiteSpace(SearchQuery))
                {
                    TriggerDeepSearch();
                }
                else if (!_isDeepSearch)
                {
                    _deepSearchCts?.Cancel();
                    IsDeepSearching = false;
                    DeepSearchStatusText = null;
                    ApplyFilter();
                }
            }
        }
    }

    private bool _isDeepSearching;
    public bool IsDeepSearching
    {
        get => _isDeepSearching;
        set => SetProperty(ref _isDeepSearching, value);
    }

    private string? _deepSearchStatusText;
    public string? DeepSearchStatusText
    {
        get => _deepSearchStatusText;
        set
        {
            if (SetProperty(ref _deepSearchStatusText, value))
            {
                OnPropertyChanged(nameof(HasDeepSearchStatus));
            }
        }
    }

    public bool HasDeepSearchStatus => IsDeepSearch && !string.IsNullOrEmpty(_deepSearchStatusText);
    public bool CanRevealInContainingFolder => SelectedEntries.Count == 1 && !string.IsNullOrEmpty(SelectedEntries[0].RelativeSearchPath);

    private bool _showHidden;
    public bool ShowHidden
    {
        get => _showHidden;
        set
        {
            if (SetProperty(ref _showHidden, value))
            {
                _ = RefreshAsync();
            }
        }
    }

    private SortField _sortField = SortField.Name;
    public SortField SortField
    {
        get => _sortField;
        set
        {
            if (SetProperty(ref _sortField, value))
            {
                _ = RefreshAsync();
            }
        }
    }

    private bool _sortAscending = true;
    public bool SortAscending
    {
        get => _sortAscending;
        set
        {
            if (SetProperty(ref _sortAscending, value))
            {
                OnPropertyChanged(nameof(SortDirectionGlyph));
                _ = RefreshAsync();
            }
        }
    }

    private bool _isLoading;
    public bool IsLoading
    {
        get => _isLoading;
        set
        {
            if (SetProperty(ref _isLoading, value))
            {
                OnPropertyChanged(nameof(IsEmpty));
            }
        }
    }

    private string? _errorMessage;
    public string? ErrorMessage
    {
        get => _errorMessage;
        set
        {
            if (SetProperty(ref _errorMessage, value))
            {
                OnPropertyChanged(nameof(HasError));
                OnPropertyChanged(nameof(IsEmpty));
            }
        }
    }

    public bool HasError => !string.IsNullOrEmpty(ErrorMessage);
    public bool IsEmpty => !IsLoading && !ShowAttentionOverlay && !HasError && VisibleEntries.Count == 0;
    public bool HasFiltersActive => ActiveCategory != EntryCategory.All || !string.IsNullOrWhiteSpace(SearchQuery);
    public bool ShowQuickFolders => SelectedEndpoint?.Platform == EndpointPlatform.WindowsPC;
    public bool CanEject => SelectedEndpoint?.Platform == EndpointPlatform.Pendrive && SelectedEndpoint.Drive is not null;
    public bool ShowAttentionOverlay => SelectedEndpoint?.RequiresAttention == true;
    public bool CanModifyFilesystem => SelectedEndpoint is { IsReadOnly: false, RequiresAttention: false };
    public bool CanNavigateBack => _backStack.Count > 0;
    public bool CanNavigateForward => _forwardStack.Count > 0;
    public bool CanNavigateUp => CurrentLocation is not null && SelectedEndpoint is not null && !IsAtRoot(CurrentLocation, SelectedEndpoint.RootLocation);
    public bool HasSelection => SelectedEntries.Count > 0;
    public bool IsSingleSelection => SelectedEntries.Count == 1;
    public string SortDirectionGlyph => SortAscending ? "▲" : "▼";
    public string EndpointSubtitle => SelectedEndpoint?.Subtitle ?? "No device selected";

    public IReadOnlyList<string> AttentionGuideSteps
    {
        get
        {
            if (SelectedEndpoint?.Platform is EndpointPlatform.IOSMedia or EndpointPlatform.IOSApp)
            {
                return
                [
                    "1. Unlock your iPhone or iPad with its passcode.",
                    "2. Tap 'Trust This Computer' if prompted on screen.",
                    "3. Keep the screen awake and click Retry / Rescan below."
                ];
            }
            return
            [
                "1. Unlock your Android phone screen.",
                "2. Pull down Notifications -> tap 'USB' -> choose 'File Transfer (MTP)'.",
                "3. Optional: enable USB Debugging for faster ADB folder transfers."
            ];
        }
    }

    public string FreeSpaceSummary => SelectedEndpoint switch
    {
        null => "",
        { TotalBytes: > 0 } ep => $"{FormattingHelpers.FormatByteCount(ep.AvailableBytes)} free of {FormattingHelpers.FormatByteCount(ep.TotalBytes)}",
        { StatusMessage: { Length: > 0 } msg } => msg,
        _ => ""
    };

    public string SelectionSummary
    {
        get
        {
            var total = VisibleEntries.Count;
            if (SelectedEntries.Count == 0)
            {
                return $"{total} item{(total == 1 ? "" : "s")}";
            }
            var selectedBytes = SelectedEntries.Where(e => !e.IsDirectory).Sum(e => e.Size);
            return selectedBytes > 0
                ? $"{SelectedEntries.Count} of {total} selected ({FormattingHelpers.FormatByteCount(selectedBytes)})"
                : $"{SelectedEntries.Count} of {total} selected";
        }
    }

    public string SelectionBarText
    {
        get
        {
            if (SelectedEntries.Count == 0) return "";
            var selectedBytes = SelectedEntries.Where(e => !e.IsDirectory).Sum(e => e.Size);
            return $"{SelectedEntries.Count} selected  •  {FormattingHelpers.FormatByteCount(selectedBytes)}";
        }
    }

    public string EmptyStateText => ShowAttentionOverlay
        ? SelectedEndpoint?.StatusMessage ?? "Device needs attention"
        : string.IsNullOrWhiteSpace(SearchQuery)
            ? (ActiveCategory == EntryCategory.All ? "Folder is empty" : $"No {ActiveCategory.ToString().ToLowerInvariant()} in this folder")
            : $"No items matching \"{SearchQuery}\"";

    public ICommand BackCommand { get; }
    public ICommand ForwardCommand { get; }
    public ICommand UpCommand { get; }
    public ICommand RefreshCommand { get; }
    public ICommand ToggleSortDirectionCommand { get; }
    public ICommand SetListViewCommand { get; }
    public ICommand SetGridViewCommand { get; }
    public ICommand ResetFiltersCommand { get; }
    public ICommand ClearSearchCommand { get; }
    public ICommand ToggleDeepSearchCommand { get; }

    public PaneViewModel(
        string paneTitle,
        bool isLeftPane,
        UnifiedTransferService transferService,
        ThumbnailService? thumbnailService = null,
        DeepSearchService? deepSearchService = null)
    {
        PaneTitle = paneTitle;
        IsLeftPane = isLeftPane;
        _transferService = transferService;
        _thumbnailService = thumbnailService ?? new ThumbnailService();
        _deepSearchService = deepSearchService ?? new DeepSearchService();

        BackCommand = new AsyncRelayCommand(GoBackAsync, () => CanNavigateBack);
        ForwardCommand = new AsyncRelayCommand(GoForwardAsync, () => CanNavigateForward);
        UpCommand = new AsyncRelayCommand(GoUpAsync, () => CanNavigateUp);
        RefreshCommand = new AsyncRelayCommand(RefreshAsync);
        ToggleSortDirectionCommand = new RelayCommand(() => SortAscending = !SortAscending);
        SetListViewCommand = new RelayCommand(() => ViewMode = PaneViewMode.List);
        SetGridViewCommand = new RelayCommand(() => ViewMode = PaneViewMode.Grid);
        ResetFiltersCommand = new RelayCommand(() =>
        {
            _searchQuery = string.Empty;
            OnPropertyChanged(nameof(SearchQuery));
            ActiveCategory = EntryCategory.All;
            if (IsDeepSearch)
            {
                IsDeepSearch = false;
            }
            ApplyFilter();
        });
        ClearSearchCommand = new RelayCommand(() => SearchQuery = string.Empty);
        ToggleDeepSearchCommand = new RelayCommand(() => IsDeepSearch = !IsDeepSearch);

        PopulateQuickFolders();
    }

    private void PopulateQuickFolders()
    {
        var candidates = new (string title, string icon, Environment.SpecialFolder folder)[]
        {
            ("Home", "\uE80F", Environment.SpecialFolder.UserProfile),
            ("Desktop", "\uE7F4", Environment.SpecialFolder.DesktopDirectory),
            ("Downloads", "\uE896", Environment.SpecialFolder.UserProfile),
            ("Documents", "\uE8A5", Environment.SpecialFolder.MyDocuments),
            ("Pictures", "\uEB9F", Environment.SpecialFolder.MyPictures),
            ("Videos", "\uE8B2", Environment.SpecialFolder.MyVideos)
        };

        foreach (var (title, icon, folder) in candidates)
        {
            var path = title == "Downloads"
                ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads")
                : Environment.GetFolderPath(folder);

            if (!string.IsNullOrEmpty(path) && Directory.Exists(path))
            {
                QuickFolders.Add(new QuickFolderItem(title, icon, path));
            }
        }
    }

    public void UpdateSelection(IReadOnlyList<BrowserEntryViewModel> selected)
    {
        SelectedEntries = selected.Select(x => x.Entry).ToList();
        OnPropertyChanged(nameof(SelectionSummary));
        OnPropertyChanged(nameof(SelectionBarText));
        OnPropertyChanged(nameof(HasSelection));
        OnPropertyChanged(nameof(IsSingleSelection));
        OnPropertyChanged(nameof(CanRevealInContainingFolder));
        SelectionChanged?.Invoke(this);
        RelayCommand.RaiseCanExecuteChanged();
    }

    public async Task SetAvailableEndpointsAsync(IReadOnlyList<StorageEndpoint> endpoints, string? preferredEndpointId)
    {
        var currentId = preferredEndpointId ?? SelectedEndpoint?.Id;
        var previousLocation = CurrentLocation;

        _suppressEndpointSelection = true;
        try
        {
            Endpoints.Clear();
            foreach (var ep in endpoints)
            {
                Endpoints.Add(ep);
            }

            var target = Endpoints.FirstOrDefault(e => e.Id == currentId) ?? Endpoints.FirstOrDefault();
            SelectedEndpoint = target;
        }
        finally
        {
            _suppressEndpointSelection = false;
        }

        if (SelectedEndpoint is null)
        {
            CurrentLocation = null;
            VisibleEntries.Clear();
            return;
        }

        if (previousLocation is not null
            && previousLocation.Platform == SelectedEndpoint.Platform
            && previousLocation.DeviceId == SelectedEndpoint.RootLocation.DeviceId
            && previousLocation.AppBundleId == SelectedEndpoint.RootLocation.AppBundleId)
        {
            await NavigateToAsync(previousLocation, recordHistory: false);
        }
        else
        {
            _backStack.Clear();
            _forwardStack.Clear();
            _activeCategory = EntryCategory.All;
            OnPropertyChanged(nameof(ActiveCategory));
            await NavigateToAsync(SelectedEndpoint.RootLocation, recordHistory: false);
        }
    }

    public async Task NavigateToAsync(RemoteLocation location, bool recordHistory = true)
    {
        _deepSearchCts?.Cancel();
        if (_isDeepSearching || !string.IsNullOrEmpty(_deepSearchStatusText))
        {
            IsDeepSearching = false;
            DeepSearchStatusText = null;
        }
        _loadCts?.Cancel();
        _loadCts = new CancellationTokenSource();
        var ct = _loadCts.Token;

        if (recordHistory && CurrentLocation is not null && CurrentLocation != location)
        {
            _backStack.Add(CurrentLocation);
            _forwardStack.Clear();
        }

        CurrentLocation = location;
        OnPropertyChanged(nameof(CanNavigateBack));
        OnPropertyChanged(nameof(CanNavigateForward));
        OnPropertyChanged(nameof(EmptyStateText));

        if (SelectedEndpoint?.RequiresAttention == true)
        {
            _rawEntries = [];
            VisibleEntries.Clear();
            RebuildCategoryChips();
            ErrorMessage = SelectedEndpoint.StatusMessage;
            OnPropertyChanged(nameof(SelectionSummary));
            OnPropertyChanged(nameof(IsEmpty));
            return;
        }

        IsLoading = true;
        ErrorMessage = null;
        try
        {
            var entries = await _transferService.ListEntriesAsync(location, ShowHidden, SortField, SortAscending, ct);
            if (ct.IsCancellationRequested) return;

            _rawEntries = entries;
            ApplyFilter();
        }
        catch (OperationCanceledException)
        {
            // Superseded by newer navigation
        }
        catch (Exception ex)
        {
            _rawEntries = [];
            VisibleEntries.Clear();
            RebuildCategoryChips();
            ErrorMessage = ex.Message;
            OnPropertyChanged(nameof(SelectionSummary));
            OnPropertyChanged(nameof(IsEmpty));
        }
        finally
        {
            IsLoading = false;
            RelayCommand.RaiseCanExecuteChanged();
        }
    }

    public async Task RevealInContainingFolderAsync(BrowserEntry? entry = null)
    {
        var target = entry ?? (SelectedEntries.Count == 1 ? SelectedEntries[0] : null);
        if (target is null) return;

        var parentLoc = DeepSearchService.GetParentFolderLocation(target);
        _deepSearchCts?.Cancel();
        _isDeepSearch = false;
        _isDeepSearching = false;
        _deepSearchStatusText = null;
        _searchQuery = string.Empty;
        OnPropertyChanged(nameof(IsDeepSearch));
        OnPropertyChanged(nameof(IsDeepSearching));
        OnPropertyChanged(nameof(DeepSearchStatusText));
        OnPropertyChanged(nameof(HasDeepSearchStatus));
        OnPropertyChanged(nameof(SearchQuery));
        OnPropertyChanged(nameof(HasFiltersActive));

        await NavigateToAsync(parentLoc, recordHistory: true);
    }

    private void TriggerDeepSearch()
    {
        var loc = CurrentLocation;
        var q = SearchQuery.Trim();
        if (loc is null || string.IsNullOrEmpty(q)) return;

        _deepSearchCts?.Cancel();
        _deepSearchCts = new CancellationTokenSource();
        var ct = _deepSearchCts.Token;

        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(260, ct).ConfigureAwait(false);
                var ui = Application.Current?.Dispatcher;
                void Dispatch(Action action)
                {
                    if (ui is not null) _ = ui.BeginInvoke(action);
                    else action();
                }

                Dispatch(() =>
                {
                    IsDeepSearching = true;
                    DeepSearchStatusText = $"Searching subfolders of '{loc.Path}' for \"{q}\"...";
                });

                var progress = new Progress<List<BrowserEntry>>(partial =>
                {
                    if (ct.IsCancellationRequested) return;
                    var snapshot = partial.ToList();
                    Dispatch(() =>
                    {
                        if (ct.IsCancellationRequested) return;
                        PopulateEntries(snapshot, snapshot);
                        DeepSearchStatusText = $"Deep search: {snapshot.Count} matches in subfolders";
                    });
                });

                var finalResults = await _deepSearchService
                    .SearchAsync(loc, q, ShowHidden, _transferService, 300, progress, ct)
                    .ConfigureAwait(false);

                if (ct.IsCancellationRequested) return;
                Dispatch(() =>
                {
                    if (ct.IsCancellationRequested) return;
                    PopulateEntries(finalResults, finalResults);
                    IsDeepSearching = false;
                    DeepSearchStatusText = $"Deep search found {finalResults.Count} match{(finalResults.Count == 1 ? "" : "es")}";
                });
            }
            catch (OperationCanceledException)
            {
                // Superseded by newer search
            }
            catch (Exception ex)
            {
                var ui = Application.Current?.Dispatcher;
                if (ui is not null)
                {
                    _ = ui.BeginInvoke(() =>
                    {
                        IsDeepSearching = false;
                        DeepSearchStatusText = $"Deep search failed: {ex.Message}";
                    });
                }
            }
        }, ct);
    }

    public async Task RefreshAsync()
    {
        if (CurrentLocation is not null)
        {
            await NavigateToAsync(CurrentLocation, recordHistory: false);
        }
    }

    public async Task GoBackAsync()
    {
        if (_backStack.Count == 0 || CurrentLocation is null) return;
        var prev = _backStack[^1];
        _backStack.RemoveAt(_backStack.Count - 1);
        _forwardStack.Add(CurrentLocation);
        await NavigateToAsync(prev, recordHistory: false);
    }

    public async Task GoForwardAsync()
    {
        if (_forwardStack.Count == 0 || CurrentLocation is null) return;
        var next = _forwardStack[^1];
        _forwardStack.RemoveAt(_forwardStack.Count - 1);
        _backStack.Add(CurrentLocation);
        await NavigateToAsync(next, recordHistory: false);
    }

    public async Task GoUpAsync()
    {
        if (Breadcrumbs.Count >= 2)
        {
            await NavigateToAsync(Breadcrumbs[^2].Location);
        }
    }

    public Task OpenQuickFolderAsync(QuickFolderItem item) =>
        NavigateToAsync(RemoteLocation.Local(EndpointPlatform.WindowsPC, item.Path));

    private void ApplyFilter()
    {
        if (IsDeepSearch && !string.IsNullOrWhiteSpace(SearchQuery))
        {
            return;
        }

        var q = SearchQuery.Trim();
        IEnumerable<BrowserEntry> searchFiltered = string.IsNullOrWhiteSpace(q)
            ? _rawEntries
            : _rawEntries.Where(e => e.Name.Contains(q, StringComparison.OrdinalIgnoreCase));

        PopulateEntries(searchFiltered.ToList(), searchFiltered);
    }

    private void PopulateEntries(IReadOnlyList<BrowserEntry> sourceForCategory, IEnumerable<BrowserEntry> filterBase)
    {
        VisibleEntries.Clear();
        var viewModels = new List<BrowserEntryViewModel>();
        foreach (var entry in sourceForCategory.Where(e => BrowserEntryViewModel.MatchesCategory(e, ActiveCategory)))
        {
            var vm = new BrowserEntryViewModel(entry);
            VisibleEntries.Add(vm);
            viewModels.Add(vm);
        }

        RebuildCategoryChips(filterBase);
        SelectedEntries = [];
        OnPropertyChanged(nameof(SelectionSummary));
        OnPropertyChanged(nameof(SelectionBarText));
        OnPropertyChanged(nameof(HasSelection));
        OnPropertyChanged(nameof(IsSingleSelection));
        OnPropertyChanged(nameof(CanRevealInContainingFolder));
        OnPropertyChanged(nameof(HasFiltersActive));
        OnPropertyChanged(nameof(EmptyStateText));
        OnPropertyChanged(nameof(IsEmpty));
        SelectionChanged?.Invoke(this);

        LoadThumbnailsAsync(viewModels);
    }

    private void LoadThumbnailsAsync(IReadOnlyList<BrowserEntryViewModel> entries)
    {
        _thumbCts?.Cancel();
        _thumbCts = new CancellationTokenSource();
        var ct = _thumbCts.Token;

        var remoteCandidates = entries
            .Where(vm => !vm.Entry.Location.IsLocal && ThumbnailService.SupportsThumbnail(vm.Name, vm.IsDirectory))
            .Take(80)
            .ToList();

        if (remoteCandidates.Count == 0) return;

        var ui = Application.Current?.Dispatcher;
        _ = Task.Run(async () =>
        {
            foreach (var vm in remoteCandidates)
            {
                if (ct.IsCancellationRequested) break;
                try
                {
                    var jpeg = await _thumbnailService
                        .GetThumbnailJpegAsync(vm.Entry, _transferService, 140, ct)
                        .ConfigureAwait(false);
                    if (jpeg is { Length: > 0 } && !ct.IsCancellationRequested)
                    {
                        if (ui is not null) _ = ui.BeginInvoke(() => vm.SetThumbnailBytes(jpeg));
                        else vm.SetThumbnailBytes(jpeg);
                    }
                }
                catch
                {
                    // Skip unrenderable thumbnails gracefully
                }
            }
        }, ct);
    }

    private void RebuildCategoryChips(IEnumerable<BrowserEntry>? searchBase = null)
    {
        var items = (searchBase ?? _rawEntries).ToList();
        CategoryChips.Clear();

        (EntryCategory cat, string title, string glyph)[] defs =
        [
            (EntryCategory.All, "All", "\uE8A9"),
            (EntryCategory.Folders, "Folders", "\uE8B7"),
            (EntryCategory.Images, "Images", "\uEB9F"),
            (EntryCategory.Videos, "Videos", "\uE8B2"),
            (EntryCategory.Audio, "Audio", "\uE8D6"),
            (EntryCategory.Documents, "Docs", "\uE8A5"),
            (EntryCategory.Archives, "Archives", "\uE7B8")
        ];

        foreach (var (cat, title, glyph) in defs)
        {
            int count = cat == EntryCategory.All
                ? items.Count
                : items.Count(e => BrowserEntryViewModel.MatchesCategory(e, cat));
            if (cat != EntryCategory.All && count == 0 && ActiveCategory != cat)
            {
                continue;
            }
            CategoryChips.Add(new CategoryChipViewModel
            {
                Category = cat,
                Title = title,
                IconGlyph = glyph,
                Count = count,
                IsSelected = ActiveCategory == cat
            });
        }
    }

    private void RebuildBreadcrumbs()
    {
        Breadcrumbs.Clear();
        if (CurrentLocation is null || SelectedEndpoint is null) return;

        var loc = CurrentLocation;
        var root = SelectedEndpoint.RootLocation;

        if (loc.IsLocal)
        {
            var full = Path.GetFullPath(loc.Path);
            var rootFull = Path.GetFullPath(root.Path);
            var rootClean = rootFull.TrimEnd('\\');
            var driveRoot = Path.GetPathRoot(full) ?? rootFull;

            if (full.StartsWith(rootFull, StringComparison.OrdinalIgnoreCase))
            {
                Breadcrumbs.Add(new BreadcrumbSegment(SelectedEndpoint.Name, root));
                var rel = full[rootClean.Length..].TrimStart('\\');
                var running = rootFull;
                foreach (var seg in rel.Split('\\', StringSplitOptions.RemoveEmptyEntries))
                {
                    running = Path.Combine(running, seg);
                    Breadcrumbs.Add(new BreadcrumbSegment(seg, RemoteLocation.Local(loc.Platform, running)));
                }
            }
            else
            {
                Breadcrumbs.Add(new BreadcrumbSegment(driveRoot.TrimEnd('\\'), RemoteLocation.Local(loc.Platform, driveRoot)));
                var rel = full[driveRoot.Length..].TrimStart('\\');
                var running = driveRoot;
                foreach (var seg in rel.Split('\\', StringSplitOptions.RemoveEmptyEntries))
                {
                    running = Path.Combine(running, seg);
                    Breadcrumbs.Add(new BreadcrumbSegment(seg, RemoteLocation.Local(loc.Platform, running)));
                }
            }
        }
        else if (loc.Path.StartsWith('\\'))
        {
            Breadcrumbs.Add(new BreadcrumbSegment(SelectedEndpoint.Name, root));
            var rootSegs = root.Path.Trim('\\').Split('\\', StringSplitOptions.RemoveEmptyEntries);
            var segs = loc.Path.Trim('\\').Split('\\', StringSplitOptions.RemoveEmptyEntries);
            var running = @"\";
            for (int i = 0; i < segs.Length; i++)
            {
                running = running == @"\" ? $@"\{segs[i]}" : $@"{running}\{segs[i]}";
                if (i >= rootSegs.Length)
                {
                    Breadcrumbs.Add(new BreadcrumbSegment(segs[i], loc with { Path = running }));
                }
            }
        }
        else
        {
            Breadcrumbs.Add(new BreadcrumbSegment(SelectedEndpoint.Name, root));
            var rootNorm = root.Path.TrimEnd('/');
            var norm = loc.Path.TrimEnd('/');
            if (norm.Length > rootNorm.Length && norm.StartsWith(rootNorm, StringComparison.Ordinal))
            {
                var rel = norm[rootNorm.Length..].TrimStart('/');
                var running = rootNorm == "" ? "/" : rootNorm;
                foreach (var seg in rel.Split('/', StringSplitOptions.RemoveEmptyEntries))
                {
                    running = running == "/" ? $"/{seg}" : $"{running}/{seg}";
                    Breadcrumbs.Add(new BreadcrumbSegment(seg, loc with { Path = running }));
                }
            }
        }
    }

    private static bool IsAtRoot(RemoteLocation current, RemoteLocation root) =>
        string.Equals(current.Path.TrimEnd('\\', '/'), root.Path.TrimEnd('\\', '/'), StringComparison.OrdinalIgnoreCase);
}

public sealed class MainViewModel : ObservableObject
{
    private readonly DeviceManager _deviceManager = new();
    private readonly UnifiedTransferService _transferService;
    private readonly ChecksumService _checksumService = new();
    private readonly ThumbnailService _thumbnailService = new();
    private readonly DeepSearchService _deepSearchService = new();
    private readonly FolderSyncService _folderSyncService;
    private CancellationTokenSource? _toastCts;

    public WiFiLANServer WifiServer => _deviceManager.WifiServer;
    public WiFiLANClient WifiClient => _deviceManager.WifiClient;
    public WiFiDiscoveryService WifiDiscovery => _deviceManager.WifiDiscovery;
    public ChecksumService ChecksumService => _checksumService;
    public ThumbnailService ThumbnailService => _thumbnailService;
    public DeepSearchService DeepSearchService => _deepSearchService;
    public FolderSyncService FolderSyncService => _folderSyncService;

    public PaneViewModel LeftPane { get; }
    public PaneViewModel RightPane { get; }
    public ObservableCollection<TransferJobViewModel> Jobs { get; } = [];
    public ObservableCollection<DeviceChipViewModel> DeviceChips { get; } = [];

    public static IReadOnlyList<ConflictPolicyOption> ConflictPolicies { get; } =
    [
        new(ConflictPolicy.AskEachTime, "Conflicts: Ask Each Time"),
        new(ConflictPolicy.KeepBoth, "Conflicts: Keep Both"),
        new(ConflictPolicy.ReplaceExisting, "Conflicts: Replace"),
        new(ConflictPolicy.SkipExisting, "Conflicts: Skip Existing")
    ];

    private ConflictPolicyOption _selectedConflictPolicy = ConflictPolicies[0];
    public ConflictPolicyOption SelectedConflictPolicy
    {
        get => _selectedConflictPolicy;
        set => SetProperty(ref _selectedConflictPolicy, value);
    }

    private bool _showHiddenFiles;
    public bool ShowHiddenFiles
    {
        get => _showHiddenFiles;
        set
        {
            if (SetProperty(ref _showHiddenFiles, value))
            {
                LeftPane.ShowHidden = value;
                RightPane.ShowHidden = value;
            }
        }
    }

    private bool _showInspector;
    public bool ShowInspector
    {
        get => _showInspector;
        set
        {
            if (SetProperty(ref _showInspector, value))
            {
                RefreshInspectorProperties();
            }
        }
    }

    private bool _isScanning;
    public bool IsScanning
    {
        get => _isScanning;
        set => SetProperty(ref _isScanning, value);
    }

    private int _connectedDeviceCount;
    public int ConnectedDeviceCount
    {
        get => _connectedDeviceCount;
        set
        {
            if (SetProperty(ref _connectedDeviceCount, value))
            {
                OnPropertyChanged(nameof(ConnectedSummary));
            }
        }
    }

    private bool _isTransfersExpanded = true;
    public bool IsTransfersExpanded
    {
        get => _isTransfersExpanded;
        set => SetProperty(ref _isTransfersExpanded, value);
    }

    private bool _hasToast;
    public bool HasToast
    {
        get => _hasToast;
        set => SetProperty(ref _hasToast, value);
    }

    private string _toastTitle = "";
    public string ToastTitle
    {
        get => _toastTitle;
        set => SetProperty(ref _toastTitle, value);
    }

    private string _toastSubtitle = "";
    public string ToastSubtitle
    {
        get => _toastSubtitle;
        set => SetProperty(ref _toastSubtitle, value);
    }

    private string _toastIconGlyph = "\uE73E";
    public string ToastIconGlyph
    {
        get => _toastIconGlyph;
        set => SetProperty(ref _toastIconGlyph, value);
    }

    private string _toastAccentColor = "#10B981";
    public string ToastAccentColor
    {
        get => _toastAccentColor;
        set => SetProperty(ref _toastAccentColor, value);
    }

    private PaneViewModel _activePane;
    public PaneViewModel ActivePane => _activePane;
    public PaneViewModel InactivePane => ReferenceEquals(_activePane, LeftPane) ? RightPane : LeftPane;

    // Inspector computed properties
    public string InspectorPaneLabel => ReferenceEquals(ActivePane, LeftPane) ? "Left Pane" : "Right Pane";
    public string InspectorPaneColor => ReferenceEquals(ActivePane, LeftPane) ? "#3B82F6" : "#14B8A6";
    public bool IsInspectorEmpty => ActivePane.SelectedEntries.Count == 0;
    public bool IsInspectorSingle => ActivePane.SelectedEntries.Count == 1;
    public bool IsInspectorMulti => ActivePane.SelectedEntries.Count > 1;
    public bool HasInspectorPreview => InspectorPreviewImage is not null;
    public bool HasInspectorLocalItem => ActivePane.SelectedEntries.Any(e => e.Location.IsLocal);
    public bool CanInspectorCopy => ActivePane.SelectedEntries.Count > 0 && InactivePane.SelectedEndpoint is { RequiresAttention: false, IsReadOnly: false };
    public bool CanInspectorMove => CanInspectorCopy && ActivePane.SelectedEndpoint?.IsReadOnly != true;
    public bool CanInspectorModify => ActivePane.CanModifyFilesystem && ActivePane.SelectedEntries.Count > 0;

    public string InspectorTitle => ActivePane.SelectedEntries.Count switch
    {
        0 => ActivePane.SelectedEndpoint?.Name ?? "No Device",
        1 => ActivePane.SelectedEntries[0].Name,
        var n => $"{n} items selected"
    };

    public string InspectorSubtitle => ActivePane.SelectedEntries.Count switch
    {
        0 => ActivePane.SelectedEndpoint?.Subtitle ?? "Select a file or folder to inspect",
        1 => ActivePane.SelectedEntries[0].KindDescription,
        _ => $"{ActivePane.SelectedEntries.Count(e => !e.IsDirectory)} files, {ActivePane.SelectedEntries.Count(e => e.IsDirectory)} folders"
    };

    public string InspectorSizeText => ActivePane.SelectedEntries.Count switch
    {
        0 => ActivePane.SelectedEndpoint is { TotalBytes: > 0 } ep
            ? $"{FormattingHelpers.FormatByteCount(ep.AvailableBytes)} free / {FormattingHelpers.FormatByteCount(ep.TotalBytes)}"
            : "--",
        1 => ActivePane.SelectedEntries[0].IsDirectory ? "Folder" : FormattingHelpers.FormatByteCount(ActivePane.SelectedEntries[0].Size),
        _ => FormattingHelpers.FormatByteCount(ActivePane.SelectedEntries.Where(e => !e.IsDirectory).Sum(e => e.Size))
    };

    public string InspectorModifiedText => ActivePane.SelectedEntries.Count == 1 && ActivePane.SelectedEntries[0].ModifiedDate != DateTime.MinValue
        ? ActivePane.SelectedEntries[0].ModifiedDate.ToString("yyyy-MM-dd HH:mm:ss")
        : "--";

    public string InspectorPathText => ActivePane.SelectedEntries.Count switch
    {
        0 => ActivePane.CurrentLocation?.Path ?? "--",
        1 => ActivePane.SelectedEntries[0].Location.Path,
        _ => ActivePane.CurrentLocation?.Path ?? "--"
    };

    public string InspectorIconGlyph => ActivePane.SelectedEntries.Count == 1
        ? new BrowserEntryViewModel(ActivePane.SelectedEntries[0]).IconGlyph
        : "\uE8B7";

    public bool HasSingleInspectorFile => ActivePane.SelectedEntries.Count == 1 && !ActivePane.SelectedEntries[0].IsDirectory;
    public PreviewCacheService PreviewCache => _previewCache;

    public bool PreviewIsLoading
    {
        get => _previewIsLoading;
        private set
        {
            if (SetProperty(ref _previewIsLoading, value))
            {
                RelayCommand.RaiseCanExecuteChanged();
                RaisePreviewPropertyChanges();
            }
        }
    }

    public double PreviewProgressPercent
    {
        get => _previewProgressPercent;
        private set => SetProperty(ref _previewProgressPercent, value);
    }

    public bool PreviewIsIndeterminate
    {
        get => _previewIsIndeterminate;
        private set => SetProperty(ref _previewIsIndeterminate, value);
    }

    public string PreviewStatusText
    {
        get => _previewStatusText;
        private set => SetProperty(ref _previewStatusText, value);
    }

    public string? PreviewErrorMessage
    {
        get => _previewErrorMessage;
        private set
        {
            if (SetProperty(ref _previewErrorMessage, value))
            {
                OnPropertyChanged(nameof(HasPreviewError));
                OnPropertyChanged(nameof(NeedsManualPreviewFetch));
                OnPropertyChanged(nameof(ShowInspectorDefaultGlyph));
            }
        }
    }

    public bool HasPreviewError => !PreviewIsLoading && !string.IsNullOrEmpty(_previewErrorMessage);

    public ImageSource? InspectorPreviewImage
    {
        get
        {
            if (!HasSingleInspectorFile || PreviewIsLoading) return null;
            var entry = ActivePane.SelectedEntries[0];
            if (!BrowserEntryViewModel.MatchesCategory(entry, EntryCategory.Images)) return null;
            var path = GetCurrentPreviewPath();
            if (string.IsNullOrEmpty(path)) return null;
            if (string.Equals(_cachedBitmapPath, path, StringComparison.OrdinalIgnoreCase) && _cachedBitmap is not null)
            {
                return _cachedBitmap;
            }
            _cachedBitmapPath = path;
            _cachedBitmap = PreviewContentHelper.LoadBitmapOnLoad(path, 420, out _, out _);
            return _cachedBitmap;
        }
    }

    public string? InspectorTextPreview => PreviewIsLoading ? null : _inspectorTextPreview;
    public bool HasInspectorTextPreview => !PreviewIsLoading && InspectorPreviewImage is null && !string.IsNullOrEmpty(_inspectorTextPreview);
    public string PreviewReadyBadgeText => _previewReadyBadgeText;
    public bool HasPreviewReadyBadge => !PreviewIsLoading && InspectorPreviewImage is null && !HasInspectorTextPreview && !string.IsNullOrEmpty(_previewReadyBadgeText);
    public bool NeedsManualPreviewFetch => HasSingleInspectorFile && !PreviewIsLoading && GetCurrentPreviewPath() is null && string.IsNullOrEmpty(_previewErrorMessage);
    public string PreviewFetchPromptText => HasSingleInspectorFile
        ? $"Preview Content ({FormattingHelpers.FormatByteCount(ActivePane.SelectedEntries[0].Size)})"
        : "Download & Preview";
    public bool ShowInspectorDefaultGlyph => !PreviewIsLoading && InspectorPreviewImage is null && !HasInspectorTextPreview && !NeedsManualPreviewFetch && !HasPreviewError;

    public const long AutoPreviewMaxBytes = 25L * 1024 * 1024;
    private readonly PreviewCacheService _previewCache;
    private TransferControl? _previewControl;
    private CancellationTokenSource? _previewCts;
    private string? _previewEntryId;
    private string? _previewResolvedPath;
    private bool _previewIsLoading;
    private bool _previewIsIndeterminate;
    private double _previewProgressPercent;
    private string _previewStatusText = "";
    private string? _previewErrorMessage;
    private string? _inspectorTextPreview;
    private string _previewReadyBadgeText = "";
    private string? _cachedBitmapPath;
    private ImageSource? _cachedBitmap;

    public event Action<PaneViewModel, BrowserEntry, bool>? OpenQuickReviewRequested;
    public event Action? OpenWiFiPairingRequested;
    public event Action? OpenFolderSyncRequested;

    private bool _verifySha256 = true;
    public bool VerifySha256
    {
        get => _verifySha256;
        set
        {
            if (SetProperty(ref _verifySha256, value))
            {
                OnPropertyChanged(nameof(VerifySha256StatusText));
            }
        }
    }

    public string VerifySha256StatusText => VerifySha256 ? "SHA-256 On" : "SHA-256 Off";
    public bool WifiSharingActive => _deviceManager.WifiServer.IsRunning;
    public string? WifiShareFolderPath => _deviceManager.WifiServer.SharedRootPath;

    private string? _inspectorSha256;
    public string? InspectorSha256
    {
        get => _inspectorSha256;
        private set
        {
            if (SetProperty(ref _inspectorSha256, value))
            {
                OnPropertyChanged(nameof(HasInspectorSha256));
            }
        }
    }

    private bool _isComputingInspectorSha256;
    public bool IsComputingInspectorSha256
    {
        get => _isComputingInspectorSha256;
        private set => SetProperty(ref _isComputingInspectorSha256, value);
    }

    private string? _inspectorSha256Error;
    public string? InspectorSha256Error
    {
        get => _inspectorSha256Error;
        private set
        {
            if (SetProperty(ref _inspectorSha256Error, value))
            {
                OnPropertyChanged(nameof(HasInspectorSha256Error));
            }
        }
    }

    public bool HasInspectorSha256 => !string.IsNullOrEmpty(InspectorSha256);
    public bool HasInspectorSha256Error => !string.IsNullOrEmpty(InspectorSha256Error);

    public string ConnectedSummary => ConnectedDeviceCount switch
    {
        0 => "No external devices connected",
        1 => "1 connected endpoint",
        _ => $"{ConnectedDeviceCount} connected endpoints"
    };

    public Func<ConflictPrompt, Task<ConflictDecision>>? ConflictPromptHandler { get; set; }
    public Func<string, string, string, string?>? InputPromptHandler { get; set; }
    public Func<string, string, bool>? ConfirmPromptHandler { get; set; }
    public Func<string?>? FolderPickerHandler { get; set; }
    public Action<string, string>? AlertHandler { get; set; }

    public ICommand RescanCommand { get; }
    public ICommand SwapPanesCommand { get; }
    public ICommand ToggleInspectorCommand { get; }
    public ICommand DismissToastCommand { get; }
    public ICommand CopyLeftToRightCommand { get; }
    public ICommand MoveLeftToRightCommand { get; }
    public ICommand CopyRightToLeftCommand { get; }
    public ICommand MoveRightToLeftCommand { get; }
    public ICommand ClearFinishedJobsCommand { get; }
    public ICommand PauseAllJobsCommand { get; }
    public ICommand CancelAllJobsCommand { get; }
    public ICommand PinFolderActiveCommand { get; }
    public ICommand CopyInspectorPathCommand { get; }
    public ICommand InspectorCopyCommand { get; }
    public ICommand InspectorMoveCommand { get; }
    public ICommand InspectorRenameCommand { get; }
    public ICommand InspectorDeleteCommand { get; }
    public ICommand InspectorRevealCommand { get; }
    public ICommand InspectorReviewCommand { get; }
    public ICommand InspectorOpenExternalCommand { get; }
    public ICommand FetchPreviewNowCommand { get; }
    public ICommand CancelPreviewLoadCommand { get; }
    public ICommand OpenWiFiPairingCommand { get; }
    public ICommand OpenFolderSyncCommand { get; }
    public ICommand ToggleVerifySha256Command { get; }
    public ICommand ComputeInspectorSha256Command { get; }
    public ICommand CopyInspectorSha256Command { get; }

    public MainViewModel()
    {
        _transferService = new UnifiedTransferService(
            _deviceManager.MTPService,
            _deviceManager.ADBService,
            _deviceManager.IOSService,
            _deviceManager.WifiClient);
        _folderSyncService = new FolderSyncService(_transferService, _checksumService);
        _previewCache = new PreviewCacheService(_transferService);
        LeftPane = new PaneViewModel("Left Pane", isLeftPane: true, _transferService, _thumbnailService, _deepSearchService);
        RightPane = new PaneViewModel("Right Pane", isLeftPane: false, _transferService, _thumbnailService, _deepSearchService);
        _activePane = LeftPane;
        LeftPane.IsActivePane = true;

        LeftPane.SelectionChanged += pane => { if (ReferenceEquals(pane, ActivePane)) RefreshInspectorProperties(); };
        RightPane.SelectionChanged += pane => { if (ReferenceEquals(pane, ActivePane)) RefreshInspectorProperties(); };
        LeftPane.EndpointChanged += _ => RebuildDeviceChips();
        RightPane.EndpointChanged += _ => RebuildDeviceChips();

        RescanCommand = new AsyncRelayCommand(RescanAsync);
        SwapPanesCommand = new AsyncRelayCommand(SwapPanesAsync);
        ToggleInspectorCommand = new RelayCommand(() => ShowInspector = !ShowInspector);
        DismissToastCommand = new RelayCommand(() =>
        {
            _toastCts?.Cancel();
            HasToast = false;
        });

        CopyLeftToRightCommand = new AsyncRelayCommand(() => StartPaneTransferAsync(LeftPane, RightPane, TransferMode.Copy), () => CanTransfer(LeftPane, RightPane));
        MoveLeftToRightCommand = new AsyncRelayCommand(() => StartPaneTransferAsync(LeftPane, RightPane, TransferMode.Move), () => CanTransfer(LeftPane, RightPane, move: true));
        CopyRightToLeftCommand = new AsyncRelayCommand(() => StartPaneTransferAsync(RightPane, LeftPane, TransferMode.Copy), () => CanTransfer(RightPane, LeftPane));
        MoveRightToLeftCommand = new AsyncRelayCommand(() => StartPaneTransferAsync(RightPane, LeftPane, TransferMode.Move), () => CanTransfer(RightPane, LeftPane, move: true));
        ClearFinishedJobsCommand = new RelayCommand(ClearFinishedJobs, () => Jobs.Any(j => !j.IsActive));
        PauseAllJobsCommand = new RelayCommand(PauseAllJobs, () => Jobs.Any(j => j.CanPause));
        CancelAllJobsCommand = new RelayCommand(CancelAllJobs, () => Jobs.Any(j => j.CanCancel));
        PinFolderActiveCommand = new AsyncRelayCommand(() => AddCustomFolderAsync(ActivePane));

        CopyInspectorPathCommand = new RelayCommand(CopyActivePathToClipboard, () => ActivePane.SelectedEntries.Count <= 1);
        InspectorCopyCommand = new AsyncRelayCommand(() => StartPaneTransferAsync(ActivePane, InactivePane, TransferMode.Copy), () => CanInspectorCopy);
        InspectorMoveCommand = new AsyncRelayCommand(() => StartPaneTransferAsync(ActivePane, InactivePane, TransferMode.Move), () => CanInspectorMove);
        InspectorRenameCommand = new AsyncRelayCommand(() => RenameSelectedAsync(ActivePane), () => CanInspectorModify && ActivePane.IsSingleSelection);
        InspectorDeleteCommand = new AsyncRelayCommand(() => DeleteSelectedAsync(ActivePane), () => CanInspectorModify);
        InspectorRevealCommand = new RelayCommand(RevealActiveSelectionInExplorer, () => HasInspectorLocalItem);
        InspectorReviewCommand = new RelayCommand(OpenActiveQuickReview, () => HasSingleInspectorFile);
        InspectorOpenExternalCommand = new AsyncRelayCommand(OpenActiveInDefaultAppAsync, () => HasSingleInspectorFile);
        FetchPreviewNowCommand = new RelayCommand(() => FetchActiveInspectorPreview(forceDownload: true), () => HasSingleInspectorFile && !PreviewIsLoading);
        CancelPreviewLoadCommand = new RelayCommand(CancelActivePreviewLoad, () => PreviewIsLoading);
        OpenWiFiPairingCommand = new RelayCommand(() => OpenWiFiPairingRequested?.Invoke());
        OpenFolderSyncCommand = new RelayCommand(() => OpenFolderSyncRequested?.Invoke());
        ToggleVerifySha256Command = new RelayCommand(() => VerifySha256 = !VerifySha256);
        ComputeInspectorSha256Command = new AsyncRelayCommand(ComputeInspectorSha256Async, () => HasSingleInspectorFile && !IsComputingInspectorSha256);
        CopyInspectorSha256Command = new RelayCommand(() =>
        {
            if (!string.IsNullOrEmpty(InspectorSha256))
            {
                Clipboard.SetText(InspectorSha256);
                ShowToast("SHA-256 Copied", InspectorSha256[..Math.Min(16, InspectorSha256.Length)] + "...");
            }
        });
        _deviceManager.WifiServer.StateChanged += () => OnPropertyChanged(nameof(WifiSharingActive));
    }

    public void SetActivePane(PaneViewModel pane)
    {
        if (ReferenceEquals(_activePane, pane)) return;
        _activePane.IsActivePane = false;
        _activePane = pane;
        _activePane.IsActivePane = true;
        OnPropertyChanged(nameof(ActivePane));
        OnPropertyChanged(nameof(InactivePane));
        RefreshInspectorProperties();
        RelayCommand.RaiseCanExecuteChanged();
    }

    public void ShowToast(string title, string subtitle = "", string iconGlyph = "\uE73E", string accentColor = "#10B981")
    {
        _toastCts?.Cancel();
        _toastCts = new CancellationTokenSource();
        var ct = _toastCts.Token;

        ToastTitle = title;
        ToastSubtitle = subtitle;
        ToastIconGlyph = iconGlyph;
        ToastAccentColor = accentColor;
        HasToast = true;

        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(3200, ct);
                if (!ct.IsCancellationRequested)
                {
                    Application.Current?.Dispatcher.Invoke(() => HasToast = false);
                }
            }
            catch (OperationCanceledException)
            {
                // Replaced by newer toast
            }
        });
    }

    private void RefreshInspectorProperties()
    {
        OnPropertyChanged(nameof(InspectorPaneLabel));
        OnPropertyChanged(nameof(InspectorPaneColor));
        OnPropertyChanged(nameof(IsInspectorEmpty));
        OnPropertyChanged(nameof(IsInspectorSingle));
        OnPropertyChanged(nameof(IsInspectorMulti));
        OnPropertyChanged(nameof(HasSingleInspectorFile));
        OnPropertyChanged(nameof(InspectorTitle));
        OnPropertyChanged(nameof(InspectorSubtitle));
        OnPropertyChanged(nameof(InspectorSizeText));
        OnPropertyChanged(nameof(InspectorModifiedText));
        OnPropertyChanged(nameof(InspectorPathText));
        OnPropertyChanged(nameof(InspectorIconGlyph));
        OnPropertyChanged(nameof(HasInspectorLocalItem));
        OnPropertyChanged(nameof(CanInspectorCopy));
        OnPropertyChanged(nameof(CanInspectorMove));
        OnPropertyChanged(nameof(CanInspectorModify));
        InspectorSha256 = null;
        InspectorSha256Error = null;
        IsComputingInspectorSha256 = false;
        SyncInspectorPreview();
    }

    private void RebuildDeviceChips()
    {
        DeviceChips.Clear();
        foreach (var ep in LeftPane.Endpoints)
        {
            var (glyph, color) = ep.Platform switch
            {
                EndpointPlatform.WindowsPC => ("\uE7F4", "#3B82F6"),
                EndpointPlatform.Pendrive => ("\uE88E", "#F59E0B"),
                EndpointPlatform.AndroidMTP or EndpointPlatform.AndroidADB => ("\uE8EA", "#10B981"),
                EndpointPlatform.IOSMedia => ("\uE8EA", "#8B5CF6"),
                EndpointPlatform.IOSApp => ("\uE74C", "#A855F7"),
                EndpointPlatform.WiFiLAN => ("\uE701", "#A855F7"),
                _ => ("\uE8B7", "#60A5FA")
            };

            DeviceChips.Add(new DeviceChipViewModel
            {
                Endpoint = ep,
                IconGlyph = glyph,
                AccentColor = color,
                IsLeft = LeftPane.SelectedEndpoint?.Id == ep.Id,
                IsRight = RightPane.SelectedEndpoint?.Id == ep.Id
            });
        }
    }

    public async Task InitializeAsync()
    {
        _deviceManager.StartWifiServices();
        await RescanAsync();
    }

    public async Task ComputeInspectorSha256Async()
    {
        if (ActivePane.SelectedEntries.Count != 1 || ActivePane.SelectedEntries[0].IsDirectory) return;
        var entry = ActivePane.SelectedEntries[0];
        IsComputingInspectorSha256 = true;
        InspectorSha256Error = null;
        InspectorSha256 = null;
        RelayCommand.RaiseCanExecuteChanged();
        try
        {
            InspectorSha256 = await _checksumService.ComputeSha256Async(_transferService, entry.Location);
        }
        catch (Exception ex)
        {
            InspectorSha256Error = ex.Message;
        }
        finally
        {
            IsComputingInspectorSha256 = false;
            RelayCommand.RaiseCanExecuteChanged();
        }
    }

    public void StartWiFiSharing(string folderPath, int preferredPort = 47592)
    {
        _deviceManager.WifiServer.Start(folderPath, preferredPort);
        _deviceManager.StartWifiServices();
        OnPropertyChanged(nameof(WifiSharingActive));
        OnPropertyChanged(nameof(WifiShareFolderPath));
        ShowToast("Wi-Fi Sharing Active", $"Port {_deviceManager.WifiServer.Port} • PIN {_deviceManager.WifiServer.AuthToken}", "\uE701", "#A855F7");
    }

    public void StopWiFiSharing()
    {
        _deviceManager.WifiServer.Stop();
        _deviceManager.StartWifiServices();
        OnPropertyChanged(nameof(WifiSharingActive));
        ShowToast("Wi-Fi Sharing Stopped", "", "\uE701", "#6B7280");
    }

    public string RotateWiFiToken()
    {
        var token = _deviceManager.WifiServer.RegenerateToken();
        ShowToast("PIN Rotated", $"New PIN: {token}", "\uE72E", "#F59E0B");
        return token;
    }

    public async Task<PairedLANPeer> ConnectWiFiPeerAsync(string rawUrlOrAddress, string? manualToken = null)
    {
        if (!LANPairingHelper.TryParsePairingInput(rawUrlOrAddress, manualToken, out var baseUrl, out var token))
        {
            throw new ArgumentException("Enter a valid URL (e.g. http://192.168.1.42:47592) or pairing link.");
        }

        var info = await _deviceManager.WifiClient.FetchInfoAsync(baseUrl, token);
        var paired = new PairedLANPeer(info.PeerId, info.Name, baseUrl, token, info.Platform, DateTime.UtcNow);
        _deviceManager.WifiDiscovery.SavePairedPeer(paired);
        await RescanAsync();

        var createdEndpoint = RightPane.Endpoints.FirstOrDefault(e => e.Id == $"wifi::{paired.Id}");
        if (createdEndpoint is not null)
        {
            await AssignEndpointToPaneAsync(createdEndpoint, RightPane);
        }

        ShowToast("Wi-Fi Peer Connected", $"{paired.Name} ({paired.BaseUrl})", "\uE701", "#A855F7");
        return paired;
    }

    public async Task RemovePairedWiFiPeerAsync(string peerId)
    {
        _deviceManager.WifiDiscovery.RemovePairedPeer(peerId);
        await RescanAsync();
    }

    public async Task ConnectSavedPeerToActivePaneAsync(PairedLANPeer peer)
    {
        await RescanAsync();
        var endpoint = ActivePane.Endpoints.FirstOrDefault(e => e.Id == $"wifi::{peer.Id}");
        if (endpoint is not null)
        {
            await AssignEndpointToPaneAsync(endpoint, ActivePane);
        }
    }

    public async Task EnqueueFolderSyncAsync(
        SyncPlan plan,
        PaneViewModel leftPane,
        PaneViewModel rightPane,
        bool verifySha256)
    {
        if (leftPane.SelectedEndpoint is not { } leftEp || rightPane.SelectedEndpoint is not { } rightEp)
        {
            return;
        }

        var job = new TransferJobViewModel(
            $"Sync ({plan.Mode})",
            $"{leftEp.Name} ⇄ {rightEp.Name}")
        {
            IsSyncMode = true,
            VerifySha256 = verifySha256,
            State = TransferState.Preparing
        };

        Jobs.Insert(0, job);
        IsTransfersExpanded = true;
        RelayCommand.RaiseCanExecuteChanged();

        var uiDispatcher = Application.Current?.Dispatcher;
        try
        {
            var report = await _folderSyncService.ExecuteSyncAsync(
                plan,
                leftEp,
                rightEp,
                job.Control,
                verifySha256,
                snap =>
                {
                    if (uiDispatcher is not null)
                    {
                        _ = uiDispatcher.BeginInvoke(() => job.UpdateProgress(snap));
                    }
                    else
                    {
                        job.UpdateProgress(snap);
                    }
                });

            job.ProgressPercent = 100;
            job.FilesVerified = report.VerifiedCount;
            job.State = TransferState.Completed;
            job.CurrentFileName = $"Copied {report.CopiedCount}, deleted {report.DeletedCount}, skipped {report.SkippedCount}";

            ShowToast(
                "Folder Sync Complete",
                $"{report.CopiedCount} copied • {report.SkippedCount} skipped identical",
                "\uE895",
                "#10B981");
        }
        catch (OperationCanceledException)
        {
            job.State = TransferState.Cancelled;
            job.CurrentFileName = "Sync cancelled";
        }
        catch (Exception ex)
        {
            job.State = TransferState.Failed;
            job.ErrorMessage = ex.Message;
            ShowToast("Sync Failed", ex.Message, "\uEA39", "#EF4444");
        }
        finally
        {
            RelayCommand.RaiseCanExecuteChanged();
            await leftPane.RefreshAsync();
            await rightPane.RefreshAsync();
            RefreshInspectorProperties();
        }
    }

    public async Task AssignEndpointToPaneAsync(StorageEndpoint endpoint, PaneViewModel pane)
    {
        SetActivePane(pane);
        var list = LeftPane.Endpoints.ToList();
        await pane.SetAvailableEndpointsAsync(list, endpoint.Id);
        RebuildDeviceChips();
        RefreshInspectorProperties();
    }

    public async Task RescanAsync()
    {
        if (IsScanning) return;
        IsScanning = true;
        try
        {
            var endpoints = await _deviceManager.DiscoverAllEndpointsAsync();
            ConnectedDeviceCount = endpoints.Count(e => e.Platform != EndpointPlatform.WindowsPC);

            var nonPc = endpoints.FirstOrDefault(e => e.Platform != EndpointPlatform.WindowsPC);
            await LeftPane.SetAvailableEndpointsAsync(endpoints, LeftPane.SelectedEndpoint?.Id ?? "win::local");
            await RightPane.SetAvailableEndpointsAsync(endpoints, RightPane.SelectedEndpoint?.Id ?? nonPc?.Id ?? "win::local");
            RebuildDeviceChips();
            RefreshInspectorProperties();
        }
        finally
        {
            IsScanning = false;
            RelayCommand.RaiseCanExecuteChanged();
        }
    }

    public async Task SwapPanesAsync()
    {
        var leftId = LeftPane.SelectedEndpoint?.Id;
        var rightId = RightPane.SelectedEndpoint?.Id;
        var endpoints = LeftPane.Endpoints.ToList();
        await LeftPane.SetAvailableEndpointsAsync(endpoints, rightId);
        await RightPane.SetAvailableEndpointsAsync(endpoints, leftId);
        RebuildDeviceChips();
        ShowToast("Panes Swapped", iconGlyph: "\uE8AB", accentColor: "#3B82F6");
    }

    public async Task AddCustomFolderAsync(PaneViewModel pane)
    {
        SetActivePane(pane);
        var folder = FolderPickerHandler?.Invoke();
        if (string.IsNullOrWhiteSpace(folder)) return;

        _deviceManager.DriveMonitor.AddCustomFolderTarget(folder);
        var endpoints = await _deviceManager.DiscoverAllEndpointsAsync();
        ConnectedDeviceCount = endpoints.Count(e => e.Platform != EndpointPlatform.WindowsPC);

        var addedId = $"drive::custom::{folder}";
        var otherPane = ReferenceEquals(pane, LeftPane) ? RightPane : LeftPane;
        await pane.SetAvailableEndpointsAsync(endpoints, addedId);
        await otherPane.SetAvailableEndpointsAsync(endpoints, otherPane.SelectedEndpoint?.Id);
        RebuildDeviceChips();
        ShowToast("Folder Pinned", Path.GetFileName(folder), "\uE8F4", "#3B82F6");
    }

    public async Task EjectDriveAsync(PaneViewModel pane)
    {
        if (pane.SelectedEndpoint?.Drive is not { } drive) return;
        await EjectDriveModelAsync(drive);
    }

    public async Task EjectDriveModelAsync(DriveInfoModel drive)
    {
        try
        {
            await _deviceManager.DriveMonitor.EjectDriveAsync(drive);
            await RescanAsync();
            ShowToast("Safely Ejected", drive.Name, "\uE894", "#10B981");
        }
        catch (Exception ex)
        {
            AlertHandler?.Invoke("Eject Failed", ex.Message);
        }
    }

    public async Task CreateFolderAsync(PaneViewModel pane)
    {
        SetActivePane(pane);
        if (pane.CurrentLocation is not { } loc || !pane.CanModifyFilesystem) return;
        var name = InputPromptHandler?.Invoke("New Folder", "Enter folder name:", "New Folder");
        if (string.IsNullOrWhiteSpace(name)) return;

        try
        {
            await _transferService.CreateFolderAsync(loc, name);
            await pane.RefreshAsync();
            ShowToast("Folder Created", name, "\uE8F4", "#10B981");
        }
        catch (Exception ex)
        {
            AlertHandler?.Invoke("Create Folder Failed", ex.Message);
        }
    }

    public async Task RenameSelectedAsync(PaneViewModel pane)
    {
        SetActivePane(pane);
        if (pane.CurrentLocation is not { } parent || pane.SelectedEntries.Count != 1 || !pane.CanModifyFilesystem) return;
        var target = pane.SelectedEntries[0];
        var newName = InputPromptHandler?.Invoke("Rename", $"Rename '{target.Name}' to:", target.Name);
        if (string.IsNullOrWhiteSpace(newName) || newName == target.Name) return;

        try
        {
            await _transferService.RenameAsync(target, parent, newName);
            await pane.RefreshAsync();
            ShowToast("Item Renamed", newName, "\uE70F", "#10B981");
        }
        catch (Exception ex)
        {
            AlertHandler?.Invoke("Rename Failed", ex.Message);
        }
    }

    public async Task DeleteSelectedAsync(PaneViewModel pane)
    {
        SetActivePane(pane);
        if (pane.CurrentLocation is not { } parent || pane.SelectedEntries.Count == 0 || !pane.CanModifyFilesystem) return;
        var count = pane.SelectedEntries.Count;
        var label = count == 1 ? $"'{pane.SelectedEntries[0].Name}'" : $"{count} selected items";
        var msg = parent.IsLocal
            ? $"Move {label} to the Recycle Bin (or delete permanently on removable drives)?"
            : $"Permanently delete {label} from {pane.SelectedEndpoint?.Name ?? "device"}?";

        if (ConfirmPromptHandler?.Invoke("Confirm Delete", msg) != true) return;

        try
        {
            await _transferService.DeleteAsync(pane.SelectedEntries, parent, permanentIfNeeded: true);
            await pane.RefreshAsync();
            ShowToast("Deleted", label, "\uE74D", "#3B82F6");
        }
        catch (Exception ex)
        {
            AlertHandler?.Invoke("Delete Failed", ex.Message);
        }
    }

    public void OpenEntry(PaneViewModel pane, BrowserEntryViewModel entryVm)
    {
        SetActivePane(pane);
        if (entryVm.IsDirectory)
        {
            _ = pane.NavigateToAsync(entryVm.Entry.Location);
            return;
        }

        OpenQuickReviewRequested?.Invoke(pane, entryVm.Entry, true);
    }

    public void OpenActiveQuickReview()
    {
        if (ActivePane.SelectedEntries.Count != 1) return;
        var entry = ActivePane.SelectedEntries[0];
        OpenEntry(ActivePane, new BrowserEntryViewModel(entry));
    }

    public async Task OpenActiveInDefaultAppAsync()
    {
        if (ActivePane.SelectedEntries.Count != 1) return;
        await OpenEntryInDefaultAppAsync(ActivePane, ActivePane.SelectedEntries[0]);
    }

    public async Task OpenEntryInDefaultAppAsync(PaneViewModel pane, BrowserEntry entry)
    {
        SetActivePane(pane);
        if (entry.IsDirectory)
        {
            await pane.NavigateToAsync(entry.Location);
            return;
        }

        var existing = _previewCache.GetExistingReadablePath(entry);
        if (existing is not null)
        {
            try
            {
                PreviewContentHelper.OpenWithDefaultApp(existing);
            }
            catch (Exception ex)
            {
                AlertHandler?.Invoke("Open Failed", ex.Message);
            }
            return;
        }

        var epName = pane.SelectedEndpoint?.Name ?? "Connected Device";
        ShowToast($"Preparing '{entry.Name}'...", $"Caching temporary copy from {epName}", "\uE8A5", "#3B82F6");

        CancelActivePreviewLoad();
        _previewEntryId = entry.Id;
        _previewResolvedPath = null;
        _previewErrorMessage = null;
        _inspectorTextPreview = null;
        _previewReadyBadgeText = "";

        var resolved = await FetchEntryToPreviewCacheAsync(entry);
        if (resolved is not null)
        {
            try
            {
                PreviewContentHelper.OpenWithDefaultApp(resolved);
            }
            catch (Exception ex)
            {
                AlertHandler?.Invoke("Open Failed", ex.Message);
            }
        }
    }

    public void FetchActiveInspectorPreview(bool forceDownload)
    {
        if (!HasSingleInspectorFile) return;
        var entry = ActivePane.SelectedEntries[0];
        if (!forceDownload && entry.Size > AutoPreviewMaxBytes && _previewCache.GetExistingReadablePath(entry) is null)
        {
            RaisePreviewPropertyChanges();
            return;
        }

        CancelActivePreviewLoad();
        _previewEntryId = entry.Id;
        _previewResolvedPath = null;
        _previewErrorMessage = null;
        _inspectorTextPreview = null;
        _previewReadyBadgeText = "";
        _ = FetchEntryToPreviewCacheAsync(entry);
    }

    public void CancelActivePreviewLoad()
    {
        _previewControl?.Cancel();
        _previewCts?.Cancel();
        _previewControl = null;
        _previewCts = null;
        PreviewIsLoading = false;
    }

    public void ClearPreviewCache()
    {
        CancelActivePreviewLoad();
        _previewCache.ClearCache();
    }

    private string? GetCurrentPreviewPath()
    {
        if (!HasSingleInspectorFile) return null;
        var entry = ActivePane.SelectedEntries[0];
        if (_previewEntryId == entry.Id && !string.IsNullOrEmpty(_previewResolvedPath) && File.Exists(_previewResolvedPath))
        {
            return _previewResolvedPath;
        }
        return _previewCache.GetExistingReadablePath(entry);
    }

    private void RaisePreviewPropertyChanges()
    {
        OnPropertyChanged(nameof(InspectorPreviewImage));
        OnPropertyChanged(nameof(HasInspectorPreview));
        OnPropertyChanged(nameof(InspectorTextPreview));
        OnPropertyChanged(nameof(HasInspectorTextPreview));
        OnPropertyChanged(nameof(PreviewReadyBadgeText));
        OnPropertyChanged(nameof(HasPreviewReadyBadge));
        OnPropertyChanged(nameof(NeedsManualPreviewFetch));
        OnPropertyChanged(nameof(PreviewFetchPromptText));
        OnPropertyChanged(nameof(ShowInspectorDefaultGlyph));
        RelayCommand.RaiseCanExecuteChanged();
    }

    private void SyncInspectorPreview()
    {
        if (!ShowInspector || !HasSingleInspectorFile)
        {
            if (_previewIsLoading)
            {
                CancelActivePreviewLoad();
            }
            if (!HasSingleInspectorFile)
            {
                _previewEntryId = null;
                _previewResolvedPath = null;
                _previewErrorMessage = null;
                _inspectorTextPreview = null;
                _previewReadyBadgeText = "";
            }
            RaisePreviewPropertyChanges();
            return;
        }

        var entry = ActivePane.SelectedEntries[0];
        if (_previewEntryId == entry.Id && _previewIsLoading)
        {
            return;
        }

        var ready = _previewCache.GetExistingReadablePath(entry);
        if (ready is not null)
        {
            if (_previewEntryId == entry.Id && string.Equals(_previewResolvedPath, ready, StringComparison.OrdinalIgnoreCase))
            {
                RaisePreviewPropertyChanges();
                return;
            }
            CancelActivePreviewLoad();
            _previewEntryId = entry.Id;
            _previewResolvedPath = ready;
            _previewErrorMessage = null;
            _inspectorTextPreview = null;
            _previewReadyBadgeText = "";
            PopulateCompactPreviewSummary(entry, ready);
            RaisePreviewPropertyChanges();
            return;
        }

        if (_previewEntryId != entry.Id)
        {
            CancelActivePreviewLoad();
            _previewEntryId = entry.Id;
            _previewResolvedPath = null;
            _previewErrorMessage = null;
            _inspectorTextPreview = null;
            _previewReadyBadgeText = "";
        }

        if (entry.Size <= AutoPreviewMaxBytes)
        {
            _ = FetchEntryToPreviewCacheAsync(entry);
        }
        else
        {
            RaisePreviewPropertyChanges();
        }
    }

    private async Task<string?> FetchEntryToPreviewCacheAsync(BrowserEntry entry)
    {
        var control = new TransferControl();
        var cts = new CancellationTokenSource();
        _previewControl = control;
        _previewCts = cts;

        long totalBytes = Math.Max(0, entry.Size);
        PreviewIsIndeterminate = totalBytes <= 0;
        PreviewProgressPercent = 0;
        PreviewStatusText = totalBytes > 0
            ? $"Fetching preview... 0 B / {FormattingHelpers.FormatByteCount(totalBytes)}"
            : "Fetching preview from device...";
        PreviewErrorMessage = null;
        PreviewIsLoading = true;

        try
        {
            var resolved = await _previewCache.ResolvePreviewPathAsync(
                entry,
                control,
                (downloaded, total) =>
                {
                    Application.Current?.Dispatcher.BeginInvoke(() =>
                    {
                        if (_previewEntryId != entry.Id) return;
                        long denom = total > 0 ? total : totalBytes;
                        if (denom > 0)
                        {
                            PreviewIsIndeterminate = false;
                            PreviewProgressPercent = Math.Clamp(downloaded * 100.0 / denom, 0, 100);
                            PreviewStatusText = $"{FormattingHelpers.FormatByteCount(downloaded)} / {FormattingHelpers.FormatByteCount(denom)}";
                        }
                        else
                        {
                            PreviewStatusText = $"{FormattingHelpers.FormatByteCount(downloaded)} received...";
                        }
                    });
                });

            if (cts.IsCancellationRequested || _previewEntryId != entry.Id)
            {
                return resolved;
            }

            _previewResolvedPath = resolved;
            PopulateCompactPreviewSummary(entry, resolved);
            PreviewIsLoading = false;
            return resolved;
        }
        catch (OperationCanceledException)
        {
            if (_previewEntryId == entry.Id)
            {
                PreviewIsLoading = false;
            }
            return null;
        }
        catch (Exception ex)
        {
            if (_previewEntryId == entry.Id)
            {
                PreviewIsLoading = false;
                PreviewErrorMessage = ex.Message;
            }
            return null;
        }
        finally
        {
            if (ReferenceEquals(_previewControl, control))
            {
                _previewControl = null;
                _previewCts = null;
            }
        }
    }

    private void PopulateCompactPreviewSummary(BrowserEntry entry, string localPath)
    {
        var kind = PreviewContentHelper.ClassifyFile(entry.Name);
        if (kind == PreviewContentKind.Text)
        {
            _ = Task.Run(() =>
            {
                var (text, _, _) = PreviewContentHelper.ReadTextPreview(localPath, maxBytes: 16 * 1024);
                var lines = text.Split(['\r', '\n'], StringSplitOptions.None);
                var snippet = string.Join('\n', lines.Take(14));
                if (snippet.Length > 1000) snippet = snippet[..1000] + "\n...";
                Application.Current?.Dispatcher.BeginInvoke(() =>
                {
                    if (_previewEntryId != entry.Id) return;
                    _inspectorTextPreview = snippet;
                    RaisePreviewPropertyChanges();
                });
            });
        }
        else if (kind == PreviewContentKind.Archive)
        {
            _ = Task.Run(() =>
            {
                var items = PreviewContentHelper.ReadZipEntries(localPath, maxEntries: 250);
                Application.Current?.Dispatcher.BeginInvoke(() =>
                {
                    if (_previewEntryId != entry.Id) return;
                    _previewReadyBadgeText = $"ZIP Archive ({items.Count} items) • Ready";
                    RaisePreviewPropertyChanges();
                });
            });
        }
        else if (kind != PreviewContentKind.Image && !entry.Location.IsLocal)
        {
            _previewReadyBadgeText = kind switch
            {
                PreviewContentKind.Video or PreviewContentKind.Audio => "Cached • Ready to play",
                PreviewContentKind.Pdf => "Cached • Ready to open PDF",
                _ => "Cached • Ready to open"
            };
        }
    }

    public void CopyActivePathToClipboard()
    {
        var path = InspectorPathText;
        if (string.IsNullOrWhiteSpace(path) || path == "--") return;
        Clipboard.SetText(path);
        ShowToast("Path Copied", path, "\uE8C8", "#3B82F6");
    }

    public void RevealActiveSelectionInExplorer()
    {
        var firstLocal = ActivePane.SelectedEntries.FirstOrDefault(e => e.Location.IsLocal);
        if (firstLocal is null) return;
        try
        {
            Process.Start("explorer.exe", $"/select,\"{firstLocal.Location.Path}\"");
        }
        catch (Exception ex)
        {
            AlertHandler?.Invoke("Explorer Failed", ex.Message);
        }
    }

    public Task TransferBetweenPanesAsync(
        PaneViewModel source,
        PaneViewModel dest,
        IReadOnlyList<BrowserEntry> entries,
        TransferMode mode,
        RemoteLocation? destinationOverride = null)
    {
        if (source.SelectedEndpoint is not { } srcEp
            || source.CurrentLocation is not { } srcParent
            || dest.SelectedEndpoint is not { } dstEp
            || (destinationOverride ?? dest.CurrentLocation) is not { } dstDir)
        {
            return Task.CompletedTask;
        }
        return ExecuteTransferAsync(entries, srcEp, srcParent, dest, dstEp, dstDir, mode);
    }

    public async Task DropOntoEndpointAsync(
        PaneViewModel sourcePane,
        StorageEndpoint destEndpoint,
        IReadOnlyList<BrowserEntry> entries,
        TransferMode mode)
    {
        if (sourcePane.SelectedEndpoint is not { } srcEp
            || sourcePane.CurrentLocation is not { } srcParent
            || destEndpoint.IsReadOnly
            || destEndpoint.RequiresAttention)
        {
            return;
        }

        await ExecuteTransferAsync(entries, srcEp, srcParent, null, destEndpoint, destEndpoint.RootLocation, mode);
    }

    public async Task DropExternalFilesAsync(
        PaneViewModel targetPane,
        string[] localPaths,
        TransferMode mode,
        RemoteLocation? destinationOverride = null)
    {
        if (targetPane.SelectedEndpoint is not { } destEp
            || (destinationOverride ?? targetPane.CurrentLocation) is not { } destLoc
            || destEp.IsReadOnly
            || destEp.RequiresAttention)
        {
            return;
        }

        var syntheticEntries = BuildSyntheticEntries(localPaths);
        if (syntheticEntries.Count == 0) return;

        var fakePc = StorageEndpoint.WindowsHome();
        await ExecuteTransferAsync(syntheticEntries, fakePc, fakePc.RootLocation, targetPane, destEp, destLoc, mode);
    }

    public async Task DropExternalFilesOntoEndpointAsync(StorageEndpoint destEndpoint, string[] localPaths, TransferMode mode)
    {
        if (destEndpoint.IsReadOnly || destEndpoint.RequiresAttention) return;
        var syntheticEntries = BuildSyntheticEntries(localPaths);
        if (syntheticEntries.Count == 0) return;

        var fakePc = StorageEndpoint.WindowsHome();
        await ExecuteTransferAsync(syntheticEntries, fakePc, fakePc.RootLocation, null, destEndpoint, destEndpoint.RootLocation, mode);
    }

    private static List<BrowserEntry> BuildSyntheticEntries(string[] localPaths)
    {
        var list = new List<BrowserEntry>();
        foreach (var p in localPaths)
        {
            if (Directory.Exists(p))
            {
                var di = new DirectoryInfo(p);
                list.Add(new BrowserEntry
                {
                    Id = p,
                    Name = di.Name,
                    IsDirectory = true,
                    Size = 0,
                    ModifiedDate = di.LastWriteTime,
                    Location = RemoteLocation.Local(EndpointPlatform.WindowsPC, p)
                });
            }
            else if (File.Exists(p))
            {
                var fi = new FileInfo(p);
                list.Add(new BrowserEntry
                {
                    Id = p,
                    Name = fi.Name,
                    IsDirectory = false,
                    Size = fi.Length,
                    ModifiedDate = fi.LastWriteTime,
                    Location = RemoteLocation.Local(EndpointPlatform.WindowsPC, p)
                });
            }
        }
        return list;
    }

    private Task StartPaneTransferAsync(PaneViewModel source, PaneViewModel dest, TransferMode mode)
    {
        return TransferBetweenPanesAsync(source, dest, source.SelectedEntries.ToList(), mode);
    }

    private async Task ExecuteTransferAsync(
        IReadOnlyList<BrowserEntry> entries,
        StorageEndpoint sourceEndpoint,
        RemoteLocation sourceParent,
        PaneViewModel? destinationPaneToRefresh,
        StorageEndpoint destinationEndpoint,
        RemoteLocation destinationDirectory,
        TransferMode mode)
    {
        if (entries.Count == 0) return;

        var verb = mode == TransferMode.Copy ? "Copy" : "Move";
        var summaryName = entries.Count == 1 ? entries[0].Name : $"{entries.Count} items";
        var job = new TransferJobViewModel(
            $"{verb}: {summaryName}",
            $"{sourceEndpoint.Name}  ->  {destinationEndpoint.Name}")
        {
            VerifySha256 = VerifySha256
        };

        Jobs.Insert(0, job);
        IsTransfersExpanded = true;
        RelayCommand.RaiseCanExecuteChanged();

        var uiDispatcher = Application.Current?.Dispatcher;

        try
        {
            var (completed, skipped) = await _transferService.ExecuteAsync(
                entries,
                sourceEndpoint,
                sourceParent,
                destinationEndpoint,
                destinationDirectory,
                mode,
                SelectedConflictPolicy.Policy,
                job.Control,
                async snapshot =>
                {
                    if (uiDispatcher is not null)
                    {
                        await uiDispatcher.InvokeAsync(() => job.UpdateProgress(snapshot));
                    }
                    else
                    {
                        job.UpdateProgress(snapshot);
                    }
                },
                async prompt =>
                {
                    if (ConflictPromptHandler is null)
                    {
                        return new ConflictDecision(ConflictResolution.Skip, false);
                    }
                    if (uiDispatcher is not null)
                    {
                        var tcs = new TaskCompletionSource<ConflictDecision>();
                        _ = uiDispatcher.BeginInvoke(async () =>
                        {
                            try
                            {
                                var decision = await ConflictPromptHandler(prompt);
                                tcs.TrySetResult(decision);
                            }
                            catch (Exception ex)
                            {
                                tcs.TrySetException(ex);
                            }
                        });
                        return await tcs.Task.ConfigureAwait(false);
                    }
                    return await ConflictPromptHandler(prompt).ConfigureAwait(false);
                },
                verifySha256: VerifySha256);

            job.ProgressPercent = 100;
            job.State = skipped > 0 ? TransferState.CompletedWithSkips : TransferState.Completed;
            job.CurrentFileName = skipped > 0
                ? $"Completed {completed}, skipped {skipped}"
                : $"Transferred {completed} file{(completed == 1 ? "" : "s")}";

            ShowToast(
                skipped > 0 ? "Transfer Done (with skips)" : "Transfer Complete",
                $"{completed} file{(completed == 1 ? "" : "s")} -> {destinationEndpoint.Name}",
                skipped > 0 ? "\uE7BA" : "\uE73E",
                skipped > 0 ? "#F59E0B" : "#10B981");
        }
        catch (OperationCanceledException)
        {
            job.State = TransferState.Cancelled;
            job.CurrentFileName = "Transfer cancelled";
            ShowToast("Transfer Cancelled", "", "\uE711", "#3B82F6");
        }
        catch (Exception ex)
        {
            job.State = TransferState.Failed;
            job.ErrorMessage = ex.Message;
            job.CurrentFileName = "Transfer failed";
            ShowToast("Transfer Failed", ex.Message, "\uE783", "#EF4444");
        }
        finally
        {
            RelayCommand.RaiseCanExecuteChanged();
            await LeftPane.RefreshAsync();
            await RightPane.RefreshAsync();
            RefreshInspectorProperties();
        }
    }

    private void ClearFinishedJobs()
    {
        for (int i = Jobs.Count - 1; i >= 0; i--)
        {
            if (!Jobs[i].IsActive)
            {
                Jobs.RemoveAt(i);
            }
        }
        RelayCommand.RaiseCanExecuteChanged();
    }

    private void PauseAllJobs()
    {
        foreach (var j in Jobs.Where(j => j.CanPause))
        {
            j.Control.Pause();
            j.State = TransferState.Paused;
        }
        RelayCommand.RaiseCanExecuteChanged();
    }

    private void CancelAllJobs()
    {
        foreach (var j in Jobs.Where(j => j.CanCancel))
        {
            j.Control.Cancel();
            j.State = TransferState.Cancelled;
        }
        RelayCommand.RaiseCanExecuteChanged();
    }

    private static bool CanTransfer(PaneViewModel source, PaneViewModel dest, bool move = false)
    {
        if (source.SelectedEntries.Count == 0) return false;
        if (source.SelectedEndpoint is null || dest.SelectedEndpoint is null) return false;
        if (source.SelectedEndpoint.RequiresAttention || dest.SelectedEndpoint.RequiresAttention) return false;
        if (dest.SelectedEndpoint.IsReadOnly) return false;
        if (move && source.SelectedEndpoint.IsReadOnly) return false;
        return dest.CurrentLocation is not null;
    }
}

using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using UniBridge.App.ViewModels;
using UniBridge.Core.Models;

namespace UniBridge.App.Views;

public sealed record PaneDragPayload(PaneViewModel SourcePane, IReadOnlyList<BrowserEntry> Entries);

public sealed record PaneDropEventArgs(PaneViewModel TargetPane, PaneDragPayload Payload, TransferMode Mode, RemoteLocation? DestinationOverride = null);

public sealed record ExternalDropEventArgs(PaneViewModel TargetPane, string[] Paths, TransferMode Mode, RemoteLocation? DestinationOverride = null);

public partial class DevicePaneControl : UserControl
{
    private Point _dragStartPoint;
    private bool _potentialDrag;
    private bool _syncingSelection;
    private ListViewItem? _highlightedDropFolderItem;

    public PaneViewModel? ViewModel => DataContext as PaneViewModel;

    public event EventHandler<PaneViewModel>? PaneActivated;
    public event EventHandler<PaneViewModel>? FolderPickRequested;
    public event EventHandler<PaneViewModel>? EjectRequested;
    public event EventHandler<PaneViewModel>? NewFolderRequested;
    public event EventHandler<PaneViewModel>? RenameRequested;
    public event EventHandler<PaneViewModel>? DeleteRequested;
    public event EventHandler<(PaneViewModel pane, TransferMode mode)>? TransferToOtherRequested;
    public event EventHandler<(PaneViewModel pane, IReadOnlyList<BrowserEntry> entries, TransferMode mode)>? QuickCopyEntriesRequested;
    public event EventHandler<(PaneViewModel pane, BrowserEntryViewModel entry)>? InspectEntryRequested;
    public event EventHandler<PaneViewModel>? InspectSelectionRequested;
    public event EventHandler<PaneViewModel>? CopyPathRequested;
    public event EventHandler<(PaneViewModel pane, BrowserEntryViewModel entry)>? OpenEntryRequested;
    public event EventHandler<(PaneViewModel pane, BrowserEntryViewModel entry)>? OpenExternalRequested;
    public event EventHandler? RescanRequested;
    public event EventHandler<PaneDropEventArgs>? PaneEntriesDropped;
    public event EventHandler<ExternalDropEventArgs>? ExternalFilesDropped;

    public DevicePaneControl()
    {
        InitializeComponent();
    }

    public void SelectAllItems()
    {
        var list = CurrentActiveListView();
        list.SelectAll();
    }

    public void ClearAllSelection()
    {
        _syncingSelection = true;
        try
        {
            FileListView.UnselectAll();
            FileGridView.UnselectAll();
            ViewModel?.UpdateSelection([]);
        }
        finally
        {
            _syncingSelection = false;
        }
    }

    private ListView CurrentActiveListView() =>
        ViewModel?.IsGridView == true ? FileGridView : FileListView;

    private void Root_PreviewMouseDown(object sender, MouseButtonEventArgs e)
    {
        if (ViewModel is not null)
        {
            PaneActivated?.Invoke(this, ViewModel);
        }
    }

    private void FileListView_SelectionChanged(object sender, SelectionChangedEventArgs e) =>
        SyncSelectionFrom(FileListView, FileGridView);

    private void FileGridView_SelectionChanged(object sender, SelectionChangedEventArgs e) =>
        SyncSelectionFrom(FileGridView, FileListView);

    private void SyncSelectionFrom(ListView source, ListView mirror)
    {
        if (_syncingSelection || ViewModel is null) return;
        _syncingSelection = true;
        try
        {
            var selected = source.SelectedItems.OfType<BrowserEntryViewModel>().ToList();
            mirror.SelectedItems.Clear();
            foreach (var item in selected)
            {
                mirror.SelectedItems.Add(item);
            }
            ViewModel.UpdateSelection(selected);
        }
        finally
        {
            _syncingSelection = false;
        }
    }

    private void FileListView_MouseDoubleClick(object sender, MouseButtonEventArgs e) =>
        OpenItemAtSource(FileListView, e);

    private void FileGridView_MouseDoubleClick(object sender, MouseButtonEventArgs e) =>
        OpenItemAtSource(FileGridView, e);

    private void OpenItemAtSource(ListView listView, MouseButtonEventArgs e)
    {
        if (ViewModel is null) return;
        if (e.OriginalSource is DependencyObject d
            && FindAncestor<ListViewItem>(d) is { DataContext: BrowserEntryViewModel item })
        {
            OpenEntryRequested?.Invoke(this, (ViewModel, item));
        }
    }

    private void FileView_PreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        _dragStartPoint = e.GetPosition(null);
        var list = CurrentActiveListView();
        _potentialDrag = e.OriginalSource is DependencyObject d
                         && FindAncestor<Button>(d) is null
                         && ItemsControl.ContainerFromElement(list, d) is ListViewItem;
    }

    private void FileView_MouseMove(object sender, MouseEventArgs e)
    {
        if (!_potentialDrag || e.LeftButton != MouseButtonState.Pressed || ViewModel is null)
        {
            return;
        }

        var current = e.GetPosition(null);
        if (Math.Abs(current.X - _dragStartPoint.X) < SystemParameters.MinimumHorizontalDragDistance
            && Math.Abs(current.Y - _dragStartPoint.Y) < SystemParameters.MinimumVerticalDragDistance)
        {
            return;
        }

        _potentialDrag = false;
        var list = CurrentActiveListView();
        var entries = list.SelectedItems.OfType<BrowserEntryViewModel>().Select(x => x.Entry).ToList();
        if (entries.Count == 0) return;

        var data = new DataObject();
        data.SetData(typeof(PaneDragPayload), new PaneDragPayload(ViewModel, entries));
        if (entries.All(item => item.Location.IsLocal))
        {
            data.SetFileDropList([.. entries.Select(item => item.Location.Path)]);
        }

        DragDrop.DoDragDrop(list, data, DragDropEffects.Copy | DragDropEffects.Move);
    }

    private void Root_DragOver(object sender, DragEventArgs e)
    {
        var folderLvi = FindHoveredFolderListItem(e);
        SetHighlightedFolder(folderLvi);

        bool canAccept = CanAcceptDrop(e.Data, hasSubfolderTarget: folderLvi is not null);
        if (canAccept)
        {
            bool shiftHeld = (e.KeyStates & DragDropKeyStates.ShiftKey) != 0;
            e.Effects = shiftHeld ? DragDropEffects.Move : DragDropEffects.Copy;

            if (folderLvi is not null)
            {
                DropHighlightBorder.Visibility = Visibility.Collapsed;
            }
            else
            {
                var verb = shiftHeld ? "Move" : "Copy";
                var epName = ViewModel?.SelectedEndpoint?.Name ?? "Destination";
                DropOverlayTitle.Text = $"Drop files or folders to {verb} into {epName}";
                DropHighlightBorder.Visibility = Visibility.Visible;
            }
        }
        else
        {
            e.Effects = DragDropEffects.None;
            DropHighlightBorder.Visibility = Visibility.Collapsed;
            SetHighlightedFolder(null);
        }
        e.Handled = true;
    }

    private void Root_DragLeave(object sender, DragEventArgs e)
    {
        DropHighlightBorder.Visibility = Visibility.Collapsed;
        SetHighlightedFolder(null);
    }

    private void Root_Drop(object sender, DragEventArgs e)
    {
        var folderVm = _highlightedDropFolderItem?.DataContext as BrowserEntryViewModel;
        SetHighlightedFolder(null);
        DropHighlightBorder.Visibility = Visibility.Collapsed;

        RemoteLocation? destOverride = folderVm is { IsDirectory: true } ? folderVm.Entry.Location : null;
        if (ViewModel is null || !CanAcceptDrop(e.Data, hasSubfolderTarget: destOverride is not null)) return;

        bool shiftHeld = (e.KeyStates & DragDropKeyStates.ShiftKey) != 0;
        var mode = shiftHeld ? TransferMode.Move : TransferMode.Copy;

        if (e.Data.GetDataPresent(typeof(PaneDragPayload))
            && e.Data.GetData(typeof(PaneDragPayload)) is PaneDragPayload payload)
        {
            if (!ReferenceEquals(payload.SourcePane, ViewModel) || destOverride is not null)
            {
                PaneEntriesDropped?.Invoke(this, new PaneDropEventArgs(ViewModel, payload, mode, destOverride));
                e.Handled = true;
                return;
            }
        }

        if (e.Data.GetDataPresent(DataFormats.FileDrop)
            && e.Data.GetData(DataFormats.FileDrop) is string[] paths
            && paths.Length > 0)
        {
            ExternalFilesDropped?.Invoke(this, new ExternalDropEventArgs(ViewModel, paths, mode, destOverride));
            e.Handled = true;
        }
    }

    private bool CanAcceptDrop(IDataObject data, bool hasSubfolderTarget)
    {
        if (ViewModel is null || !ViewModel.CanModifyFilesystem || ViewModel.CurrentLocation is null)
        {
            return false;
        }
        if (data.GetDataPresent(typeof(PaneDragPayload))
            && data.GetData(typeof(PaneDragPayload)) is PaneDragPayload payload)
        {
            return !ReferenceEquals(payload.SourcePane, ViewModel) || hasSubfolderTarget;
        }
        return data.GetDataPresent(DataFormats.FileDrop);
    }

    private ListViewItem? FindHoveredFolderListItem(DragEventArgs e)
    {
        var list = CurrentActiveListView();
        var pt = e.GetPosition(list);
        var hit = VisualTreeHelper.HitTest(list, pt);
        if (hit?.VisualHit is not DependencyObject d) return null;

        var lvi = FindAncestor<ListViewItem>(d);
        if (lvi?.DataContext is BrowserEntryViewModel { IsDirectory: true })
        {
            return lvi;
        }
        return null;
    }

    private void SetHighlightedFolder(ListViewItem? item)
    {
        if (ReferenceEquals(_highlightedDropFolderItem, item)) return;
        if (_highlightedDropFolderItem is not null)
        {
            _highlightedDropFolderItem.Tag = null;
        }
        _highlightedDropFolderItem = item;
        if (_highlightedDropFolderItem is not null)
        {
            _highlightedDropFolderItem.Tag = "DropTarget";
        }
    }

    private static T? FindAncestor<T>(DependencyObject current) where T : DependencyObject
    {
        var cursor = current;
        while (cursor is not null)
        {
            if (cursor is T match) return match;
            cursor = VisualTreeHelper.GetParent(cursor);
        }
        return null;
    }

    private void CategoryChip_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null && sender is FrameworkElement { Tag: CategoryChipViewModel chip })
        {
            ViewModel.ActiveCategory = chip.Category;
        }
    }

    private void RowInspect_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null && sender is FrameworkElement { Tag: BrowserEntryViewModel item })
        {
            var list = CurrentActiveListView();
            list.SelectedItems.Clear();
            list.SelectedItems.Add(item);
            InspectEntryRequested?.Invoke(this, (ViewModel, item));
        }
    }

    private void RowQuickCopy_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null && sender is FrameworkElement { Tag: BrowserEntryViewModel item })
        {
            QuickCopyEntriesRequested?.Invoke(this, (ViewModel, [item.Entry], TransferMode.Copy));
        }
    }

    private void InspectSelected_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null) InspectSelectionRequested?.Invoke(this, ViewModel);
    }

    private void RevealContaining_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null)
        {
            _ = ViewModel.RevealInContainingFolderAsync();
        }
    }

    private void CopyPath_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null) CopyPathRequested?.Invoke(this, ViewModel);
    }

    private void SelectAll_Click(object sender, RoutedEventArgs e) => SelectAllItems();
    private void ClearSelection_Click(object sender, RoutedEventArgs e) => ClearAllSelection();

    private void PickFolder_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null) FolderPickRequested?.Invoke(this, ViewModel);
    }

    private void EjectDrive_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null) EjectRequested?.Invoke(this, ViewModel);
    }

    private void QuickFolder_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null && sender is FrameworkElement { Tag: QuickFolderItem item })
        {
            _ = ViewModel.OpenQuickFolderAsync(item);
        }
    }

    private void Breadcrumb_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null && sender is FrameworkElement { Tag: BreadcrumbSegment seg })
        {
            _ = ViewModel.NavigateToAsync(seg.Location);
        }
    }

    private void NewFolder_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null) NewFolderRequested?.Invoke(this, ViewModel);
    }

    private void Rename_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null) RenameRequested?.Invoke(this, ViewModel);
    }

    private void Delete_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null) DeleteRequested?.Invoke(this, ViewModel);
    }

    private void CopyToOther_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null) TransferToOtherRequested?.Invoke(this, (ViewModel, TransferMode.Copy));
    }

    private void MoveToOther_Click(object sender, RoutedEventArgs e)
    {
        if (ViewModel is not null) TransferToOtherRequested?.Invoke(this, (ViewModel, TransferMode.Move));
    }

    private void OpenSelected_Click(object sender, RoutedEventArgs e)
    {
        var list = CurrentActiveListView();
        if (ViewModel is not null && list.SelectedItem is BrowserEntryViewModel item)
        {
            OpenEntryRequested?.Invoke(this, (ViewModel, item));
        }
    }

    private void OpenExternalSelected_Click(object sender, RoutedEventArgs e)
    {
        var list = CurrentActiveListView();
        if (ViewModel is not null && list.SelectedItem is BrowserEntryViewModel item)
        {
            OpenExternalRequested?.Invoke(this, (ViewModel, item));
        }
    }

    private void Rescan_Click(object sender, RoutedEventArgs e)
    {
        RescanRequested?.Invoke(this, EventArgs.Empty);
    }
}

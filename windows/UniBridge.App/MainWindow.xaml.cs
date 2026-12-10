using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Threading;
using Microsoft.Win32;
using UniBridge.App.Dialogs;
using UniBridge.App.ViewModels;
using UniBridge.App.Views;
using UniBridge.Core.Models;

namespace UniBridge.App;

public partial class MainWindow : Window
{
    private const int WmDeviceChange = 0x0219;
    private const int DbtDeviceArrival = 0x8000;
    private const int DbtDeviceRemoveComplete = 0x8004;
    private const int DbtDevNodesChanged = 0x0007;

    private readonly MainViewModel _viewModel = new();
    private readonly DispatcherTimer _usbDebounceTimer;
    private HwndSource? _hwndSource;

    public MainWindow()
    {
        InitializeComponent();
        DataContext = _viewModel;

        _usbDebounceTimer = new DispatcherTimer
        {
            Interval = TimeSpan.FromMilliseconds(900)
        };
        _usbDebounceTimer.Tick += async (_, _) =>
        {
            _usbDebounceTimer.Stop();
            await _viewModel.RescanAsync();
        };

        ConfigureDialogHandlers();
        WirePaneEvents(LeftPaneView);
        WirePaneEvents(RightPaneView);

        Loaded += async (_, _) => await _viewModel.InitializeAsync();
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        var helper = new WindowInteropHelper(this);
        _hwndSource = HwndSource.FromHwnd(helper.Handle);
        _hwndSource?.AddHook(WndProc);
    }

    protected override void OnClosed(EventArgs e)
    {
        _hwndSource?.RemoveHook(WndProc);
        _usbDebounceTimer.Stop();
        _viewModel.ClearPreviewCache();
        _viewModel.WifiServer.Stop();
        _viewModel.WifiDiscovery.Stop();
        base.OnClosed(e);
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == WmDeviceChange)
        {
            int code = wParam.ToInt32();
            if (code is DbtDeviceArrival or DbtDeviceRemoveComplete or DbtDevNodesChanged)
            {
                _usbDebounceTimer.Stop();
                _usbDebounceTimer.Start();
            }
        }
        return IntPtr.Zero;
    }

    private void Window_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (Keyboard.FocusedElement is TextBox) return;

        var activePane = _viewModel.ActivePane;
        var activeControl = ReferenceEquals(activePane, _viewModel.LeftPane) ? LeftPaneView : RightPaneView;
        var ctrl = (Keyboard.Modifiers & ModifierKeys.Control) != 0;
        bool shift = (Keyboard.Modifiers & ModifierKeys.Shift) != 0;

        if (ctrl && shift && e.Key == Key.W)
        {
            _viewModel.OpenWiFiPairingCommand.Execute(null);
            e.Handled = true;
        }
        else if (ctrl && shift && e.Key == Key.Y)
        {
            _viewModel.OpenFolderSyncCommand.Execute(null);
            e.Handled = true;
        }
        else if (ctrl && shift && e.Key == Key.V)
        {
            _viewModel.ToggleVerifySha256Command.Execute(null);
            e.Handled = true;
        }
        else if (ctrl && e.Key == Key.A)
        {
            activeControl.SelectAllItems();
            e.Handled = true;
        }
        else if (ctrl && e.Key == Key.I)
        {
            _viewModel.ShowInspector = !_viewModel.ShowInspector;
            e.Handled = true;
        }
        else if (ctrl && e.Key == Key.O)
        {
            _viewModel.OpenActiveQuickReview();
            e.Handled = true;
        }
        else if (e.Key == Key.Space && Keyboard.Modifiers == ModifierKeys.None)
        {
            _viewModel.ShowInspector = !_viewModel.ShowInspector;
            e.Handled = true;
        }
        else if (e.Key == Key.F5)
        {
            _ = _viewModel.RescanAsync();
            e.Handled = true;
        }
        else if (e.Key == Key.F2)
        {
            _ = _viewModel.RenameSelectedAsync(activePane);
            e.Handled = true;
        }
        else if (e.Key == Key.Delete)
        {
            _ = _viewModel.DeleteSelectedAsync(activePane);
            e.Handled = true;
        }
        else if (e.Key == Key.Back && Keyboard.Modifiers == ModifierKeys.None)
        {
            if (activePane.SelectedEntries.Count > 0)
            {
                _ = _viewModel.DeleteSelectedAsync(activePane);
            }
            else if (activePane.CanNavigateUp)
            {
                _ = activePane.GoUpAsync();
            }
            e.Handled = true;
        }
        else if (e.Key == Key.Return && activePane.SelectedEntries.Count == 1)
        {
            _viewModel.OpenEntry(activePane, new BrowserEntryViewModel(activePane.SelectedEntries[0]));
            e.Handled = true;
        }
        else if (e.Key == Key.Escape)
        {
            if (activePane.SelectedEntries.Count > 0)
            {
                activeControl.ClearAllSelection();
            }
            else if (_viewModel.ShowInspector)
            {
                _viewModel.ShowInspector = false;
            }
            e.Handled = true;
        }
    }

    private void ConfigureDialogHandlers()
    {
        _viewModel.ConflictPromptHandler = prompt =>
        {
            var dlg = new ConflictDialog(prompt) { Owner = this };
            bool? ok = dlg.ShowDialog();
            return Task.FromResult(ok == true ? dlg.Decision : new ConflictDecision(ConflictResolution.CancelAll, false));
        };

        _viewModel.InputPromptHandler = (title, prompt, initial) =>
        {
            var dlg = new InputDialog(title, prompt, initial) { Owner = this };
            return dlg.ShowDialog() == true ? dlg.InputText : null;
        };

        _viewModel.ConfirmPromptHandler = (title, message) =>
            MessageBox.Show(this, message, title, MessageBoxButton.YesNo, MessageBoxImage.Question) == MessageBoxResult.Yes;

        _viewModel.FolderPickerHandler = () =>
        {
            var dlg = new OpenFolderDialog
            {
                Title = "Select a Folder Target for UniBridge",
                Multiselect = false
            };
            return dlg.ShowDialog(this) == true ? dlg.FolderName : null;
        };

        _viewModel.AlertHandler = (title, message) =>
            MessageBox.Show(this, message, title, MessageBoxButton.OK, MessageBoxImage.Warning);

        _viewModel.OpenQuickReviewRequested += (pane, entry, forceFetch) =>
        {
            var reviewWindow = new QuickReviewWindow(_viewModel, pane, entry, autoFetchAnySize: forceFetch)
            {
                Owner = this
            };
            reviewWindow.ShowDialog();
        };

        _viewModel.OpenWiFiPairingRequested += () =>
        {
            var dlg = new WiFiPairingWindow(_viewModel) { Owner = this };
            dlg.Show();
        };

        _viewModel.OpenFolderSyncRequested += () =>
        {
            var dlg = new FolderSyncWindow(_viewModel) { Owner = this };
            dlg.ShowDialog();
        };
    }

    private void WirePaneEvents(DevicePaneControl control)
    {
        control.PaneActivated += (_, pane) => _viewModel.SetActivePane(pane);
        control.FolderPickRequested += async (_, pane) => await _viewModel.AddCustomFolderAsync(pane);
        control.EjectRequested += async (_, pane) => await _viewModel.EjectDriveAsync(pane);
        control.NewFolderRequested += async (_, pane) => await _viewModel.CreateFolderAsync(pane);
        control.RenameRequested += async (_, pane) => await _viewModel.RenameSelectedAsync(pane);
        control.DeleteRequested += async (_, pane) => await _viewModel.DeleteSelectedAsync(pane);
        control.RescanRequested += async (_, _) => await _viewModel.RescanAsync();
        control.OpenEntryRequested += (_, args) => _viewModel.OpenEntry(args.pane, args.entry);
        control.OpenExternalRequested += async (_, args) => await _viewModel.OpenEntryInDefaultAppAsync(args.pane, args.entry.Entry);

        control.InspectEntryRequested += (_, args) =>
        {
            _viewModel.SetActivePane(args.pane);
            _viewModel.ShowInspector = true;
        };

        control.InspectSelectionRequested += (_, pane) =>
        {
            _viewModel.SetActivePane(pane);
            _viewModel.ShowInspector = true;
        };

        control.CopyPathRequested += (_, pane) =>
        {
            _viewModel.SetActivePane(pane);
            _viewModel.CopyActivePathToClipboard();
        };

        control.TransferToOtherRequested += async (_, args) =>
        {
            var other = ReferenceEquals(args.pane, _viewModel.LeftPane) ? _viewModel.RightPane : _viewModel.LeftPane;
            await _viewModel.TransferBetweenPanesAsync(args.pane, other, args.pane.SelectedEntries.ToList(), args.mode);
        };

        control.QuickCopyEntriesRequested += async (_, args) =>
        {
            var other = ReferenceEquals(args.pane, _viewModel.LeftPane) ? _viewModel.RightPane : _viewModel.LeftPane;
            await _viewModel.TransferBetweenPanesAsync(args.pane, other, args.entries, args.mode);
        };

        control.PaneEntriesDropped += async (_, args) =>
        {
            await _viewModel.TransferBetweenPanesAsync(args.Payload.SourcePane, args.TargetPane, args.Payload.Entries, args.Mode, args.DestinationOverride);
        };

        control.ExternalFilesDropped += async (_, args) =>
        {
            await _viewModel.DropExternalFilesAsync(args.TargetPane, args.Paths, args.Mode, args.DestinationOverride);
        };
    }

    private void DeviceChip_MouseDown(object sender, MouseButtonEventArgs e)
    {
        if (e.OriginalSource is DependencyObject d && FindAncestor<Button>(d) is not null)
        {
            return;
        }
        if (sender is FrameworkElement { Tag: DeviceChipViewModel chip })
        {
            _ = _viewModel.AssignEndpointToPaneAsync(chip.Endpoint, _viewModel.ActivePane);
        }
    }

    private void DeviceChipLeft_Click(object sender, RoutedEventArgs e)
    {
        e.Handled = true;
        if (sender is FrameworkElement { Tag: DeviceChipViewModel chip })
        {
            _ = _viewModel.AssignEndpointToPaneAsync(chip.Endpoint, _viewModel.LeftPane);
        }
    }

    private void DeviceChipRight_Click(object sender, RoutedEventArgs e)
    {
        e.Handled = true;
        if (sender is FrameworkElement { Tag: DeviceChipViewModel chip })
        {
            _ = _viewModel.AssignEndpointToPaneAsync(chip.Endpoint, _viewModel.RightPane);
        }
    }

    private void DeviceChipEject_Click(object sender, RoutedEventArgs e)
    {
        e.Handled = true;
        if (sender is FrameworkElement { Tag: DeviceChipViewModel chip } && chip.Endpoint.Drive is not null)
        {
            _ = _viewModel.EjectDriveModelAsync(chip.Endpoint.Drive);
        }
    }

    private void DeviceChip_DragOver(object sender, DragEventArgs e)
    {
        if (sender is FrameworkElement { Tag: DeviceChipViewModel chip }
            && !chip.Endpoint.IsReadOnly
            && !chip.Endpoint.RequiresAttention
            && (e.Data.GetDataPresent(typeof(PaneDragPayload)) || e.Data.GetDataPresent(DataFormats.FileDrop)))
        {
            bool shiftHeld = (e.KeyStates & DragDropKeyStates.ShiftKey) != 0;
            e.Effects = shiftHeld ? DragDropEffects.Move : DragDropEffects.Copy;
        }
        else
        {
            e.Effects = DragDropEffects.None;
        }
        e.Handled = true;
    }

    private async void DeviceChip_Drop(object sender, DragEventArgs e)
    {
        if (sender is not FrameworkElement { Tag: DeviceChipViewModel chip }) return;
        if (chip.Endpoint.IsReadOnly || chip.Endpoint.RequiresAttention) return;

        bool shiftHeld = (e.KeyStates & DragDropKeyStates.ShiftKey) != 0;
        var mode = shiftHeld ? TransferMode.Move : TransferMode.Copy;

        if (e.Data.GetDataPresent(typeof(PaneDragPayload))
            && e.Data.GetData(typeof(PaneDragPayload)) is PaneDragPayload payload)
        {
            e.Handled = true;
            await _viewModel.DropOntoEndpointAsync(payload.SourcePane, chip.Endpoint, payload.Entries, mode);
            return;
        }

        if (e.Data.GetDataPresent(DataFormats.FileDrop)
            && e.Data.GetData(DataFormats.FileDrop) is string[] paths
            && paths.Length > 0)
        {
            e.Handled = true;
            await _viewModel.DropExternalFilesOntoEndpointAsync(chip.Endpoint, paths, mode);
        }
    }

    private static T? FindAncestor<T>(DependencyObject current) where T : DependencyObject
    {
        var cursor = current;
        while (cursor is not null)
        {
            if (cursor is T match) return match;
            cursor = System.Windows.Media.VisualTreeHelper.GetParent(cursor);
        }
        return null;
    }
}

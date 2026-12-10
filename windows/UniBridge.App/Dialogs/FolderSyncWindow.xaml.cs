using System.Windows;
using UniBridge.App.ViewModels;
using UniBridge.Core.Models;
using UniBridge.Core.Services;

namespace UniBridge.App.Dialogs;

public partial class FolderSyncWindow : Window
{
    private readonly MainViewModel _vm;
    private SyncPlan? _currentPlan;
    private CancellationTokenSource? _analyzeCts;

    public sealed class SyncItemRow(SyncPlanItem item)
    {
        public SyncPlanItem Raw { get; } = item;
        public string RelativePath => Raw.RelativePath;
        public string Reason => Raw.Reason;
        public string SizeDisplay => FormattingHelpers.FormatByteCount(Raw.SizeBytes);
        public bool CanToggle => Raw.Action != SyncItemAction.SkipIdentical;

        public bool IsSelected
        {
            get => Raw.IsSelected;
            set => Raw.IsSelected = value;
        }

        public string ActionLabel => Raw.Action switch
        {
            SyncItemAction.CopyLeftToRight => "Copy L → R",
            SyncItemAction.CopyRightToLeft => "Copy R → L",
            SyncItemAction.DeleteFromRight => "Delete Right",
            SyncItemAction.DeleteFromLeft => "Delete Left",
            SyncItemAction.SkipIdentical => "Skip Identical",
            _ => "Unknown"
        };

        public string ActionColor => Raw.Action switch
        {
            SyncItemAction.CopyLeftToRight => "#60A5FA",
            SyncItemAction.CopyRightToLeft => "#2DD4BF",
            SyncItemAction.DeleteFromRight or SyncItemAction.DeleteFromLeft => "#F87171",
            _ => "#8B949E"
        };
    }

    public FolderSyncWindow(MainViewModel viewModel)
    {
        InitializeComponent();
        _vm = viewModel;
        VerifyShaCheck.IsChecked = _vm.VerifySha256;

        LeftPathLabel.Text = $"{_vm.LeftPane.SelectedEndpoint?.Name ?? "Left"}: {_vm.LeftPane.CurrentLocation?.Path ?? ""}";
        RightPathLabel.Text = $"{_vm.RightPane.SelectedEndpoint?.Name ?? "Right"}: {_vm.RightPane.CurrentLocation?.Path ?? ""}";

        Closed += (_, _) => _analyzeCts?.Cancel();
    }

    private SyncDirectionMode SelectedMode => ModeCombo.SelectedIndex switch
    {
        1 => SyncDirectionMode.LeftToRightMirror,
        2 => SyncDirectionMode.RightToLeftIncremental,
        3 => SyncDirectionMode.RightToLeftMirror,
        4 => SyncDirectionMode.TwoWayMerge,
        _ => SyncDirectionMode.LeftToRightIncremental
    };

    private SyncComparisonMethod SelectedComparison => CompareCombo.SelectedIndex == 1
        ? SyncComparisonMethod.Sha256Checksum
        : SyncComparisonMethod.SizeAndModifiedDate;

    private void FlipMode_Click(object sender, RoutedEventArgs e)
    {
        ModeCombo.SelectedIndex = ModeCombo.SelectedIndex switch
        {
            0 => 2,
            1 => 3,
            2 => 0,
            3 => 1,
            _ => 4
        };
    }

    private async void AnalyzeBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_vm.LeftPane.CurrentLocation is not { } leftLoc || _vm.RightPane.CurrentLocation is not { } rightLoc)
        {
            MessageBox.Show(this, "Select valid folders in both Left and Right panes first.", "Sync Unavailable", MessageBoxButton.OK, MessageBoxImage.Warning);
            return;
        }

        _analyzeCts?.Cancel();
        _analyzeCts = new CancellationTokenSource();
        var ct = _analyzeCts.Token;

        AnalyzeBtn.IsEnabled = false;
        RunSyncBtn.IsEnabled = false;
        StatusPlaceholder.Visibility = Visibility.Visible;
        StatusPlaceholder.Text = "Scanning both folders...";
        PlanListView.ItemsSource = null;

        try
        {
            var plan = await _vm.FolderSyncService.AnalyzeSyncAsync(
                leftLoc,
                rightLoc,
                SelectedMode,
                SelectedComparison,
                _vm.ShowHiddenFiles,
                DeleteExtraCheck.IsChecked == true,
                ct,
                msg => Dispatcher.BeginInvoke(() => SummaryText.Text = msg));

            _currentPlan = plan;
            PlanListView.ItemsSource = plan.Items.Select(i => new SyncItemRow(i)).ToList();
            StatusPlaceholder.Visibility = plan.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            if (plan.Items.Count == 0) StatusPlaceholder.Text = "Both folders are empty or match with zero changes.";
            UpdateSummary();
        }
        catch (OperationCanceledException)
        {
            SummaryText.Text = "Analysis cancelled.";
        }
        catch (Exception ex)
        {
            StatusPlaceholder.Visibility = Visibility.Visible;
            StatusPlaceholder.Text = $"Analysis failed: {ex.Message}";
        }
        finally
        {
            AnalyzeBtn.IsEnabled = true;
        }
    }

    private void PlanCheck_Click(object sender, RoutedEventArgs e) => UpdateSummary();

    private void UpdateSummary()
    {
        if (_currentPlan is null) return;
        int copies = _currentPlan.CopyCount;
        int deletes = _currentPlan.DeleteCount;
        int skips = _currentPlan.SkipCount;
        var xferSize = FormattingHelpers.FormatByteCount(_currentPlan.TransferBytes);
        var savedSize = FormattingHelpers.FormatByteCount(_currentPlan.SkippedBytes);

        SummaryText.Text = $"{copies} to copy ({xferSize}) • {deletes} to delete • {skips} skipped identical ({savedSize} saved)";
        RunSyncBtn.IsEnabled = copies > 0 || deletes > 0;
    }

    private void CloseBtn_Click(object sender, RoutedEventArgs e) => Close();

    private void RunSyncBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_currentPlan is null) return;
        bool verify = VerifyShaCheck.IsChecked == true;
        _ = _vm.EnqueueFolderSyncAsync(_currentPlan, _vm.LeftPane, _vm.RightPane, verify);
        Close();
    }
}

using System.IO;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;
using UniBridge.App.ViewModels;
using UniBridge.Core.Services;

namespace UniBridge.App.Dialogs;

public partial class WiFiPairingWindow : Window
{
    private readonly MainViewModel _vm;
    private readonly DispatcherTimer _refreshTimer;
    private List<LANNetworkInterface> _adapters = [];
    private List<DiscoveredLANPeer> _discovered = [];
    private List<PairedLANPeer> _paired = [];

    public WiFiPairingWindow(MainViewModel viewModel)
    {
        InitializeComponent();
        _vm = viewModel;

        ShareFolderBox.Text = _vm.WifiShareFolderPath is { Length: > 0 } existing
            ? existing
            : (_vm.ActivePane.CurrentLocation?.IsLocal == true
                ? _vm.ActivePane.CurrentLocation.Path
                : Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));

        LoadAdapters();
        RefreshAllState();

        _vm.WifiServer.StateChanged += OnBackgroundChanged;
        _vm.WifiDiscovery.PeersChanged += OnBackgroundChanged;

        _refreshTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
        _refreshTimer.Tick += (_, _) => RefreshAllState();
        _refreshTimer.Start();

        Closed += (_, _) =>
        {
            _refreshTimer.Stop();
            _vm.WifiServer.StateChanged -= OnBackgroundChanged;
            _vm.WifiDiscovery.PeersChanged -= OnBackgroundChanged;
        };
    }

    private void OnBackgroundChanged()
    {
        Dispatcher.BeginInvoke(RefreshAllState);
    }

    private void LoadAdapters()
    {
        _adapters = LANPairingHelper.GetLocalIPv4Interfaces();
        AdapterCombo.ItemsSource = _adapters;
        if (_adapters.Count > 0 && AdapterCombo.SelectedIndex < 0)
        {
            AdapterCombo.SelectedIndex = 0;
        }
    }

    private void RefreshAllState()
    {
        bool running = _vm.WifiServer.IsRunning;
        ToggleServerBtn.Content = running ? "Stop Wi-Fi Sharing" : "Start Wi-Fi Sharing";
        ServerDot.Fill = new SolidColorBrush((Color)ColorConverter.ConvertFromString(running ? "#10B981" : "#6B7280"));
        ServerStatusText.Text = running
            ? $"Live on port {_vm.WifiServer.Port} • Sharing {Path.GetFileName(_vm.WifiServer.SharedRootPath)}"
            : "Wi-Fi Sharing Offline";
        PinBox.Text = _vm.WifiServer.AuthToken;

        UpdateQrAndUrl();

        ActivityListBox.ItemsSource = _vm.WifiServer.ActivityLog
            .Select(a => $"[{a.Timestamp:HH:mm:ss}] {a.Action}: {a.Detail}")
            .ToList();

        _discovered = _vm.WifiDiscovery.DiscoveredPeers.ToList();
        DiscoveredPeersList.ItemsSource = _discovered
            .Select(d => $"{d.Name} ({d.Platform}) — {d.Host}:{d.Port}")
            .ToList();

        _paired = _vm.WifiDiscovery.PairedPeers.ToList();
        PairedPeersList.ItemsSource = _paired
            .Select(p => $"{p.Name} ({p.Platform}) — {p.BaseUrl}")
            .ToList();
    }

    private void UpdateQrAndUrl()
    {
        if (!_vm.WifiServer.IsRunning || _adapters.Count == 0)
        {
            PairingUrlBox.Text = string.Empty;
            QrImage.Source = null;
            QrPlaceholderText.Visibility = Visibility.Visible;
            return;
        }

        var selected = AdapterCombo.SelectedItem as LANNetworkInterface ?? _adapters[0];
        var baseUrl = $"http://{selected.Address}:{_vm.WifiServer.Port}";
        var fullUrl = LANPairingHelper.BuildPairingUrl(baseUrl, _vm.WifiServer.AuthToken);
        PairingUrlBox.Text = fullUrl;

        var png = QRCodeHelper.TryGeneratePngBytes(fullUrl, 10);
        if (png is { Length: > 0 })
        {
            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.StreamSource = new MemoryStream(png);
            bmp.EndInit();
            bmp.Freeze();
            QrImage.Source = bmp;
            QrPlaceholderText.Visibility = Visibility.Collapsed;
        }
    }

    private void ShareTab_Click(object sender, RoutedEventArgs e)
    {
        SharePanel.Visibility = Visibility.Visible;
        ConnectPanel.Visibility = Visibility.Collapsed;
        ShareTabBtn.Style = (Style)FindResource("PrimaryButtonStyle");
        ConnectTabBtn.Style = (Style)FindResource("SecondaryButtonStyle");
    }

    private void ConnectTab_Click(object sender, RoutedEventArgs e)
    {
        SharePanel.Visibility = Visibility.Collapsed;
        ConnectPanel.Visibility = Visibility.Visible;
        ShareTabBtn.Style = (Style)FindResource("SecondaryButtonStyle");
        ConnectTabBtn.Style = (Style)FindResource("PrimaryButtonStyle");
    }

    private void BrowseShareFolder_Click(object sender, RoutedEventArgs e)
    {
        var dlg = new OpenFolderDialog
        {
            Title = "Choose Folder to Share Over Wi-Fi / LAN",
            Multiselect = false
        };
        if (dlg.ShowDialog(this) == true && !string.IsNullOrWhiteSpace(dlg.FolderName))
        {
            ShareFolderBox.Text = dlg.FolderName;
            if (_vm.WifiServer.IsRunning)
            {
                ToggleServer_Click(sender, e);
                ToggleServer_Click(sender, e);
            }
        }
    }

    private void ToggleServer_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            if (_vm.WifiServer.IsRunning)
            {
                _vm.StopWiFiSharing();
            }
            else
            {
                var port = int.TryParse(SharePortBox.Text.Trim(), out var parsed) && parsed is >= 0 and <= 65535
                    ? parsed
                    : 47592;
                var folder = ShareFolderBox.Text.Trim();
                _vm.StartWiFiSharing(folder, port);
            }
            RefreshAllState();
        }
        catch (Exception ex)
        {
            MessageBox.Show(this, ex.Message, "Wi-Fi Sharing Error", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void AdapterCombo_SelectionChanged(object sender, System.Windows.Controls.SelectionChangedEventArgs e)
    {
        UpdateQrAndUrl();
    }

    private void CopyUrl_Click(object sender, RoutedEventArgs e)
    {
        if (!string.IsNullOrEmpty(PairingUrlBox.Text))
        {
            Clipboard.SetText(PairingUrlBox.Text);
            _vm.ShowToast("Pairing URL Copied", PairingUrlBox.Text);
        }
    }

    private void RotatePin_Click(object sender, RoutedEventArgs e)
    {
        _vm.RotateWiFiToken();
        RefreshAllState();
    }

    private async void ConnectManual_Click(object sender, RoutedEventArgs e)
    {
        var raw = ConnectUrlBox.Text.Trim();
        var pin = ConnectPinBox.Text.Trim();
        if (string.IsNullOrWhiteSpace(raw))
        {
            ConnectStatusText.Text = "Enter a peer URL, pairing link, or IP:Port first.";
            return;
        }

        ConnectStatusText.Text = "Connecting and verifying peer...";
        try
        {
            var paired = await _vm.ConnectWiFiPeerAsync(raw, pin);
            ConnectStatusText.Text = $"Connected to {paired.Name} ({paired.BaseUrl})!";
            RefreshAllState();
        }
        catch (Exception ex)
        {
            ConnectStatusText.Text = $"Failed: {ex.Message}";
        }
    }

    private void UseDiscoveredPeer_Click(object sender, RoutedEventArgs e)
    {
        int idx = DiscoveredPeersList.SelectedIndex;
        if (idx >= 0 && idx < _discovered.Count)
        {
            ConnectUrlBox.Text = _discovered[idx].BaseUrl;
            ConnectPinBox.Focus();
        }
    }

    private void DiscoveredPeersList_MouseDoubleClick(object sender, MouseButtonEventArgs e)
    {
        UseDiscoveredPeer_Click(sender, e);
    }

    private async void OpenSavedPeer_Click(object sender, RoutedEventArgs e)
    {
        int idx = PairedPeersList.SelectedIndex;
        if (idx >= 0 && idx < _paired.Count)
        {
            await _vm.ConnectSavedPeerToActivePaneAsync(_paired[idx]);
            Close();
        }
    }

    private async void RemoveSavedPeer_Click(object sender, RoutedEventArgs e)
    {
        int idx = PairedPeersList.SelectedIndex;
        if (idx >= 0 && idx < _paired.Count)
        {
            await _vm.RemovePairedWiFiPeerAsync(_paired[idx].Id);
            RefreshAllState();
        }
    }
}

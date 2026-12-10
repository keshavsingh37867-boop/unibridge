# UniBridge v3.0 (macOS & Windows)

A native dual-pane universal file bridge for transferring, syncing, and verifying files across **macOS / Windows**, **Wi-Fi / LAN Peers & Mobile Web Portal**, **USB / OTG Pendrives**, **Android (MTP & ADB)**, and **iOS (iPhone & iPad)**.

- **macOS App**: Native SwiftUI + `CDeviceBridge` (`Sources/`)
- **Windows App**: Native WPF / .NET 8 (`windows/`)

## Features

- **Wi-Fi / LAN Transfer & QR Pairing**:
  - Built-in local HTTP/1.1 + PIN-authenticated Web Portal so iPhone, Android, or any browser can upload/download over Wi-Fi just by scanning the QR code — no extra mobile app required.
  - Cross-OS Mac ↔ Windows peer-to-peer pairing via Bonjour / UDP LAN discovery or QR pairing link (`⌘⇧W` / `Ctrl+Shift+W`).
- **Smart Incremental Folder Sync**:
  - One-way Incremental, One-way Mirror (with optional extra-file delete), and Two-Way Merge (newest wins) across any two endpoints (`⌘⇧Y` / `Ctrl+Shift+Y`).
  - Live dry-run diff preview with per-file toggles, identical-file skipping (by size + modified timestamp or SHA-256), and bandwidth savings stats.
- **SHA-256 Integrity Verification**:
  - End-to-end streaming SHA-256 verification across local, Wi-Fi/LAN, ADB, MTP, and iOS transfers (`⌘⇧V` / `Ctrl+Shift+V`), plus on-demand Inspector SHA-256 calculation & copy.
- **Live Remote Thumbnails**:
  - Downsampled JPEG thumbnail caching across local storage, Wi-Fi/LAN peers (`/api/v1/thumbnail`), Android MTP (`libmtp`), Android ADB, and iOS.
- **Deep Recursive Search**:
  - Streamed recursive subfolder search across connected devices with relative subfolder subtitles and one-click **Reveal in Containing Folder**.
- **USB & OTG Pendrives / SD Cards**:
  - **macOS**: Auto-detected via `DiskArbitration` with Safe Eject (`⌘E`), NTFS read-only detection, and FAT32 4 GB file-size guards.
  - **Windows**: Auto-detected via `DriveInfo` + WMI USB disk queries and `WM_DEVICECHANGE` hot-plug notifications, with Win32 `DeviceIoControl` Safe Eject and FAT32 4 GB file-size guards.
- **Android (MTP & ADB)**:
  - **File Transfer (MTP)** via `libmtp` (macOS) / Windows Portable Devices `MediaDevices` (Windows) — works without Developer Mode.
  - **USB Debugging (ADB)** via bundled `adb` — fast transfers, remote `sha256sum`, and recursive `find` deep search.
- **iOS (iPhone & iPad)**:
  - **Media & Photos (`AFC`)** and **App Documents (`House Arrest`)** via bundled `libimobiledevice` (with Windows WPD `DCIM` fallback when needed).
- **Dual-Pane Transfers**:
  - Copy, Move, or Sync between any pair of connected endpoints with drag & drop, real-time progress, speed (`MB/s`), ETA, pause/resume, cancel cleanup, and conflict resolution (`Replace`, `Keep Both`, `Skip`).

## Download Prebuilt Apps

From the **Releases** page:
- **macOS (Apple Silicon / macOS 14+)**: Download `UniBridge.app.zip`, unzip, drag `UniBridge.app` to `/Applications`, and launch from Applications, Spotlight, or your Dock.
- **Windows (Windows 10 / 11 x64)**: Download `UniBridge-Windows-x64.zip` (self-contained — no separate `.NET` install required), extract it, and run `UniBridge.exe`.

---

## Build from Source — macOS (macOS 14+, Apple Silicon / Homebrew)

### Prerequisites
```bash
brew install libmtp libimobiledevice
brew install --cask android-platform-tools
```

### Run Unit Tests
```bash
swift test --disable-index-store
```

### Build Self-Contained `.app` Bundle
```bash
./scripts/build_app.sh
```
Compiles the release binary, bundles `libmtp`, `libimobiledevice`, `libusb`, `libplist`, `openssl`, and `adb` inside `build/UniBridge.app`, generates `AppIcon.icns`, writes `Info.plist`, and ad-hoc signs the entire bundle.

### Install to `/Applications` & Pin to Dock
```bash
./scripts/install_to_dock.sh
```
Installs `UniBridge.app` into `/Applications/UniBridge.app`, registers it with LaunchServices, and pins it to your macOS Dock.

---

## Build from Source — Windows (Windows 10 / 11 x64, .NET 8 SDK)

### Run Unit Tests
```powershell
dotnet restore windows/UniBridge.sln
dotnet test windows/UniBridge.Tests/UniBridge.Tests.csproj --configuration Release --no-restore
```

### Publish Self-Contained Executable
```powershell
dotnet publish windows/UniBridge.App/UniBridge.App.csproj -c Release -r win-x64 --self-contained true -o publish/UniBridge
```
Automated Windows builds & release packaging run on every push to `main` via [windows-release.yml](.github/workflows/windows-release.yml).

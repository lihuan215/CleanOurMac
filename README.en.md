# CleanOurMac

<p align="center">
  <img src="docs/images/app-icon.png" width="128" alt="CleanOurMac App Icon">
</p>

<p align="center">
  Mac users have long suffered from a certain "Clean" utility. So I built my own:<br>
  a native macOS cleaner and system monitor for caches and junk, large files, duplicate files and similar photos, privacy traces, app uninstall, login items, extensions and disk space, with a standalone always-on menu bar status panel.
</p>

<p align="center">
  <a href="https://github.com/lihuan215/CleanOurMac/actions/workflows/ci.yml"><img src="https://github.com/lihuan215/CleanOurMac/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg" alt="License: GPL-3.0-or-later">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-purple.svg" alt="macOS 14.0+">
  <img src="https://img.shields.io/badge/SwiftUI-Swift%205-orange.svg" alt="SwiftUI">
  <a href="https://github.com/lihuan215/CleanOurMac/releases"><img src="https://img.shields.io/github/v/release/lihuan215/CleanOurMac" alt="Latest Release"></a>
</p>

[中文 README](README.md) · [Official Website](https://cleanourmac.viju.cn)

CleanOurMac is a native macOS 14+ utility written in SwiftUI (Universal: Apple Silicon & Intel). It is built around **local processing, Trash-first deletions, and layered safety checks**: personal files go to the Trash by default, while system-level cleanup requires administrator authorization with an explicit permanent-deletion warning.

> Licensed under **GPL-3.0-or-later**. Issues, PRs, cleanup rules and localization contributions are welcome.

---

## Screenshots

| Overview | Smart Scan |
| --- | --- |
| ![Overview](docs/images/dashboard.jpg) | ![Smart Scan](docs/images/smart-care.jpg) |

| System Junk | Privacy Cleanup |
| --- | --- |
| ![System Junk](docs/images/cleanup.jpg) | ![Privacy Cleanup](docs/images/privacy.jpg) |

| Disk Analysis | App Uninstaller |
| --- | --- |
| ![Disk Analysis](docs/images/space-lens.jpg) | ![App Uninstaller](docs/images/uninstaller.jpg) |

<p align="center">
  <img src="docs/images/status-panel.png" width="340" alt="Menu bar status panel"><br>
  <sub>Standalone menu bar status panel: health, protection, storage, memory, battery, CPU, network and connected devices</sub>
</p>

---

## Features

### Cleanup & Organization

- **Smart Scan**: one-pass check of system junk, privacy traces, large files and duplicates, with one-click cleanup of safe items
- **System Junk**: 14 built-in rules covering caches, logs, saved application state, sandbox caches, Trash, Xcode/developer caches, package manager caches (npm / pnpm / Cargo / Gradle), iOS backups and old files in Downloads (browser caches are covered by user caches and mail attachments have their own module; see [RULES.md](RULES.md))
- **Large Files**: scans Desktop, Downloads, Documents and media folders, sorted by size and category (thresholds 100 MB / 500 MB / 1 GB)
- **Duplicate Files**: size grouping → head/tail 4 KB pre-hash → full SHA-256, keeping the original file in each group
- **Similar Images**: Vision feature-print clustering, recommending the sharpest image per group (up to 600 images)
- **Privacy Cleanup**: Safari / Chrome / Edge / Brave / Firefox history and cookies; recent items; clipboard (browser caches are covered by the System Junk "User Caches" rule). Running browsers are skipped by default with a warning
- **Mail Attachments**: cleans downloaded mail attachment caches without touching message content
- **Disk Analysis**: treemap disk usage visualization with drill-down and move-to-Trash

### App & System Management

- **App Uninstaller**: removes the app bundle, leftovers, startup items; shared containers used by other apps are detected and unchecked by default
- **Orphaned leftovers scan**: matches by bundle id, signing Team, containers/scripts; "inferred by name" items carry a warning and require confirmation
- **App Updates**: checks App Store (iTunes Lookup) and Sparkle-fed apps; can trigger App Store updates in the background and track progress
- **Login Items**: manage login apps, LaunchAgents and LaunchDaemons (enable/disable/remove)
- **Extensions**: manage Finder, Safari, Quick Look and Spotlight extensions via `pluginkit`
- **Maintenance**: flush DNS cache, rebuild Launch Services, thin local Time Machine snapshots, rebuild Spotlight index, run periodic scripts, verify the startup disk
- **System Status**: live CPU, memory, compressed memory / swap, network, disk, battery and load average, plus a hardware diagnostics card that reads NVMe SMART health and temperature, Apple Silicon CPU / battery temperatures, and releases purgeable memory on demand
- **Activity Log**: keeps up to 300 cleanup/uninstall/maintenance records; uninstall records can restore Trashed items to their original paths

### Experience & Safety

- **Standalone menu bar status panel**: provided by an embedded helper process (nothing extra to install) that stays in the menu bar after quitting the main app:
  - **Mac Health**: local rule-based score (disk space, disk life, memory pressure, battery health, uptime, thermal pressure, Full Disk Access) with expandable factors
  - **Protection**: system XProtect definition version and Full Disk Access status
  - **Storage**: startup disk usage, Trash size with one-click empty, built-in NVMe SSD SMART life / temperature / bytes written / power-on hours
  - **Memory**: system / apps / available allocation bar, pressure, swap, compressed memory, top memory apps (quit), and one-click release of purgeable memory
  - **Battery**: charging state and remaining time, health, cycle count, battery temperature, high-energy apps (quit)
  - **CPU**: live load chart, average / peak temperature, thermal pressure, uptime, top CPU apps (quit)
  - **Network**: SSID, security protocol, VPN, connection duration, live upload / download rate and system `networkQuality` speed test
  - **Connected Devices**: external volumes, external displays, Bluetooth devices and AirPods battery levels (below 20% highlighted in red)
  - **Recommendations**: oversized Trash, high memory pressure, low disk space, long uptime and more, each dismissible for 30 days
  - Sampling only runs while the panel is open; all polling stops when it closes
- **Scheduled cleanup**: runs a daily silent quick clean of safe rules via LaunchAgent (enabled when the app is in `/Applications`)
- **Confirm before clean**, **exclusions** (folders and rules), and **Simplified Chinese / English UI**
- **Self-update**: Sparkle 2 with Ed25519 signature verification
- See "Safety" below and [SAFETY.md](SAFETY.md)

---

## Safety

Every deletion goes through `Cleaner` → `DeletionGuard`:

- **Personal files go to the Trash first** and can be restored; items already in the Trash are removed directly
- **System-level paths** (e.g. `/Library` caches/leftovers) require administrator authorization; both the UI and authorization prompt clearly warn that deletion is permanent
- **Path validation**: rejects `..`, double slashes, control characters and relative paths; resolves parent symlinks to prevent escape; whitelisted roots themselves are never deleted
- **Protected locations**: home directory, critical system paths, MobileSync backups, Apple container roots, Photos library and Music/TV media libraries
- **Scan protections**: skips media libraries, symlinks and user exclusions; 6s per-entry and 45s per-rule timeouts
- **Update verification**: CleanOurMac updates are Ed25519-verified via Sparkle; direct downloads for third-party app updates require HTTPS and a valid signature with the app's public key, otherwise the link opens in the browser
- **Privacy**: no telemetry, no uploads; see [PRIVACY.md](PRIVACY.md)

Details on deletion boundaries and uninstall flow: [SAFETY.md](SAFETY.md) and [ARCHITECTURE.md](ARCHITECTURE.md).

---

## Requirements & Permissions

- macOS 14.0 or later, Universal (Apple Silicon / Intel)
- Permissions are requested on demand:

| Permission | Purpose | Required? |
| --- | --- | --- |
| Full Disk Access | Read/clean mail attachments, Safari data, sandbox containers of other apps | Optional; protected locations are skipped otherwise |
| Administrator authorization (per action) | Clean `/Library` caches/leftovers, remove system-level services and saved Wi-Fi networks | Prompted as needed |
| Automation (System Events) | Read/manage login apps | Optional |
| Accessibility | Click "Update" on the App Store updates page | On by default, can be disabled in Settings; clicking update triggers the macOS Accessibility permission prompt and requires a restart to take effect; when off, only opens the App Store updates page for manual confirmation |
| Photos library | Scan the Photos library for similar photos; deletion requires system confirmation and goes to Recently Deleted | Optional, only for Photos library similar-photo scanning |

---

## Download & Install

Download the latest `CleanOurMac-<version>.dmg` from the [Official Website](https://cleanourmac.viju.cn/#download) or [GitHub Releases](https://github.com/lihuan215/CleanOurMac/releases), open it and drag `CleanOurMac.app` into Applications. Website downloads are accelerated by Aliyun OSS.

### First launch of an unnotarized app (important)

Release builds are **ad-hoc signed and not notarized by Apple**, so Gatekeeper will block the first launch after downloading. This is expected:

1. Right-click `CleanOurMac.app` in Finder → **Open**, or simply try double-clicking once
2. If macOS says the developer cannot be verified, open **System Settings → Privacy & Security**, find the blocked app notice under Security, and click **Open Anyway**
3. Confirm with your login password; subsequent launches work normally

> Homebrew Cask installs of an unnotarized build require `--no-quarantine`. No official cask is published yet; see the reserved section in [RELEASE.md](RELEASE.md).

---

## Build from Source

Requirements: [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) and Xcode 16+ (macOS 14+ SDK).

```bash
git clone https://github.com/lihuan215/CleanOurMac.git
cd CleanOurMac
xcodegen generate
open CleanOurMac.xcodeproj
```

Run the `CleanOurMac` scheme in Xcode. The project uses **ad-hoc signing** by default (`CODE_SIGN_IDENTITY = "-"`), so no Apple Developer certificate is needed. `CleanOurMac.xcodeproj/` is generated from `project.yml` and is not tracked.

Command line tests and Release build:

```bash
xcodebuild -project CleanOurMac.xcodeproj -scheme CleanOurMac \
  -configuration Debug -derivedDataPath build/DerivedData \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY="-" test

xcodebuild -project CleanOurMac.xcodeproj -scheme CleanOurMac \
  -configuration Release -derivedDataPath build/DerivedData \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY="-" build
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for details.

---

## Contributing

- Bug reports / feature requests: use the [Issues](https://github.com/lihuan215/CleanOurMac/issues) templates
- Questions & ideas: [Discussions](https://github.com/lihuan215/CleanOurMac/discussions)
- **Security vulnerabilities or data-loss issues**: report privately per [SECURITY.md](SECURITY.md); do not disclose details in public issues
- Adding cleanup rules: see [RULES.md](RULES.md)
- Architecture & deletion safety: [ARCHITECTURE.md](ARCHITECTURE.md), [SAFETY.md](SAFETY.md)
- Localization: see [CONTRIBUTING.md](CONTRIBUTING.md)
- Code of conduct: [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)
- Releases: [RELEASE.md](RELEASE.md) · Changes: [CHANGELOG.md](CHANGELOG.md)

---

## Known Limitations

- Release builds are not notarized; first launch requires "Open Anyway" under Privacy & Security
- Sparkle auto-update relies on `appcast.xml` and the DMG published with each GitHub Release
- Scheduled cleanup only works when the app is located at `/Applications/CleanOurMac.app`
- Similar images analyzes at most 600 images per run; large/duplicate scans only cover common user folders
- Administrator-level system cleanup is permanent and cannot be restored from the Trash
- The status panel's disk health only supports built-in Apple NVMe SSDs; CPU temperature depends on Apple Silicon HID sensors and shows "Unavailable" when no matching sensors exist; without Location permission the Wi-Fi name shows as needing permission; network speed test runs only when clicked and uses the system `networkQuality` service

---

## Acknowledgements

- [Sparkle](https://github.com/sparkle-project/Sparkle) — app update framework (MIT License); full notice in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
- Hardware diagnostics and the standalone menu bar helper were implemented natively with reference to [disk-health](https://github.com/editwe/disk-health), [Stats](https://github.com/exelban/stats), [FreeRAMMac](https://github.com/RobiiAragon/FreeRAMMac) and [MacSai](https://github.com/iliyami/MacSai). None of these tools need to be installed; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
- Built with SwiftUI, AppKit, Vision, ImageIO, IOKit, ServiceManagement, UserNotifications and other system frameworks

## License

CleanOurMac is licensed under **GNU General Public License v3.0 or later (GPL-3.0-or-later)**.

Copyright (C) 2026 [lihuan215](https://github.com/lihuan215)

This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. See [LICENSE](LICENSE). When distributing, keep [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Maintainer: lihuan215 · Email: [lihuan_215@hotmail.com](mailto:lihuan_215@hotmail.com)

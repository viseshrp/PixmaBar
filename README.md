# PixmaBar

[![CI (macOS)](https://github.com/viseshrp/PixmaBar/actions/workflows/ci.yml/badge.svg)](https://github.com/viseshrp/PixmaBar/actions/workflows/ci.yml)
[![Release (macOS)](https://github.com/viseshrp/PixmaBar/actions/workflows/release.yml/badge.svg)](https://github.com/viseshrp/PixmaBar/actions/workflows/release.yml)
![Platform: macOS 15+](https://img.shields.io/badge/platform-macOS%2015%2B-000000?logo=apple)
![License: MIT](https://img.shields.io/badge/license-MIT-blue)

A native, clean-room, driverless **macOS** menu bar & Studio control center for the **Canon PIXMA MX490 series**, inspired by [`steipete/CodexBar`](https://github.com/steipete/CodexBar).

> **macOS Only:** Built natively with Swift 6, SwiftUI, AppKit, Network.framework, CoreImage, and PDFKit for **macOS 15 (Sequoia) and later** (Apple Silicon & Intel Universal builds via GitHub Releases).

## Features

- **Menu Bar Live Monitor:** Programmatic Retina menu bar icon with real-time tri-color (`CL-246`) and black (`PG-245`) ink micro-bars (or a clean single black ink bar in **Black & White Only Mode**), plus a responsive frosted-glass popover with pinned header/footer, live ink levels, inline clickable diagnostics, recent jobs, and quick Print/Scan launchers.
- **Black & White Only Mode:** One-click switch (in the Menu Bar popup, Overview, Print Studio, and Settings) that locks both PixmaBar printing and your macOS `⌘P` CUPS queue (`ColorModel=Gray`, `print-color-mode=monochrome`, Plain Paper) to `PG-245` Black ink, disables Photo Paper/Borderless color triggers, and silences empty `CL-246` Color warnings while keeping real Black ink / cover / jam alerts active.
- **Real-Time 3-Layer Live Telemetry:**
  1. **WS-Eventing Push (`DeliveryModes/Push`)** on `/wsd/printservice.cgi` and `/wsd/scanservice.cgi` via a local `NWListener` callback server.
  2. **2.5s Canon BJNP UDP (`8611`) `0x20` Heartbeat** decoding physical cartridge part numbers (`CL-246`, `PG-245`), cartridge health (`SET`/`LOW`/`LLOW`), warning codes (`DWS`), and cover state (`DOC`).
  3. **Live IPP/2.0 & Remote UI Status Pulses** with clickable status/attention badges that explain the exact issue and deep-link straight to the fix.
- **Direct Printing (`IPP/2.0` + Bit-Exact `UNIRAST` / `JPEG`):** Drag-and-drop PDFs, images, or text with live WYSIWYG paper/margin preview, 600 DPI Apple Raster (`image/urf`) encoding, reverse face-up output order, **non-destructive Preflight Dry-Run**, and a **mandatory explicit Print Confirmation modal** (zero accidental printing).
- **Driverless Scanning (`WSD Scan` SOAP + MTOM):** Flatbed (Platen) & multi-page Auto Document Feeder (ADF) at 150 / 300 / 600 DPI with zero Canon ICA drivers required, plus live `CoreImage` editing (Color / Grayscale / Document B&W, brightness, contrast, rotation) and multi-page PDF / JPEG / PNG / TIFF export.
- **Usage & Ink Analytics Tab (Native Swift Charts):** Persistent local telemetry & job history store (`UsageHistoryStore`) with automatic macOS CUPS `⌘P` completed-job import, interactive hoverable temporal graphs for **Black (`PG-245`) & Color (`CL-246`) ink levels over time**, stacked **Print Volume / Estimated Ink Burn / Data (MB)** over time (`24H` / `7D` / `30D` / `All` + `Color & B&W` / `B&W` / `Color` filters), **Color vs. B&W Donut Split**, day-of-week cadence, top apps & paper sizes, Wi-Fi signal sparkline, scan/maintenance summaries, and CSV/JSON export.
- **Complete Native Remote UI (`/rui/*.cgi`) Replication:** Full **Maintenance** tab over HTTPS Basic Auth (`ADMIN`) with macOS Keychain support: Wi-Fi/LAN metrics, Quiet Mode (Off / Always On / Scheduled), Auto Power Off/On, Custom Hardware Settings, all 8 confirmation-gated Print Head & Paper Maintenance jobs, plus (behind the `Advanced` toggle) AirPrint/Bonjour, DNS & HTTP Proxy, Admin Password, SSL/TLS Certificate & CSR generator, Firmware Server Check/OTA Install, LAN Restart, Error Recovery, and Cloud Registrations.
- **Advanced Protocol Inspector (Hidden Behind `Advanced` Toggle):** Raw BJNP `BSCCe` / IVEC XML, searchable IPP attributes, WSD Print v2.0 `PrintDeviceCapabilities` & Privet JSON, live protocol traffic log, IPP Identify-Printer (Flash LED / Play Beep), and macOS CUPS AirPrint queue bridge.
- **Companion CLI (`pixmabar`):** `pixmabar discover`, `pixmabar status [host]`, `pixmabar validate [host]`, `pixmabar rui [host]`, and `pixmabar rui-test [host]`.

## Install (macOS Only)

### Option 1: Download from GitHub Releases
1. Open [**Releases**](https://github.com/viseshrp/PixmaBar/releases) and download `PixmaBar-vX.Y.Z-macOS-universal.dmg` (or `.zip`).
2. Drag **`PixmaBar.app`** into `/Applications`.
3. Because community GitHub builds are ad-hoc signed (not Apple notarized), if macOS Gatekeeper warns on first open, clear the quarantine attribute once:
   ```bash
   xattr -dr com.apple.quarantine /Applications/PixmaBar.app
   ```
4. Launch **PixmaBar** and click **Allow** when macOS asks for Local Network access (or enable **PixmaBar** in **System Settings → Privacy & Security → Local Network**).

Optional CLI install from the release tarball:
```bash
tar -xzf pixmabar-cli-vX.Y.Z-macOS-universal.tar.gz
install -m 755 pixmabar ~/.local/bin/pixmabar
```

### Option 2: Build & Install from Source
Requires macOS 15+ and Swift 6 (Xcode 16+ or Apple Command Line Tools):

```bash
git clone https://github.com/viseshrp/PixmaBar.git
cd PixmaBar
make test     # Run offline Swift Testing unit suite (zero ink/paper)
make install  # Build release PixmaBar.app + pixmabar CLI and install to /Applications & ~/.local/bin
```

## CI/CD & GitHub-Only Releases (macOS Only)

All automation runs exclusively on GitHub Actions **`macos-15`** runners (no Linux or Windows targets):

- **CI ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)):** Runs on every push to `main` and every pull request — executes the full Swift Testing suite, packages `PixmaBar.app` + `pixmabar`, validates `Info.plist`, AppKit linkage, and strict `codesign --verify --deep --strict`, and uploads a testable macOS build artifact.
- **GitHub Releases ([`.github/workflows/release.yml`](.github/workflows/release.yml)):** Publishes **macOS Universal (`arm64` + `x86_64`)** `.dmg`, `.zip`, CLI `.tar.gz`, and `SHA256SUMS.txt` directly to **GitHub Releases** via either:
  - Pushing a version tag: `git tag -a v1.0.0 -m "Release v1.0.0" && git push origin v1.0.0`
  - Running **Actions → Release (macOS) → Run workflow** manually in the GitHub UI with a version number (e.g., `1.0.0`).

## License

[MIT](LICENSE)

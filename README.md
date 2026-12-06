# Epson WorkForce DS-785W for Mac

[한국어](README.KO.md) · [Download](https://github.com/hwisu/DS-785W/releases)

A standalone macOS scanning app (**DS-785W Studio**) and command-line driver
(`ds785w`) for the **Epson WorkForce DS-785W** duplex ADF scanner. Works over
both USB and Wi-Fi with **zero Epson Scan 2 or vendor driver software
installed**. This is an independent open-source project (MIT License) and is
not affiliated with Seiko Epson Corporation.

## 1. Install

1. Download `DS-785W-<version>.pkg` from
   [Releases](https://github.com/hwisu/DS-785W/releases).
2. Open the `.pkg` installer. The installer automatically displays in **Korean**
   on Korean macOS and **English** on English macOS.
3. Follow the installer to install **DS-785W Studio.app** into `/Applications`
   and (optionally) `ds785w` into `/usr/local/bin`.
4. Launch **DS-785W Studio** from Applications or Spotlight.

**Security notes — please read before installing**

- The installer is **unsigned** (no paid Developer ID certificate). macOS
  Gatekeeper may block a normal double-click because it cannot verify the
  developer. Download only from this repository's Releases and proceed only if
  you trust the project. Do not disable Gatekeeper globally.
- To install when macOS prompts: **right-click the `.pkg` → Open**, or run in
  Terminal:
  ```sh
  sudo installer -pkg ~/Downloads/DS-785W-1.3.0.pkg -target /
  ```
- No background daemons, login items, or kernel extensions are installed.

## 2. Features

- **100% Standalone USB & Wi-Fi Driver:** Talks directly to the DS-785W over
  IOKit USB (`0x04B8:0x01A3`), native ESC/I-2 over TCP 1865 (`ISPacket` with
  TLS/plain fallback), and Wi-Fi AirScan (`eSCL`). Works cleanly even if all
  Epson apps and frameworks are deleted from your Mac.
- **Two Streamlined Modes with Sensible Defaults:**
  - **300 dpi 고속 (Fast — Default):** Hardware JPEG Q=90 with 3-way automatic
    per-page color separation (Color / Grayscale / 1-bit lossless B&W), lossless
    JPEG Huffman optimization (`maxDiff = 0`), automatic blank-page skip,
    Korean+English Apple Vision OCR searchable PDF, smart document filenames,
    and automatic Finder reveal.
  - **600 dpi 고급 (High Quality — Optical Max):** True 600 dpi high-quality
    capture (JPEG Q=98, gamma 1.8, factory sRGB color matrix) + Mac optical ISP (2D Retinex
    illumination normalization, self-guided denoising, Polesel cubic adaptive
    sharpening, 4-edge sub-pixel deskew, 3-way automatic Color / Grayscale /
    1-bit lossless `/FlateDecode` separation, calibrated JPEG quantization, and
    Apple Vision Korean/English OCR).
- **Reactive Typography, Full Image Optimization & Live 1:1 Before/After Preview:**
  - Fonts, spacing, column proportions, and the before/after preview scale
    reactively with window size from compact single-column (`400×500`) to wide
    desktop layouts (`1560×1080+`).
  - Document presets (`원본`, `텍스트`, `텍스트+사진`, `사진`, `서식`) with
    recommended indicators, 1-click quick save folders (`문서/Scans`, `데스크톱`,
    `다운로드`), background removal (`끔 / 표준 / 높음`, preserving light-gray
    textbook diagram boxes and colored chapter banners), text enhancement,
    deskew, auto-rotation, color dropout/enhancement, descreening, punch-hole
    removal, edge fill, blank-page sensitivity, and tone sliders.
  - Built-in before/after preview rendered by the exact scan pipeline, with
    **Full Page / 1:1 Text & Bleed / 1:1 Diagram & Halftone** zoom, a pure
    `#FFFFFF` white reference frame, and live pixel measurements.
- **Native USB & Wi-Fi Push Scan with Hardened Private-LAN Security:**
  Press the scanner's physical touchscreen Scan button over USB (`SRDY #ON` +
  USB Interrupt IN) or Wi-Fi (UDP/TCP 2968 bound strictly to private/link-local
  subnets, never public WAN interfaces, with ESC/I-2 hardware identity
  verification and automatic last-used preset tracking).
- **Adaptive Wi-Fi Transfer & Multi-Format Output:** Dynamically tunes Wi-Fi
  buffer size (`#BSZ`), polling cadence, and 600 dpi hardware JPEG quality to
  match live network speed; supports **Searchable PDF**, **PNG folder**, **JPEG
  folder**, and **Multi-page TIFF** outputs plus optional menu-bar / background
  `LaunchAgent` residency (`ds785w agent install`).
- **Visual Before/After Guides & 3-Layer Modular Architecture:** Plain-Korean
  settings & hardware register guides with live pixel before/after previews,
  interactive mechanical offset & glass-dirt diagrams, and clickable value
  presets; cleanly separated into `ScannerDriverKit` (pure `AppKit`-free driver
  with multi-model registry & streaming eSCL), `DocumentScanPipeline` (ISP,
  Vision OCR, exporters), and `DS785WCore` / `DS785WStudio`.
- **Hardware Maintenance & Counters:** Read roller kit counts, jam counts,
  top/drive offsets, sleep/power-off timers, glass dirt sensitivity, and run
  hardware cleaning/calibration directly from the Device Settings sheet or CLI.

## 3. Command-Line Tool (`ds785w`)

`ds785w` is installed to `/usr/local/bin/ds785w` by the `.pkg` installer, bundled
inside `DS-785W Studio.app/Contents/MacOS/ds785w`, and can also be linked into
your user `PATH` directly from the app menu (**메뉴 → 터미널 도구(ds785w) PATH 등록**).

```sh
# Sensible default scan (300 dpi duplex, 3-way auto color, blank skip, Korean/English OCR PDF)
ds785w scan

# Quick mode shortcuts & exact output PDF path
ds785w fast -o ~/Desktop/receipt.pdf
ds785w hq   -o ~/Desktop/book.pdf --punch-holes --auto-rotate

# Forms / B&W / red color dropout / JSON output for scripting
ds785w scan --color gray --dropout red --bg-removal standard -o ~/Desktop/form.pdf --json

# Offline convert & enhance existing images or PDFs into searchable PDFs
ds785w convert scan1.png scan2.png -o ~/Desktop/combined.pdf --bg-removal standard
ds785w convert old_scan.pdf -o ~/Desktop/clean_ocr.pdf --bg-removal high --auto-rotate

# Device discovery, status, counters & hardware maintenance
ds785w discover --json
ds785w status
ds785w clean
ds785w --help
```

## 4. Compatibility

- macOS 13.0 (Ventura) or later
- Universal binary (**Apple Silicon `arm64` + Intel `x86_64`**)
- Designed and tested with the **Epson WorkForce DS-785W** (`USB 04B8:01A3` and
  Wi-Fi ESC/I-2 / eSCL)

## 5. Build from Source & Uninstall

```sh
# Run unit tests
make test

# Build release app & CLI
make build

# Build universal bilingual .pkg installer (outputs build/DS-785W-1.3.0.pkg)
make pkg

# Install or uninstall locally
sudo ./install.sh
sudo ./uninstall.sh
```

## License

MIT License — see [LICENSE](LICENSE).

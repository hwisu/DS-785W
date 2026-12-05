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
  sudo installer -pkg ~/Downloads/DS-785W-1.0.0.pkg -target /
  ```
- No background daemons, login items, or kernel extensions are installed.

## 2. Features

- **100% Standalone USB & Wi-Fi Driver:** Talks directly to the DS-785W over
  IOKit USB (`0x04B8:0x01A3`), native ESC/I-2 over TCP 1865 (`ISPacket` with
  TLS/plain fallback), and Wi-Fi AirScan (`eSCL`). Works cleanly even if all
  Epson apps and frameworks are deleted from your Mac.
- **Two Streamlined Modes:**
  - **300 dpi 고속 (Fast):** Hardware JPEG zero-redecode passthrough with
    lossless JPEG Huffman optimization (`maxDiff = 0`), finishing PDF assembly
    in milliseconds.
  - **1200 dpi 고급 (High Quality):** 600 dpi lossless RAW capture with
    calibrated sRGB gamma 2.2 + Mac optical ISP (2D Retinex illumination
    normalization, self-guided denoising, Polesel cubic adaptive sharpening,
    4-edge sub-pixel deskew, 600 → 1200 dpi Lanczos-5 upscaling, 1-bit lossless
    `/FlateDecode` monochrome PDF, and Apple Vision Korean/English OCR).
- **Full Image Optimization Parity & Live 1:1 Before/After Preview:**
  - Document presets (`원본`, `텍스트`, `텍스트+사진`, `사진`, `서식`),
    background removal (`끔 / 표준 / 높음`, preserving light-gray textbook
    diagram boxes and colored chapter banners), text enhancement, deskew,
    auto-rotation, color dropout/enhancement, descreening, punch-hole removal,
    edge fill, blank-page sensitivity, and tone sliders.
  - Built-in before/after preview rendered by the exact scan pipeline, with
    **Full Page / 1:1 Text & Bleed / 1:1 Diagram & Halftone** zoom, a pure
    `#FFFFFF` white reference frame, and live pixel measurements.
- **Hardware Maintenance & Counters:** Read roller kit counts, jam counts,
  top/drive offsets, sleep/power-off timers, glass dirt sensitivity, and run
  hardware cleaning/calibration directly from the Device Settings sheet or CLI.

## 3. Command-Line Tool (`ds785w`)

```sh
ds785w discover
ds785w status
ds785w scan --preset fast-300
ds785w scan --preset hq-1200 --out ~/Desktop
ds785w scan --ip 192.0.2.25 --preset hq-1200 --duplex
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

# Build universal bilingual .pkg installer (outputs build/DS-785W-1.0.0.pkg)
make pkg

# Install or uninstall locally
sudo ./install.sh
sudo ./uninstall.sh
```

## License

MIT License — see [LICENSE](LICENSE).

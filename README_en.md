# HDRViewer for Mac

**Language:** [简体中文](README.md) · English

A native macOS HDR image viewer — **reads every format, adds HDR to SDR automatically, and displays at true brightness**.

Every image enters a linear BT.2020 (`extendedLinearITUR_2020`) floating-point working space. Gain-map compositing, SDR→HDR and tone mapping then write to an `rgba16Float` `CAMetalLayer` for the system EDR compositor.

**Download:** [Releases](../../releases) **Docs:** [DOCS.md](DOCS.md) · [Technical design](HDR_VIEWER_DESIGN.md) · [SDR→HDR approach](SDR_TO_HDR_PLAN.md) · [GMNet spike](SDR_TO_HDR_SPIKE.md) · [HDR primer](HDR_IMAGE_TUTORIAL.md)

**Quick links:** [Highlights](#highlights) · [Screenshots](#screenshots) · [Installation](#installation) · [Usage](#usage) · [Format support](#format-support) · [Build from source](#build-from-source) · [Known limitations](#known-limitations)

## Highlights

### Every HDR format

- **Stills**: HEIC / HEIF, AVIF, JPEG XL, JPEG (incl. Ultra HDR), PNG, TIFF, OpenEXR, Radiance HDR, JPEG 2000, and RAW (DNG / ARW / CR2 / CR3 / NEF / RAF / ORF / RW2 and more).
- **HDR metadata**: ISO 21496-1 gain maps are composited automatically; PQ, HLG, Display P3, Adobe RGB and scene-linear content pass through untouched; 8/16-bit and 32-bit float are supported with no early gamut clipping.
- **Animation and multi-frame**: HEICS, animated AVIF / WebP, GIF, APNG, multi-page TIFF, animated JXL.

### SDR → HDR, automatic

- The built-in local Core ML **GMNet** (`G_realworld`) generates a single-channel gain map in one inference pass — fully offline, nothing uploaded or written to disk.
- Eleven strength steps (0–100%, default 50%); changing strength only updates the shader uniform, without running inference again.
- Native HDR images (content headroom > 1.01) hide the strength controls; only SDR stills take the AI path.
- The toggle persists across launches; when on, already decoded neighbouring images generate gain maps in a low-priority background queue.
- A progress capsule appears over the image while inference runs, visible in Zen mode and full screen too.
- The 2048 tier measures about 0.6–0.9 s end to end on an M2 Max, varying with load and thermal state.

### True HDR display

- Output follows the image's **true content headroom**: SDR displays automatically receive luminance-domain tone mapping, while HDR displays hand off to EDR.
- The inspector's headroom gauge shares one scale — the blue bar is highlight headroom, the green vertical marker is the display's current range; exceeding it shows “HDR highlights compressed”.
- The HUD shows content/display headroom, display brightness level, color space, source/decoded bit depth, gain-map parameters and inference time.
- Two-stage decoding for large images: a proxy with a long edge of at most 4096 appears first, then full resolution replaces it at 1:1 or 100% zoom while preserving zoom and pan.

### Browsing and slideshow

- A recursive directory tree, single-image preview, floating filmstrip and right-hand inspector stay in sync.
- The grid offers flat / year / month grouping, per-group collapse, trackpad pinch to change granularity, live filename filtering, five sort keys, both directions, and multi-select with batch deletion.
- Each folder remembers its last viewed image across sessions; renames are followed by file identity.
- **Slideshow**: order / shuffle, include subfolders, custom interval and transition, optional immersive mode (full screen + Zen). `P` starts / resumes / stops with the saved settings; the playback bar auto-hides after 3 seconds; when the next image or its AI HDR data is not ready, the switch waits briefly instead of flashing.
- Animation playback, folder search, Finder extension context menu, drag-and-drop opening; Chinese/English and light/dark appearance follow the system, `F` enters Zen mode.
- **Multiple windows**: one window opens by default; “File → New Window” (`Cmd+N`) creates a blank window and “Close Window” (`Cmd+W`) closes the current one. Each window browses its own folder independently, while menus and shortcuts act on the current window; the “Window” menu manages open windows.

### Editing and export

- Exposure, contrast, highlights, shadows, whites and blacks apply to the render in real time; adjustments are persisted by image identity and restored after relaunch.
- Double-click an adjustment name to reset it, hover and press ↑/↓ to fine-tune (hold Shift to accelerate), or type exact values.
- `Cmd+S` saves HDR PNG (16-bit BT.2020 PQ), SDR PNG or SDR JPEG with the current gain map, strength and adjustments.
- “Save As and Delete Original…” asks for a second confirmation after the copy is written, then moves the original to the Trash.
- The context menu copies the current render, file URL, filename / path, reveals in Finder and moves to Trash; failed decodes can be retried directly.

## Screenshots

[![HDRViewer for Mac promo video](docs/video/poster_en.jpg)](docs/video/HDRViewer-for-Mac-promo_en.mp4)

**Promo video:** [Watch the 45-second English promo](docs/video/HDRViewer-for-Mac-promo_en.mp4)

### Single-image view

![HDRViewer for Mac single-image view](docs/images/loupe.png)

*Directory tree, preview, filmstrip and inspector; when content headroom exceeds the display range, the gauge warns that highlights are being compressed.*

### Grid view

![HDRViewer for Mac grid view](docs/images/grid.png)

*Thumbnail grid with filename filtering, sorting and grouping. Screenshot uses the `Tests/Fixtures/Sample` images.*

## Installation

Requires **macOS 15.0 or later** on **Apple Silicon** (the current Release is arm64).

1. Download `HDRViewer-for-Mac-<version>-macos15-arm64.zip` from [Releases](../../releases).
2. Unzip it and drag `HDRViewer for Mac.app` into `/Applications`.
3. The app is ad-hoc signed, so Gatekeeper blocks the first launch: click “Open Anyway” at the bottom of “System Settings → Privacy & Security”, or run:

   ```bash
   xattr -dr com.apple.quarantine "/Applications/HDRViewer for Mac.app"
   ```

4. Optional Finder integration: open “Settings → Finder Extension…” and enable **HDRViewer for Mac Finder**, then right-click a folder or the background of a Finder window to open it in HDRViewer. If the item does not appear, keep only the copy in `/Applications`, relaunch it, run `killall Finder`, then turn the extension off and on in System Settings (macOS caches the old registration).

The archive includes `LICENSE`, `NOTICE`, `THIRD_PARTY_NOTICES.md` and the `Licenses/` directory.

## Usage

### Open and navigate

| Action | How |
|---|---|
| Open a folder | `Cmd+O`, or menu “File → Open Folder…” |
| New / close window | `Cmd+N` for a new window; `Cmd+W` closes the current window |
| Switch / manage windows | The “Window” menu lists open windows and offers Minimize, Zoom and Bring All to Front |
| Open a single image | Finder right-click → “Open With → HDRViewer for Mac”; lists the parent folder and selects the image |
| Drag to open | Drag a folder or image onto the window or the Dock icon |
| Command line | `open -b com.yunlu.HDRViewer ~/Pictures`, or point it at a single image |
| Finder context menu | After enabling the Finder extension, right-click a folder or the background |
| Previous / next image | `←` / `→`, or `Cmd+[` / `Cmd+]` |
| First / last image | `Home` / `End`, or `Cmd+←` / `Cmd+→` |
| Toggle single-image / grid | `E` / `G` |
| Grid navigation | Arrow keys (each section moves independently in grouped mode); Return / Esc returns to single image; double-click opens |
| Grid multi-select | ⌘-click to add or remove, ⇧-click to select a range, ⌘A to select all; ⌘⌫ or the “Move to Trash” context menu deletes them together |
| Find / filter | `Cmd+F`: filename filtering in the grid, folder search in single-image mode |
| Folder navigation | `⌥↑` / `⌥↓`, or click the directory tree |
| Rescan | `Cmd+R` |
| Animation playback | Space to play/pause, `,` / `.` for previous/next frame |

### Display and layout

| Action | How |
|---|---|
| Zoom / pan / reset | Scroll or pinch / drag; double-click returns to Fit when zoomed, otherwise toggles Fit ↔ 1:1 |
| Zoom fit | Menu “View → Zoom Fit”: Fit to Window / 1:1 / Fill |
| Background and thumbnails | Menu “View → Background Style / Thumbnail Size” |
| Grid grouping and sorting | “All / Year / Month” and the sort control at the top of the grid, or trackpad pinch; single-image sorting sits at the right of the filmstrip header |
| Grid filtering | Filter field at the top of the grid, filtering by filename as you type |
| Folder sidebar | `Ctrl+Cmd+S`, toolbar button or the “View” menu |
| Inspector | Toolbar button or “View → Show Inspector”; when collapsed, drag it out from the right window edge |
| HUD | `Cmd+D` |
| Zen mode | `F`: hides both sidebars, toolbar, filmstrip and HUD, with the preview filling the window |
| Appearance | Menu “Settings → Appearance”: Follow System / Light / Dark |

### Slideshow, editing and saving

| Action | How |
|---|---|
| Slideshow setup | Toolbar “Slideshow…”: order / shuffle, subfolders, interval, transition, immersive mode |
| Slideshow control | `P` starts / resumes / stops; the floating bar offers previous / pause / next / stop; Space pauses / resumes |
| Adjustments | Inspector “Adjustments”: exposure / contrast / highlights / shadows / whites / blacks |
| Reset / fine-tune | Double-click a name to reset; hover and press ↑/↓ (hold Shift to accelerate); numeric fields accept direct input |
| Save | `Cmd+S` or right-click “Save As…”: HDR PNG (16-bit BT.2020 PQ), SDR PNG, SDR JPEG |
| Save and delete the original | Right-click / File menu “Save As and Delete Original…”, with a second confirmation after saving |
| File actions | Right-click to copy image / file URL, copy filename / path, reveal in Finder, move to Trash |
| Cache settings | “Settings → Memory Cache Limit / Prefetch and Memory Pressure / Decoding” |

## Format support

| Format | Decode path | HDR |
|---|---|---|
| HEIC / HEIF | ImageIO | ISO 21496-1 gain map self-compositing; can fall back to system HDR decoding |
| AVIF | ImageIO | Same as above |
| JPEG XL | libjxl (preserves original encoding) | PQ / HLG enters the pipeline as-is |
| JPEG | ImageIO; Ultra HDR via libultrahdr | Ultra HDR gain map |
| PNG | ImageIO | 8 / 16-bit |
| TIFF | ImageIO | Includes 32-bit float |
| OpenEXR | ImageIO | 32-bit float; headroom estimated from peak values |
| Radiance HDR | ImageIO | RGBE |
| JPEG 2000 | ImageIO | 8 / 16-bit read |
| RAW | `CIRAWFilter` | DNG / ARW / CR2 / CR3 / NEF / RAF / ORF / RW2 and others |

Animation and multi-frame: HEICS, animated AVIF / WebP, GIF, APNG, multi-page TIFF, animated JXL. PFM and DPX / Cineon are not supported yet.

## Build from source

Requirements: Xcode 16+ (macOS 15 SDK), [XcodeGen](https://github.com/yonaskolb/XcodeGen), CMake / Ninja / pkg-config.

```bash
brew install xcodegen cmake ninja pkg-config
git clone <this repo> && cd hdrviewer_mac
./scripts/build-deps.sh   # builds libjxl / brotli / highway / lcms / libjpeg-turbo + libultrahdr
xcodegen generate
open HDRViewer.xcodeproj
```

The first run of `build-deps.sh` clones vcpkg and builds the dependencies from source; the output lives in `vendor/` and is git-ignored. Python is not required for normal builds; both SDR→HDR models are included under `HDRViewer/Resources/` (2048 and 1024 tiers).

```bash
# Debug build
xcodebuild -project HDRViewer.xcodeproj -scheme HDRViewer -configuration Debug build

# Tests (192)
xcodebuild test -project HDRViewer.xcodeproj -scheme HDRViewer -derivedDataPath build

# Release package
./scripts/package-release.sh              # dist/HDRViewer-for-Mac-<version>-macos15-arm64.zip
VERSION=0.2 ./scripts/package-release.sh  # override the version
```

To regenerate the GMNet models, run the exporter in a Python environment with `torch` / `coremltools` (use `--size 1024` and output `GMNet1024.mlpackage` for the 1024 tier):

```bash
python3 scripts/gmnet_export.py \
  --gmnet-root /path/to/GMNet_git/codes \
  --checkpoint /path/to/GMNet_git/checkpoints/G_realworld.pth \
  --size 2048 \
  --output HDRViewer/Resources/GMNet.mlpackage
```

Test media is generated at runtime; the repository contains 24 baseline fixtures and eight screenshot samples. Real RAW media can be pointed at with `HDRVIEWER_TEST_SAMPLES=~/Pictures/2025/04`. CI builds dependencies, runs tests and compiles Release on macOS 15.

## Known limitations

- App Sandbox is not enabled; releases are ad-hoc-signed direct downloads from GitHub and arm64-only.
- RAW headroom is driven by `CIRAWFilter.extendedDynamicRangeAmount`, adjustable with an Inspector slider (0 disables EDR, 1 is default, 2 is maximum; changing it re-decodes). The decoder clamps that setting to fixed highlight ceilings (about 1.0× / 2.96× / 6.40×); the default render usually does not use all of it, and the Inspector shows the held-back difference. Float TIFF has no color space after ImageIO decoding and is treated as linear passthrough.
- JXL with a long edge above 8192 defaults to integer-scaled proxy decoding; ImageIO images larger than 16 MP start with a 4096 proxy, so Fit to Window may look slightly soft.
- Ultra HDR JPEG, RAW and animations do not have two-stage proxies; 8K images are still decoded at full size by their respective decoders.
- SDR→HDR supports SDR still images only; saves do not yet write ISO 21496-1 / AVIF / Ultra HDR gain-map containers.
- Decoded-image and gain-map caches are memory-only and rebuilt after relaunch; the grid supports multi-select (⌘/⇧-click, ⌘A) with batch deletion, plus filename filtering.
- EXIF is only available through the ImageIO path, so JXL / RAW / Ultra HDR currently lack capture metadata.

## Documentation

Full documentation navigation: [DOCS.md](DOCS.md). Common entry points:

- [Technical design and implementation status](HDR_VIEWER_DESIGN.md)
- [Current SDR→HDR approach](SDR_TO_HDR_PLAN.md)
- [GMNet spike history](SDR_TO_HDR_SPIKE.md)
- [HDR primer](HDR_IMAGE_TUTORIAL.md)

## License

The source code is licensed under the **Apache License 2.0**; see [`LICENSE`](LICENSE) for the full text and [`NOTICE`](NOTICE) for attribution.

Third-party dynamic libraries distributed with the app (libjxl, libultrahdr, Brotli, Highway, Little CMS, libjpeg-turbo) retain their respective licenses; the GMNet model and conversion code use the MIT license. See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for the complete list; full license texts are included in the `Licenses/` directory of every release.

### Sample image license

The eight photographs in [`Tests/Fixtures/Sample`](Tests/Fixtures/Sample) were taken by **Vincentme** and are licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). You may copy, distribute, modify and use them commercially, provided you give appropriate credit, include a link to the license, and indicate whether changes were made. This license applies only to the sample photographs and does not change the Apache-2.0 license covering the source code; see [`Tests/Fixtures/Sample/LICENSE.md`](Tests/Fixtures/Sample/LICENSE.md).

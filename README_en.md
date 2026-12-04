# HDRViewer for Mac

**Language:** [简体中文](README.md) · English

A native macOS HDR image viewer. Images are brought into a **linear BT.2020** (`extendedLinearITUR_2020`) floating-point working space, then gain-map compositing and tone mapping write to an `rgba16Float` `CAMetalLayer` for the system EDR compositor.

Supports SDR/HDR still images, animations, RAW, Ultra HDR, ISO 21496-1 gain maps, basic adjustments and HDR/SDR export. SDR stills can also run through the local **GMNet SDR→HDR** model.

**Documentation:** [DOCS.md](DOCS.md) · [Technical design](HDR_VIEWER_DESIGN.md) · [SDR→HDR approach](SDR_TO_HDR_PLAN.md) · [GMNet spike](SDR_TO_HDR_SPIKE.md) · [HDR primer](HDR_IMAGE_TUTORIAL.md)

**Quick links:** [Interface](#interface) · [Features](#features) · [Installation](#installation) · [Usage](#usage) · [Format support](#format-support) · [Build from source](#build-from-source) · [Known limitations](#known-limitations)

## Interface

[![HDRViewer for Mac promo video](docs/video/poster_en.jpg)](docs/video/HDRViewer-for-Mac-promo_en.mp4)

**Promo video:** [Watch the 45-second English promo](docs/video/HDRViewer-for-Mac-promo_en.mp4)

### Single-image view

![HDRViewer for Mac single-image view](docs/images/loupe.png)

*Directory tree, preview, filmstrip and right-hand inspector. When content headroom exceeds the current display range, the headroom gauge warns that highlights are being compressed. Screenshot uses the `Tests/Fixtures/Sample` images.*

### Grid view

![HDRViewer for Mac grid view](docs/images/grid.png)

*Thumbnail grid with filename filtering, sorting and grouping controls; the image count sits to the left of the grid button. Screenshot uses the `Tests/Fixtures/Sample` images.*

## Features

### Browsing and display

- Recursively scans local folders; the directory tree on the left, floating filmstrip at the bottom and inspector on the right follow the selection.
- Handles SDR / P3 / Adobe RGB / PQ / HLG / scene-linear content without clipping the gamut up front.
- Output uses the image's true content headroom; SDR displays automatically receive luminance-domain tone mapping, while HDR displays hand off to EDR.
- Two-stage decoding for large images: a proxy with a long edge of at most 4096 is shown first, then full resolution replaces it at 1:1 or 100% zoom while preserving zoom and pan.
- The grid defaults to a flat, filename-ascending layout; sorts by filename / capture date / creation date / modification date / file size in either direction.
- Date grouping by all / year / month, per-group collapse and trackpad pinch to change grouping granularity. The grid header labels “Group by” and “Sort by”. The grouping date control is hidden in flat mode; when sorting by filename / size, the grouping date can be chosen independently as capture time / modification time / creation time; when sorting by date, grouping follows the sort date and the grouping date control is hidden. Missing capture time falls back to file modification time.
- EXIF is read lazily for grouping and skipped in flat mode; up to four reads run concurrently and old work is cancelled when the folder changes.
- Live filename filtering in the grid; `Cmd+F` focuses the filter field in grid mode and the folder search field in single-image mode.
- Each folder remembers its last viewed image across sessions (up to 512 folders). Renames are followed by file identity; deleted files fall back to the original index or the first image.
- Grouping dates (EXIF capture time/file time) are persisted. Scan and grouping results for the four most recent folders are reused within the same session (scan cache: 30 seconds), so returning to a folder restores its grid immediately; only lists and dates are cached, never images or thumbnails.
- Finder context-menu integration (requires enabling the Finder extension): open a folder or the current Finder window in HDRViewer for Mac directly.
- Drag a folder (or a supported image file) onto the HDRViewer for Mac window to open it.

### Editing and export

- Six basic adjustments—exposure, contrast, highlights, shadows, whites and blacks—apply to the render in real time.
- Adjustment values are persisted by image identity to `~/Library/Application Support/HDRViewer/adjustments.json` and restored when switching images, folders or relaunching.
- Double-click an adjustment name to reset it. Numeric values can be entered directly (EV/% are fixed units); hover and press ↑/↓ to fine-tune, hold Shift to accelerate.
- `Cmd+S` or right-click “Save As…” saves a copy. Choose HDR PNG (16-bit BT.2020 PQ), SDR PNG or SDR JPEG.
- The context/file menu also offers “Save As and Delete Original…”: after the copy is saved successfully, a second confirmation moves the original to the Trash. Deleting is refused when the destination is the original path.
- Saves include the current SDR→HDR gain map, strength and basic adjustments; AVIF/Ultra HDR gain-map containers are not written yet.
- The context menu can copy the image (SDR PNG with current adjustments/HDR effect), copy the file URL, copy filename/path, reveal in Finder, move to Trash and save as. Single-image mode can switch directly to the grid.
- Decode failures show an error and a “Retry” button. Under system memory pressure the current image is kept preferentially and decoded caches for other images are trimmed.

### SDR→HDR

- Uses the local Core ML GMNet (`G_realworld`) to generate a single-channel gain map in one inference pass.
- When a native HDR image (content headroom > 1.01) does not need SDR→HDR, the inspector hides the strength controls entirely; SDR images keep the toggle and strength control.
- Eleven strength steps (0–100%, default 50%); changing strength only updates the shader uniform and headroom, without running inference again.
- The global toggle is off by default but persists across launches. When enabled, decoded/prefetched neighbouring images generate gain maps in a low-priority background queue.
- Gain maps are cached in memory (32 images / 512 MB) and are not persisted across launches; neither decoded images nor gain maps are written to disk.
- Only SDR still images are supported; HDR/RAW/animations use their normal path; grid and filmstrip do not trigger inference.
- While inference is running, a “Generating SDR→HDR…” progress capsule appears near the top of the image; it does not depend on the inspector or toolbar and stays visible in Zen mode and full screen.
- HUD debug info breaks down exec / queue / render / fill / predict / post time; cache hits keep the original inference timing.
- Input expansion and gain-map post-processing use Accelerate/vImage; the 2048 tier measures about 0.6–0.9s total on an M2 Max, varying with load and thermal state.

### UI and helpers

- The HUD shows content/display headroom, display brightness level, color space as gamut · transfer (e.g. "BT.2020 · HLG", "Display P3 · sRGB"), source versus decoded bit depth (shown together as "10-bit source / 16-bit decoded" when they differ), gain-map parameters and SDR→HDR inference time/cache status. Potential headroom is a fixed display capability (typically 16×) and only appears in the meter tooltip.
- The right-hand inspector provides luminance/RGB histograms, content/display headroom, EXIF, file information and adjustments. Headroom shares one scale: the blue bar is content highlight headroom and the green vertical marker is the current display range; the system brightness level is shown alongside. When content exceeds the display, highlights are compressed and the gauge shows “HDR highlights compressed”; SDR display range is called out explicitly. Brightness, reference mode and thermal state affect the display's effective headroom; the display's maximum potential is available in the tooltip/HUD.
- Chinese/English follows the system language; dark/light/system appearance; `F` Zen mode; folder search; animation scrubber.

## System requirements

- macOS 15.0 or later
- Apple Silicon (current Release build is arm64)

## Installation

1. Download `HDRViewer-for-Mac-<version>-macos15-arm64.zip` from [Releases](../../releases).
2. Unzip it and drag `HDRViewer for Mac.app` into `/Applications` (Finder displays it as **HDRViewer for Mac**).
3. The first launch is blocked by Gatekeeper—the app is distributed with an ad-hoc signature:
   - Open “System Settings → Privacy & Security” and click “Open Anyway” at the bottom; or
   - Run `xattr -dr com.apple.quarantine "/Applications/HDRViewer for Mac.app"` in Terminal.
4. Optional Finder context-menu integration: open “Settings → Finder Extension…” to manage system extensions and enable **HDRViewer for Mac Finder**. Then right-click a folder or the background of a Finder window and choose “Open in HDRViewer for Mac”.

   If the menu item does not appear, quit HDRViewer completely, delete older copies of `HDRViewer for Mac.app` elsewhere (for example, Downloads or an unzipped folder), keeping only `/Applications/HDRViewer for Mac.app`, relaunch it, run `killall Finder`, then turn **HDRViewer for Mac Finder** off and on in System Settings. macOS caches the old extension registration, so overwriting the app alone may not take effect.

The archive includes `LICENSE`, `NOTICE`, `THIRD_PARTY_NOTICES.md` and the `Licenses/` directory.

## Usage

### Browsing and views

| Action | How |
|---|---|
| Open a folder | Menu “File → Open Folder…” (`Cmd+O`) |
| Open from the command line | `open -b com.yunlu.HDRViewer ~/Pictures` or `... ~/Pictures/photo.jpg`; the short executable inside the app can also be invoked directly |
| Open from Finder | Drag a folder/image onto the Dock icon, or `open -b com.yunlu.HDRViewer ~/Pictures` |
| Open a folder from Finder’s context menu | Enable “Settings → Finder Extension…”, then right-click a folder or the background → “Open in HDRViewer for Mac” |
| Drag onto the window | Drag a folder or a supported image file onto the HDRViewer for Mac window |
| Open a single image | Finder right-click → “Open With” → “HDRViewer for Mac”; lists the parent folder and selects the image |
| Previous / next image | `←` / `→`; `Cmd+[` / `Cmd+]` also work |
| First / last image | `Home` / `End`, or `Cmd+←` / `Cmd+→` (follows the current sort; grid also applies the current filter) |
| Toggle single-image / grid | `E` / `G`, or menu “View → View Mode” |
| Grid navigation | Arrow keys (grouped mode navigates each year/month section independently and can cross sections); Return/Esc returns to single image; double-click opens |
| Return while zoomed in single view | Returns to Fit first; when already fit, Return follows the Zen rule and toggles grid/single image |
| Find / filter | `Cmd+F`: focuses filename filtering in the grid, folder search in single-image mode |
| Folder navigation | `⌥↑` / `⌥↓`; click the directory tree or use the search field |
| Collapse / expand a folder | `⌥Return`, click the disclosure triangle, or `←` / `→` on a folder with no images |
| Rescan | `Cmd+R` |
| Animation playback | Space to play/pause; `,` / `.` for previous/next frame, or drag the playback bar |
| Rotate | Toolbar arrows, “Browse → Rotate”, or the image context menu; saved per image, with thumbnails and sidebar glass backdrop kept in sync |
| Slideshow | The toolbar/menu “Slideshow…” opens setup (order/shuffle, include subfolders, interval, transition, immersive mode; saved across sessions); `P` starts/resumes/stops with saved settings; the floating bottom bar offers previous/pause/next/stop, Space pauses/resumes, and it auto-hides after 3 seconds. If the next image or its AI HDR data is not ready, the switch waits briefly instead of flashing. Immersive mode enters Zen + full screen; `Esc` exits only full screen and `F` exits only Zen, without stopping the slideshow; stopping restores the full-screen / Zen state from before playback |

### Display and layout

| Action | How |
|---|---|
| Zoom / pan / reset | Scroll or pinch / drag; double-click returns to Fit and resets pan when zoomed, otherwise toggles Fit ↔ 1:1 |
| Zoom fit | Menu “View → Zoom Fit”: Fit to Window / 1:1 / Fill |
| Background style | Menu “View → Background Style”: Follow Theme / White / Gray / Black / Custom |
| Thumbnail size | Menu “View → Thumbnail Size”: Small / Medium / Large |
| Grid grouping | “All / Year / Month” at the top of the grid, or trackpad pinch; the “Group by” popup chooses capture / modified / created. The grouping date is hidden in flat mode; when sorting by date, grouping follows the sort date and the grouping date control is hidden |
| Sorting | In single-image mode at the right of the filmstrip header, in grid mode at the top of the grid; both share the same sort key and direction, so the filmstrip and ←/→ navigation always agree |
| Grid filtering | Filter field at the top of the grid, filtering by filename/relative path as you type |
| Collapse / expand filmstrip | Click the arrow on the right side of the title bar |
| Hide / show folder sidebar | `Ctrl+Cmd+S`, toolbar button or the “View” menu |
| Hide / show inspector | Toolbar button or “View → Show Inspector”; when collapsed, press the 8 pt hit zone at the right window edge to reveal it and drag to resize |
| HUD | `Cmd+D`, toolbar button or “View → Show HUD” |
| Zen mode | `F`: hides both sidebars, toolbar, filmstrip and HUD, with the preview filling the window; characters pass through while typing in text fields |
| Histogram mode | Toggle luminance / RGB next to the “Histogram” title on the right |
| Appearance | Menu “Settings → Appearance”: Follow System / Light / Dark |

### Editing, saving and grid

| Action | How |
|---|---|
| Adjustments | Inspector “Adjustments”: exposure / contrast / highlights / shadows / whites / blacks |
| Reset one adjustment | Double-click the adjustment name on the left |
| Exact input | Click the numeric field on the right; EV/% are fixed units |
| Fine-tuning | Hover over an adjustment and press ↑/↓; hold Shift to accelerate |
| Save | `Cmd+S` or right-click “Save As…” |
| Save and replace the original | Right-click/File menu “Save As and Delete Original…”, with a second confirmation after saving |
| Context-menu file actions | Copy image / file URL, copy filename / path, reveal in Finder, move to Trash, save as |
| Collapse grid groups | Click a “Year / Month” group header |
| Cache settings | “Settings → Memory Cache Limit / Prefetch and Memory Pressure / Large Image Decoding” |

## Format support

| Format | Decode path | HDR |
|---|---|---|
| HEIC / HEIF | ImageIO | ISO 21496-1 gain map self-compositing; can fall back to system HDR decoding |
| AVIF | ImageIO | Same as above |
| JPEG XL | libjxl (preserves original encoding) | PQ / HLG enters the pipeline as-is |
| JPEG | ImageIO; Ultra HDR via libultrahdr | Ultra HDR gain map |
| PNG | ImageIO | 8/16-bit |
| TIFF | ImageIO | Includes 32-bit float |
| OpenEXR | ImageIO | 32-bit float; headroom estimated from peak values |
| Radiance HDR | ImageIO | RGBE |
| JPEG 2000 | ImageIO | 8/16-bit read |
| RAW | `CIRAWFilter` | DNG / ARW / CR2 / CR3 / NEF / RAF / ORF / RW2 and others |

Multi-frame and animation: HEICS, animated AVIF / WebP, GIF, APNG, multi-page TIFF, animated JXL.
PFM and DPX/Cineon are not supported yet.

## Build from source

Requirements: Xcode 16+ (macOS 15 SDK), [XcodeGen](https://github.com/yonaskolb/XcodeGen), CMake / Ninja / pkg-config.

```bash
brew install xcodegen cmake ninja pkg-config
git clone <this repo> && cd hdrviewer_mac
./scripts/build-deps.sh      # builds libjxl / brotli / highway / lcms / libjpeg-turbo + libultrahdr
xcodegen generate
open HDRViewer.xcodeproj
```

The first run of `build-deps.sh` clones vcpkg and builds the dependencies from source; it takes about 10–20 minutes and roughly 3 GB. The output lives in `vendor/` and is git-ignored.
Python is not required for normal builds; both SDR→HDR models are included under `HDRViewer/Resources/`: `GMNet.mlpackage` (2048) and `GMNet1024.mlpackage` (1024).

### Regenerate the GMNet models

```bash
# 2048 tier (images with a long edge >2048)
python3 scripts/gmnet_export.py \
  --gmnet-root /path/to/GMNet_git/codes \
  --checkpoint /path/to/GMNet_git/checkpoints/G_realworld.pth \
  --size 2048 \
  --output HDRViewer/Resources/GMNet.mlpackage

# 1024 tier (images with a long edge ≤2048)
python3 scripts/gmnet_export.py \
  --gmnet-root /path/to/GMNet_git/codes \
  --checkpoint /path/to/GMNet_git/checkpoints/G_realworld.pth \
  --size 1024 \
  --output HDRViewer/Resources/GMNet1024.mlpackage
```

This requires a Python environment with `torch` / `coremltools`; model-conversion constraints are documented in [SDR_TO_HDR_PLAN.md](SDR_TO_HDR_PLAN.md) and [SDR_TO_HDR_SPIKE.md](SDR_TO_HDR_SPIKE.md).

### Build, test and package

```bash
# Debug command-line build
xcodebuild -project HDRViewer.xcodeproj -scheme HDRViewer -configuration Debug build

# Tests
xcodebuild test -project HDRViewer.xcodeproj -scheme HDRViewer -derivedDataPath build  # 151 tests

# Edit menu Cmd+F: filter filenames in grid / search folders in single-image view
# CI: .github/workflows/ci.yml builds dependencies, runs tests and compiles Release on macOS 15

# Release package
./scripts/package-release.sh                 # dist/HDRViewer-for-Mac-<version>-macos15-arm64.zip
VERSION=0.2 ./scripts/package-release.sh     # override the version
```

Test media is generated at runtime; the repository also contains 24 baseline fixtures (see [`manifest.json`](Tests/Fixtures/Baseline/manifest.json)) and six [`Tests/Fixtures/Sample`](Tests/Fixtures/Sample) images used in the screenshots (photographed by Vincentme, CC BY 4.0; see [License](#license)).
Real RAW media is not committed; point `HDRVIEWER_TEST_SAMPLES=~/Pictures/2025/04` at a directory to use it.

## Known limitations

- App Sandbox is not enabled; releases are ad-hoc-signed direct downloads from GitHub and arm64-only.
- RAW content headroom is fixed at 4.0; float TIFF has no color space after ImageIO decoding and is treated as linear passthrough.
- JXL with a long edge above 8192 defaults to integer-scaled proxy decoding; ImageIO images larger than 16 MP start with a 4096 proxy, so Fit to Window may look slightly soft.
- Ultra HDR JPEG, RAW and animations do not have two-stage proxies; 8K images are still decoded at full size by their respective decoders.
- SDR→HDR supports SDR still images only; saves HDR PQ PNG or SDR PNG/JPEG, and does not yet write ISO 21496-1 / AVIF / Ultra HDR gain-map containers.
- Decoded-image and gain-map caches are memory-only and rebuilt after relaunch; adjustments are persisted and thumbnails have a disk cache.
- The grid supports single selection and filename filtering, not multi-select or a recursive image list; parsing grouped dates walks the current folder's metadata, and flat mode is fastest for very large folders.
- The last viewed image for each folder is persisted in Application Support and survives relaunches; EXIF is only available through the ImageIO path, so JXL/RAW/Ultra HDR currently lack capture metadata.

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

The six photographs in [`Tests/Fixtures/Sample`](Tests/Fixtures/Sample) were taken by **Vincentme** and are licensed under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). You may copy, distribute, modify and use them commercially,
provided you give appropriate credit, include a link to the license, and indicate whether changes were made. This license
applies only to the sample photographs and does not change the Apache-2.0 license covering the source code; see
[`Tests/Fixtures/Sample/LICENSE.md`](Tests/Fixtures/Sample/LICENSE.md).

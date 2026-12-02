# Baseline image fixtures

这是给 HDRViewer for Mac 后续回归测试用的小型图像基准集。文件都经过重命名，前缀是两位序号；`manifest.json` 记录每个文件的格式、来源、尺寸、位深、帧数、HDR 机制和观测到的 content headroom。

## 覆盖范围

- 容器/格式：JPEG、PNG、WebP、HEIC、HEIF/HIF、AVIF、JPEG XL、TIFF、DNG、JPEG 2000、GIF、APNG、BMP、PSD、OpenEXR、Radiance HDR、Ultra HDR JPEG
- 位深：8-bit、10-bit、16-bit、32-bit float
- HDR 路径：ImageIO HDR、Apple gain map、ISO 21496-1 gain map、libultrahdr Ultra HDR、AVIF PQ、JXL PQ、float headroom 估算
- 其他：Alpha、动画（GIF/APNG/JXL）、EXIF 方向、sRGB / Display P3 / BT.2020 PQ / 线性色彩空间、有损与无损压缩

## 文件清单

| 文件 | 格式 | 尺寸 | 位深 | 帧 | Headroom | 说明 |
|---|---|---:|---:|---:|---:|---|
| `01-sdr-jpeg-srgb.jpg` | JPEG | 128×128 | 8 | 1 | 1.0 | sRGB SDR 基线；来自照片库 |
| `02-sdr-png-alpha.png` | PNG | 128×128 | 8 | 1 | 1.0 | 带 Alpha 和嵌入 ICC 的 PNG |
| `03-sdr-webp-lossy.webp` | WebP | 230×230 | 8 | 1 | 1.0 | 有损 WebP，sRGB |
| `04-sdr-heic-8bit.heic` | HEIC | 4032×3024 | 8 | 1 | 1.0 | 真实湖景 HEIC，8-bit SDR，Display P3 |
| `05-hdr-heic-gainmap.heic` | HEIC | 4032×3024 | 10 | 1 | 8.0 | Apple HDR gain map；ImageIO HDR 解码 |
| `06-10bit-heif-srgb.hif` | HEIF/HIF | 4240×2832 | 10 | 1 | 1.0 | 10-bit SDR HEIF；Sony HIF 扩展名 |
| `07-hdr-avif-pq-10bit.avif` | AVIF | 1024×768 | 10 | 1 | 4.93 | 由航拍风景 DNG 生成；BT.2020 PQ |
| `08-hdr-jxl-pq-16bit.jxl` | JPEG XL | 1024×768 | 16 | 1 | 4.93 | 由航拍风景 DNG 生成；BT.2020 PQ |
| `09-png-16bit.png` | PNG | 512×384 | 16 | 1 | 1.0 | 由航拍风景 DNG 生成；16-bit PNG，Display P3，含不透明 Alpha |
| `10-raw-dng.dng` | DNG | 4000×3000 | 16 | 1 | 4.0 | DJI 航拍河流/森林风景；headroom 是项目经验值 |
| `11-tiff-16bit.tif` | TIFF | 512×384 | 16 | 1 | 1.0 | 由 09 PNG 直接写出的 16-bit TIFF，Display P3，含不透明 Alpha |
| `12-tiff-float-hdr.tif` | TIFF | 64×64 | 32 float | 1 | 4.0 | 合成线性 float；0.18/1.0/4.0 色带 |
| `13-exr-linear-hdr.exr` | OpenEXR | 64×64 | 32 float | 1 | 4.0 | 合成线性 HDR；0.18/1.0/4.0 色带 |
| `14-radiance-hdr.hdr` | Radiance | 64×64 | RGBE | 1 | 4.0 | 合成线性 HDR；0.18/1.0/4.0 色带 |
| `15-jp2-srgb.jp2` | JPEG 2000 | 64×64 | 8 | 1 | 1.0 | 合成 sRGB 色带 |
| `16-gif-animated.gif` | GIF | 64×64 | 8 | 3 | 1.0 | 3 帧动画，0.2s/帧 |
| `17-apng-animated.png` | APNG | 64×64 | 8 | 3 | 1.0 | 3 帧 APNG，0.2s/帧 |
| `18-bmp-srgb.bmp` | BMP | 64×64 | 8 | 1 | 1.0 | 合成 sRGB 色带 |
| `19-psd-srgb.psd` | PSD | 64×64 | 8 | 1 | 1.0 | 合成 sRGB 色带 |
| `20-ultra-hdr-gainmap.jpg` | Ultra HDR JPEG | 64×64 | 10 | 1 | 4.0 | libultrahdr；base + gain map |
| `21-iso-gainmap-heic.heic` | HEIC | 64×64 | 8 | 1 | 4.0 | ISO 21496-1 gain map；自融合路径 |
| `22-sdr-lossless.jxl` | JPEG XL | 64×64 | 8 | 1 | 1.0 | 无损 SDR JXL |
| `23-animated.jxl` | JPEG XL | 64×64 | 8 | 3 | 1.0 | 3 帧动画 JXL，0.2s/帧 |
| `24-jpeg-exif-orientation-6.jpg` | JPEG | 80×40 | 8 | 1 | 1.0 | 合成 EXIF Orientation 6；验证旋转方向 |

## 来源与派生

- `01`–`06`：来自 `/Users/yunlu/photo` 的照片，仅重命名，未修改像素/元数据；`04` 换成了照片库中的湖景，`05` 是彩虹风景。
- `07`、`08`、`09`、`11`：用照片库中的 DJI 航拍河流/森林 DNG 生成。07 是 10-bit PQ AVIF，08 是 16-bit PQ JXL，09 是 16-bit PNG，11 是从 09 直接写出的 16-bit TIFF；同一场景便于比较格式/编码差异。
- `10`：照片库中的 DJI 航拍河流/森林 DNG 原文件。
- `12`–`19`、`22`、`23`：用项目 `Tests/Support/TestAssetFactory.swift` 的素材工厂生成。
- `24`：用 ImageIO 直接写入的合成 JPEG，带 EXIF Orientation 6。
- `20`：用项目已链接的 libultrahdr 生成。
- `21`：用 ImageIO 的 ISO 21496-1 gain map 编码路径生成。

合成素材刻意使用 64×64 小尺寸，避免基准集体积过大；它们验证的是“格式/路径/位深/HDR 机制”，不是画质。

## 使用方式

测试可以从仓库路径定位：

```swift
let baseline = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("Fixtures/Baseline", isDirectory: true)
```

`Tests/BaselineFixturesTests.swift` 会对所有支持的文件跑一遍 `DecodePipeline.decode`，确保基准集没有损坏。后续可以为特定格式增加更严格的尺寸、位深、headroom、帧数断言；这些期望值先记录在 `manifest.json`，但部分 headroom/位深会随 macOS/ImageIO 版本变化，建议用容差或只断言关键路径。

## 注意

- 基准集包含来自个人照片库的图像（`01`–`06`、`09`、`10`），不要未经确认就发布到公开仓库或分发包。
- 没有收录全部 RAW 扩展名（CR2/CR3/NEF/ARW/RAF/ORF/RW2 等）；DNG 代表 CIRAWFilter 路径。需要时再补。
- 没有收录 TGA、PNM、ICO、DDS、KTX/ASTC、PVR、ICNS、SGI、DICOM、FITS、DPX/Cineon、PFM 等边缘格式；这些由 ImageIO 的 UTI 列表决定，可在需要时单独补样本。
- `manifest.json` 里的 headroom 是当前机器/当前解码路径的观测值，不是格式规范常量。

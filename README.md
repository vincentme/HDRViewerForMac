# HDRViewer for Mac

**语言：** 简体中文 · [English](README_en.md)

原生 macOS HDR 图像浏览器——**格式通吃，SDR 自动补 HDR，按真实亮度上屏**。

所有图像统一进入线性 BT.2020（`extendedLinearITUR_2020`）浮点工作空间，完成 gain map 融合、SDR→HDR 与 tone mapping 后写入 `rgba16Float` 的 `CAMetalLayer`，交给系统 EDR 合成器输出。

**下载：** [Releases](../../releases)　**文档：** [DOCS.md](DOCS.md) · [技术设计](HDR_VIEWER_DESIGN.md) · [SDR→HDR 方案](SDR_TO_HDR_PLAN.md) · [GMNet Spike](SDR_TO_HDR_SPIKE.md) · [HDR 原理教程](HDR_IMAGE_TUTORIAL.md)

**快速导航：** [核心特性](#核心特性) · [界面](#界面) · [安装](#安装) · [使用](#使用) · [格式支持](#格式支持) · [从源码构建](#从源码构建) · [已知限制](#已知限制)

## 核心特性

### HDR 格式通吃

- **静态图**：HEIC / HEIF、AVIF、JPEG XL、JPEG（含 Ultra HDR）、PNG、TIFF、OpenEXR、Radiance HDR、JPEG 2000，以及 RAW（DNG / ARW / CR2 / CR3 / NEF / RAF / ORF / RW2 等）。
- **HDR 信息**：ISO 21496-1 gain map 自动融合；PQ、HLG、Display P3、Adobe RGB 与场景线性内容原样进入管线，8/16-bit 与 32-bit float 都支持，不提前裁切色域。
- **动画与多帧**：HEICS、动画 AVIF / WebP、GIF、APNG、多页 TIFF、动画 JXL。

### SDR 自动变 HDR

- 内置本地 Core ML **GMNet**（`G_realworld`），一次推理生成单通道 gain map，完全离线，不联网、不落盘。
- 11 档强度（0–100%，默认 50%）；调强度只更新 shader uniform，不重跑推理。
- 原生 HDR 图（内容 headroom > 1.01）自动隐藏强度控件，只有 SDR 静态图走 AI 路径。
- 开关跨启动保持；开启后已解码的邻图在后台低优先级预生成，切换时无感。
- 推理期间图像顶部显示进度胶囊，禅模式 / 全屏同样可见。
- 2048 档实测总耗时约 0.6–0.9s（M2 Max，随负载与热状态波动）。

### 真实 HDR 显示

- 按画面**真实内容 headroom** 输出：SDR 屏自动做亮度域 tone mapping，HDR 屏交给 EDR。
- inspector 的 headroom 仪表共用一条刻度——蓝条是高光余量，绿色竖标是屏幕当前可显示范围；超出时明确提示「HDR 高光已压缩」。
- HUD 显示内容/显示 headroom、屏幕亮度档位、色彩空间、源/解码位深、gain map 参数与推理耗时。
- 大图两阶段解码：先出长边 ≤4096 代理，1:1 或放大到 100% 时换全尺寸，并保留缩放与平移。

### 浏览与幻灯片

- 递归目录树、单张预览、悬浮胶片条与右侧 inspector 同步选中。
- 网格支持平铺 / 年 / 月分组、逐组折叠、触控板捏合切换颗粒、文件名即时筛选、五种排序与正反序、多选与批量删除。
- 每个目录记住上次查看的图片，跨会话有效；文件改名后按文件身份跟随。
- **幻灯片**：顺序 / 随机、含子文件夹、自定义间隔与过渡，可开沉浸模式（全屏 + 禅模式）；`P` 按上次设置直接开始 / 继续 / 停止；播放条 3 秒无操作自动隐藏；下一张或 AI HDR 未就绪时自动短暂等待，不会硬切闪烁。
- 动画播放、目录搜索、Finder 扩展右键打开、拖拽打开；中英文与深浅色跟随系统，`F` 进入禅模式。
- **多窗口**：默认打开一个窗口，「文件 → 新建窗口（`Cmd+N`）」新建空白窗口，「关闭窗口（`Cmd+W`）」关闭当前窗口；每个窗口独立打开文件夹与浏览，菜单和快捷键作用于当前窗口，「窗口」菜单集中管理已打开窗口。

### 编辑与导出

- 曝光、对比度、高光、阴影、白点、黑点六项调整实时作用于渲染；参数按图片身份持久化，重启后恢复。
- 双击调整名重置，悬停后用 ↑/↓ 微调（Shift 加速），数值可直接输入。
- `Cmd+S` 另存 HDR PNG（16-bit BT.2020 PQ）、SDR PNG 或 SDR JPEG，包含当前 gain map、强度与调整。
- 「另存为并删除原图…」在副本保存成功后二次确认，再把原图移入废纸篓。
- 右键可复制当前效果图、文件 URL、文件名 / 路径，Finder 显示、移到废纸篓；解码失败可直接重试。

## 界面

[![HDRViewer for Mac 中文宣传视频](docs/video/poster_zh.jpg)](docs/video/HDRViewer-for-Mac-promo_zh.mp4)

**宣传视频：** [观看 45 秒中文版宣传视频](docs/video/HDRViewer-for-Mac-promo_zh.mp4)

### 单张视图

![HDRViewer for Mac 单张视图](docs/images/loupe.png)

*目录树、预览、胶片条与信息面板；内容 headroom 超出显示范围时，仪表会提示高光已压缩。*

### 网格视图

![HDRViewer for Mac 网格视图](docs/images/grid.png)

*缩略图网格、文件名筛选、排序与分组。截图使用 `Tests/Fixtures/Sample` 样张。*

## 安装

要求 **macOS 15.0 或更新**、**Apple Silicon**（当前 Release 为 arm64）。

1. 从 [Releases](../../releases) 下载 `HDRViewer-for-Mac-<版本>-macos15-arm64.zip`。
2. 解压后把 `HDRViewer for Mac.app` 拖进 `/Applications`。
3. 应用为 ad-hoc 签名，首次打开会被 Gatekeeper 拦截：在「系统设置 → 隐私与安全性」底部点「仍要打开」，或执行：

   ```bash
   xattr -dr com.apple.quarantine "/Applications/HDRViewer for Mac.app"
   ```

4. 可选 Finder 右键集成：菜单「设置 → Finder 扩展…」启用 **HDRViewer for Mac Finder**，之后可在 Finder 中右键文件夹或空白处用 HDRViewer 打开。若菜单未出现，只保留 `/Applications` 里的一份 App，重新打开后 `killall Finder`，再到系统设置里关闭并重新启用该扩展（macOS 会缓存旧注册）。

压缩包内附 `LICENSE`、`NOTICE`、`THIRD_PARTY_NOTICES.md` 与 `Licenses/`。

## 使用

### 打开与导航

| 操作 | 方式 |
|---|---|
| 打开文件夹 | `Cmd+O`，或菜单「文件 → 打开文件夹…」 |
| 新建 / 关闭窗口 | `Cmd+N` 新建窗口；`Cmd+W` 关闭当前窗口 |
| 切换 / 管理窗口 | 菜单「窗口」列出已打开窗口，并可最小化、缩放、前置全部窗口 |
| 打开单张 | Finder 右键「打开方式 → HDRViewer for Mac」，以父目录为列表并选中该图 |
| 拖拽打开 | 文件夹或图片直接拖到窗口、Dock 图标 |
| 命令行 | `open -b com.yunlu.HDRViewer ~/Pictures`，也可指向单张图片 |
| Finder 右键 | 启用 Finder 扩展后，右键文件夹或空白处打开 |
| 上一张 / 下一张 | `←` / `→`，或 `Cmd+[` / `Cmd+]` |
| 首张 / 末张 | `Home` / `End`，或 `Cmd+←` / `Cmd+→` |
| 单张 / 网格切换 | `E` / `G` |
| 网格内导航 | 方向键（分组时在 section 内独立移动）；Return / Esc 返回单张；双击打开 |
| 网格多选 | ⌘ 点击加选 / 取消，⇧ 点击连选，⌘A 全选；⌘⌫ 或右键「移到废纸篓」批量删除 |
| 查找 / 筛选 | `Cmd+F`：网格筛选文件名，单张模式搜索目录 |
| 目录导航 | `⌥↑` / `⌥↓`，或点击目录树 |
| 重新扫描 | `Cmd+R` |
| 动画播放 | 空格播放 / 暂停，`,` / `.` 逐帧 |

### 显示与布局

| 操作 | 方式 |
|---|---|
| 缩放 / 平移 / 复位 | 滚轮或捏合 / 拖拽；双击：放大时回到适应，适应时在适应 ↔ 1:1 间切换 |
| 缩放适配 | 菜单「查看 → 缩放适配」：适应窗口 / 1:1 / 填充 |
| 背景与缩略图 | 菜单「查看 → 背景样式 / 缩略图尺寸」 |
| 网格分组与排序 | 网格顶部「全部 / 年 / 月」与排序控件，或触控板捏合；单张模式的排序在胶片条右上角 |
| 网格筛选 | 网格顶部筛选框，按文件名即时过滤 |
| 目录栏 | `Ctrl+Cmd+S`、工具栏按钮或「查看」菜单 |
| 信息面板 | 工具栏按钮或「查看 → 显示信息面板」；折叠后可从窗口右缘拖出 |
| HUD | `Cmd+D` |
| 禅模式 | `F`：收起左右侧栏、工具栏、胶片条与 HUD，预览铺满窗口 |
| 外观 | 菜单「设置 → 外观」：跟随系统 / 浅色 / 深色 |

### 幻灯片、编辑与保存

| 操作 | 方式 |
|---|---|
| 幻灯片设置 | 工具栏「幻灯片播放…」：顺序 / 随机、子文件夹、间隔、过渡、沉浸模式 |
| 幻灯片控制 | `P` 开始 / 继续 / 停止；悬浮条上一张 / 暂停 / 下一张 / 停止；空格暂停 / 继续 |
| 调整 | inspector「调整」：曝光 / 对比度 / 高光 / 阴影 / 白点 / 黑点 |
| 重置 / 微调 | 双击名称重置；悬停后 ↑/↓ 微调（Shift 加速）；右侧数值可直接输入 |
| 保存 | `Cmd+S` 或右键「另存为…」：HDR PNG（16-bit BT.2020 PQ）、SDR PNG、SDR JPEG |
| 另存并删除原图 | 右键 / 文件菜单「另存为并删除原图…」，保存成功后二次确认 |
| 文件操作 | 右键复制图像 / 文件 URL、复制文件名 / 路径、Finder 显示、移到废纸篓 |
| 缓存设置 | 「设置 → 内存缓存上限 / 缓存与预取 / 解码」 |

## 格式支持

| 格式 | 解码路径 | HDR |
|---|---|---|
| HEIC / HEIF | ImageIO | ISO 21496-1 gain map 自融合，可回退系统 HDR 解码 |
| AVIF | ImageIO | 同上 |
| JPEG XL | libjxl（保留原始编码） | PQ / HLG 原样进入管线 |
| JPEG | ImageIO；Ultra HDR 走 libultrahdr | Ultra HDR gain map |
| PNG | ImageIO | 8 / 16-bit |
| TIFF | ImageIO | 含 32-bit float |
| OpenEXR | ImageIO | 32-bit float，headroom 按峰值估算 |
| Radiance HDR | ImageIO | RGBE |
| JPEG 2000 | ImageIO | 8 / 16-bit 读取 |
| RAW | `CIRAWFilter` | DNG / ARW / CR2 / CR3 / NEF / RAF / ORF / RW2 等 |

动画与多帧：HEICS、动画 AVIF / WebP、GIF、APNG、多页 TIFF、动画 JXL。PFM、DPX / Cineon 尚未接入。

## 从源码构建

依赖：Xcode 16+（macOS 15 SDK）、[XcodeGen](https://github.com/yonaskolb/XcodeGen)、CMake / Ninja / pkg-config。

```bash
brew install xcodegen cmake ninja pkg-config
git clone <this repo> && cd hdrviewer_mac
./scripts/build-deps.sh   # 编译 libjxl / brotli / highway / lcms / libjpeg-turbo + libultrahdr
xcodegen generate
open HDRViewer.xcodeproj
```

首次运行 `build-deps.sh` 会拉取 vcpkg 并源码编译依赖，产物在 `vendor/`（已 git 忽略）。正常构建不需要 Python，SDR→HDR 模型已放在 `HDRViewer/Resources/`（2048 与 1024 两档）。

```bash
# Debug 构建
xcodebuild -project HDRViewer.xcodeproj -scheme HDRViewer -configuration Debug build

# 测试（192 个）
xcodebuild test -project HDRViewer.xcodeproj -scheme HDRViewer -derivedDataPath build

# Release 包
./scripts/package-release.sh              # dist/HDRViewer-for-Mac-<版本>-macos15-arm64.zip
VERSION=0.2 ./scripts/package-release.sh  # 覆盖版本号
```

需要重新导出 GMNet 模型时，用带 `torch` / `coremltools` 的 Python 环境执行（1024 档改 `--size 1024` 并输出 `GMNet1024.mlpackage`）：

```bash
python3 scripts/gmnet_export.py \
  --gmnet-root /path/to/GMNet_git/codes \
  --checkpoint /path/to/GMNet_git/checkpoints/G_realworld.pth \
  --size 2048 \
  --output HDRViewer/Resources/GMNet.mlpackage
```

测试素材在运行时生成；仓库含 24 个 baseline fixtures 与 8 张界面样张。真实 RAW 可用 `HDRVIEWER_TEST_SAMPLES=~/Pictures/2025/04` 指定目录。CI 在 macOS 15 上跑依赖构建、测试和 Release 编译。

## 已知限制

- 未开启 App Sandbox，GitHub 直发 ad-hoc 签名包，仅 arm64。
- RAW 高光余量由 `CIRAWFilter.extendedDynamicRangeAmount` 控制，可在 Inspector 用滑杆调整（0 关闭 EDR / 1 默认 / 2 最大，改动会重新解码）。该参数的高光上限被解码器标定为固定常数（约 1.0× / 2.96× / 6.40×），默认渲染通常不会用满，Inspector 会显示被压住的差值；float TIFF 经 ImageIO 解码后无色彩空间，按线性直通。
- 长边超过 8192 的 JXL 默认整数倍代理解码；ImageIO 单帧超过 16MP 时先出 4096 代理，适应窗口可能略软。
- Ultra HDR JPEG、RAW、动画没有两阶段代理，仍由各自解码器全尺寸输出。
- SDR→HDR 只支持 SDR 静态图；保存暂不写 ISO 21496-1 / AVIF / Ultra HDR gain map 容器。
- 解码与 gain map 缓存只在内存，重启后重算；网格支持多选（⌘/⇧ 点击、⌘A）与批量删除，并支持文件名筛选。
- EXIF 仅 ImageIO 路径可读，JXL / RAW / Ultra HDR 暂无拍摄参数。

## 文档

完整文档导航见 [DOCS.md](DOCS.md)。常用入口：

- [技术设计与实现状态](HDR_VIEWER_DESIGN.md)
- [SDR→HDR 当前方案](SDR_TO_HDR_PLAN.md)
- [GMNet Spike 历史记录](SDR_TO_HDR_SPIKE.md)
- [HDR 原理教程](HDR_IMAGE_TUTORIAL.md)

## 许可

本项目源码采用 **Apache License 2.0**，全文见 [`LICENSE`](LICENSE)，署名与归属声明见 [`NOTICE`](NOTICE)。

随包分发的第三方动态库（libjxl、libultrahdr、Brotli、Highway、Little CMS、libjpeg-turbo）各自保留原许可；GMNet 模型与转换代码使用 MIT 许可。完整清单见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)，许可全文随每个发布包放在 `Licenses/` 目录。

### 样张许可

[`Tests/Fixtures/Sample`](Tests/Fixtures/Sample) 中的 8 张照片由 **Vincentme** 拍摄，采用 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) 许可，可自由复制、分发、修改和商用，但需保留署名、附上许可链接并注明是否修改。该许可仅适用于这些样张照片，不改变源代码的 Apache-2.0 许可；详见 [`Tests/Fixtures/Sample/LICENSE.md`](Tests/Fixtures/Sample/LICENSE.md)。

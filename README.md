# HDR Viewer for macOS

一个用 macOS EDR 显示 HDR 图像的原生浏览器。所有内容统一转到**线性 BT.2020**（`extendedLinearITUR_2020`）浮点工作空间，
完成增益图融合与 tone mapping 后以 `rgba16Float` 写入 `CAMetalLayer`，交给系统合成器输出。

- 不做色彩裁切：P3 / sRGB / Adobe RGB / PQ / HLG / 场景线性都能进入同一工作空间
- 峰值超过 SDR 参考白的内容按真实 headroom 输出，SDR 屏上自动做亮度域 tone mapping
- SDR 静态图可选 **GMNet SDR→HDR**：Core ML 本地推理一次生成 gain map，inspector 的强度滑杆（10% 一档，默认 50%）实时改变高光，不重复推理；全局开关默认关闭，切换后跨启动保持
- 基础图像编辑：曝光、对比度、高光、阴影、白点、黑点六个滑杆，实时显示；调整参数按图片身份持久化到 `~/Library/Application Support/HDRViewer/adjustments.json`，切换图片、文件夹和重启后自动恢复；「调整」默认折叠，双击左侧名称重置单项，右侧只编辑数值（EV/% 固定），鼠标悬停时 ↑/↓ 微调（Shift 加速）；右键菜单支持复制文件名/路径、Finder 显示、移到废纸篓，以及保存当前编辑和自动 HDR 结果
- 网格默认平铺、按文件名升序；支持按文件名/拍摄日期/创建日期/修改日期/文件大小排序和正反序；「全部 / 年 / 月」切换平铺或日期分组，分组可逐组折叠，触控板捏合也可切换分组颗粒
- 本地文件夹浏览：始终递归扫描子目录，左栏只展示目录树（含根目录），可折叠并显示本目录的图片数
- 预览底部悬浮当前目录的胶片条，横向缩略图与预览双向同步；切换目录会自动回到该目录上次查看的那张
- 右侧 inspector 常驻信息面板：顶部是 HDR 亮度 / RGB 可切换直方图与内容 / 显示 headroom 仪表，参数按图像 / 拍摄 / 文件分组并可折叠，文件分组包含目录、大小、修改时间、格式；有 EXIF 时显示机身、镜头、焦段、光圈、快门、ISO、拍摄时间，可一键复制全部或右键复制单行
- 左栏顶部带目录搜索框，按名称定位并选中目录；F 进入禅模式，一键收起/恢复左右侧栏、胶片条和 HUD（搜索框输入时 F 保持字符输入）
- HUD 默认关闭，可用 `Cmd+D`、工具栏的 HUD 按钮或「查看 → 显示 HUD」随时开启
- 界面语言跟随系统首选语言：中文显示中文，英文显示英文；其他语言回退英文
- 暗房 / 浅色界面：统一工具栏 + 全高目录栏 + 右侧 inspector；窗口底层是当前图像的模糊底图，侧栏、检查器与工具栏的玻璃采样它；图片画布跟随主题（深色炭灰 / 浅色暖灰）；外观可在「设置 → 外观」切换，默认跟随系统

## 系统要求

- macOS 15.0 或更新
- Apple Silicon（当前 Release 包为 arm64）

## 安装

1. 从 [Releases](../../releases) 下载 `HDRViewer-<版本>-macos15-arm64.zip`
2. 解压，把 `HDRViewer.app` 拖进 `/Applications`
3. 首次打开会被 Gatekeeper 拦截——应用以 ad-hoc 签名分发：
   - 打开「系统设置 → 隐私与安全性」，在底部点「仍要打开」；或
   - 终端执行 `xattr -dr com.apple.quarantine /Applications/HDRViewer.app`

压缩包内附 `LICENSE`、`NOTICE`、`THIRD_PARTY_NOTICES.md` 与 `Licenses/`，说明本项目与随包第三方库的许可。

## 使用

| 操作 | 方式 |
|---|---|
| 打开文件夹 | 菜单「文件 → 打开文件夹…」（`Cmd+O`） |
| 从命令行打开 | `HDRViewer.app/Contents/MacOS/HDRViewer ~/Pictures` 或 `... ~/Pictures/photo.jpg` |
| 从 Finder 打开 | 把文件夹/图片拖到 Dock 图标上，或 `open -a "HDR Viewer" ~/Pictures` |
| 打开单张图片 | Finder 右键图片 →「打开方式」→「HDR Viewer」；应用以父目录为列表并选中该图，文件名显示在右侧信息面板（HUD 开启时也显示） |
| 查看构建版本 | 菜单「HDR Viewer → 关于 HDR Viewer」显示版本号、构建 Commit、构建时间和当前 `.app` 路径 |
| 在目录树中移动 | `⌥↑` / `⌥↓`（普通 `↑` / `↓` 不移动目录） |
| 查看某个目录 | 点击目录，胶片条换成该目录的图片并回到上次查看的那张 |
| 上一张 / 下一张 | 当前目录有图片时直接按 `←` / `→`；没有图片时这两个键折叠 / 展开目录。也可用 `Cmd+[` / `Cmd+]` |
| 折叠 / 展开目录 | `⌥Return`、点击三角，或目录没有图片时的 `←` / `→` |
| 调整窗格宽度 | 拖动目录栏与预览、预览与信息面板之间的分界线 |
| 折叠 / 展开胶片条 | 点击标题栏右侧的箭头（折叠后只留 28pt 标题栏） |
| 隐藏 / 显示目录栏 | `Ctrl+Cmd+S`，或工具栏最左侧的按钮、菜单「查看」里的开关（再次点击恢复）；折叠后拖窗口左缘 8pt 宽的边缘也能重新拉开并调宽 |
| 隐藏 / 显示信息面板 | 工具栏最右侧的按钮，或菜单「查看 → 显示信息面板」 |
| 禅模式 | `F`：一键隐藏 / 恢复左右侧栏、胶片条和 HUD；搜索框输入时 `F` 保持字符输入 |
| HUD | `Cmd+D`、工具栏 HUD 按钮或「查看 → 显示 HUD」：默认关闭；显示内容 / 显示 / 潜在 headroom、色彩空间、位深、增益图参数，调试区还显示当前 SDR→HDR 推理耗时/缓存状态 |
| 搜索目录 | 左栏顶部搜索框，按名称定位并选中目录 |
| 直方图模式 | 右侧「直方图」标题旁切换「亮度 / RGB」 |
| 编辑快捷键 | 标准编辑菜单：`Cmd+A` 全选、`Cmd+C` 复制、`Cmd+V` 粘贴；搜索框和可选中的参数值可用 |
| 缩放 / 平移 / 复位 | 滚轮或捏合 / 拖拽 / 双击 |
| 播放 / 暂停（动画） | `空格`，或底部播放条的按钮 |
| 上一帧 / 下一帧 | `,` / `.`，或拖动播放条进度 |
| 重新扫描 | `Cmd+R` |
| 缩放适配 | 菜单「查看 → 缩放适配」：适应窗口 / 实际像素 1:1 / 填充窗口 |
| 背景样式 | 菜单「查看 → 背景样式」：跟随主题（默认，深色炭灰 / 浅色暖灰）/ 白色 / 灰色 / 黑色 / 自定义（调色板选色） |
| 缩略图尺寸 | 菜单「查看 → 缩略图尺寸」：小 / 中（跟随条高）/ 大；网格分组颗粒用网格顶部的「全部 / 年 / 月」开关或触控板捏合切换 |
| 外观 | 菜单「设置 → 外观」：跟随系统 / 浅色 / 深色（持久化） |
| 内存缓存上限 | 菜单「设置 → 内存缓存上限」，默认取物理内存的 1/4（限制 2–8GB） |
| 预取与内存压力 | 菜单「设置 → 预取与内存压力」：可关闭图片预取、SDR→HDR 邻图预取、内存压力时自动暂停预取；警告时取消在途预取，严重压力时释放 gain map 缓存；也可手动「清理 SDR→HDR 缓存」。关闭 SDR→HDR 开关不会清缓存，重新打开会复用 |
| 大图解码 | 菜单「设置 → 大图解码」：默认全尺寸上限长边 ≤ 8192；静态 ImageIO 大图先出 4096 代理，1:1 或放大到 100% 自动请求上限尺寸 |
| SDR→HDR | 右侧 inspector 的全局「SDR→HDR」开关（默认关闭，跨启动保持）+ 11 档强度滑杆（默认 50%）；仅 SDR 静态图可用，首次生成后台进行，滑杆不重新推理；开启时会为邻图预取后台生成 gain map |
| 调整与保存 | inspector 的「调整」默认折叠，展开后按 Lightroom 顺序显示曝光 / 对比度 / 高光 / 阴影 / 白点 / 黑点；调整参数按图片身份持久化，切换/重启后恢复，双击左侧名称重置单项，右侧只编辑数值（EV/% 固定），悬停用 ↑/↓ 微调（Shift 加速）。`Cmd+S` 或右键「保存图像…」可保存 HDR PNG（16-bit BT.2020 PQ）或 SDR PNG/JPEG，包含当前编辑与 SDR→HDR gain map |
| 网格排序 | 网格顶部排序菜单支持文件名 / 拍摄日期 / 创建日期 / 修改日期 / 文件大小，旁边的 ↑/↓ 切换正反序；平铺和分组模式共用该排序 |
| 网格日期分组 | 默认平铺；切换到「年 / 月」后按日期分组，组头可点击折叠/展开，触控板捏合也会切换分组颗粒并调整缩略图大小。有 EXIF `DateTimeOriginal`/TIFF 拍摄时间时用拍摄时间，否则用文件修改时间，修改时间缺失时用创建时间；最新的组在前 |
| 文件右键菜单 | 图像区和胶片条/网格缩略图：复制文件名、复制路径、Finder 中显示、移到废纸篓、保存图像；单图模式首项为「切换到网格模式」，网格模式首项为「在单张视图打开」 |

## 格式支持

| 格式 | 解码路径 | HDR |
|---|---|---|
| HEIC / HEIF | ImageIO | ISO 21496-1 增益图自融合；也可回退系统 HDR 解码 |
| AVIF | ImageIO | 同上 |
| JPEG XL | libjxl（保留原始编码） | PQ / HLG 原样进入管线 |
| JPEG | ImageIO；Ultra HDR 走 libultrahdr | Ultra HDR 增益图 |
| PNG | ImageIO | 8/16-bit |
| TIFF | ImageIO | 含 32-bit float |
| OpenEXR | ImageIO | 32-bit float，headroom 按峰值估算 |
| Radiance HDR | ImageIO | RGBE |
| JPEG 2000 | ImageIO | 8/16-bit 读取 |
| RAW | `CIRAWFilter` | DNG / ARW / CR2 / CR3 / NEF / RAF / ORF / RW2 等 |

多帧与动画：HEICS、动画 AVIF / WebP、GIF、APNG、多页 TIFF 与动画 JXL 都支持播放，打开即循环；
播放条可播放/暂停、拖动进度和逐帧（空格、`,`、`.`）。PFM、DPX/Cineon 尚未接入。

## 从源码构建

依赖：Xcode 16+（macOS 15 SDK）、[XcodeGen](https://github.com/yonaskolb/XcodeGen)、CMake / Ninja / pkg-config。

```bash
brew install xcodegen cmake ninja pkg-config
git clone <this repo> && cd hdviewer_mac
./scripts/build-deps.sh      # vcpkg 编译 libjxl / brotli / highway / lcms / libjpeg-turbo + libultrahdr
xcodegen generate
open HDRViewer.xcodeproj
```

SDR→HDR 的 Core ML 模型已放在 `HDRViewer/Resources/GMNet.mlpackage`，正常构建不需要 Python。
若要从 GMNet 权重重新生成模型，使用带 `torch` / `coremltools` 的 Python 环境：

```bash
python3 scripts/gmnet_export.py \
  --gmnet-root /path/to/GMNet_git/codes \
  --checkpoint /path/to/GMNet_git/checkpoints/G_realworld.pth \
  --output HDRViewer/Resources/GMNet.mlpackage
```

`build-deps.sh` 首次运行会 clone vcpkg 并源码编译依赖，约 10–20 分钟、占用约 3GB；产物在 `vendor/`，已被 git 忽略。
之后 `xcodegen generate` 会生成 `HDRViewer.xcodeproj`（工程文件也不入库）。

命令行构建：

```bash
xcodebuild -project HDRViewer.xcodeproj -scheme HDRViewer -configuration Release build
```

### 打包 Release

```bash
./scripts/package-release.sh                 # 输出 dist/HDRViewer-<版本>-macos15-arm64.zip
VERSION=0.2 ./scripts/package-release.sh     # 覆盖版本号
```

脚本会构建 Release、校验每个 Mach-O 的 arm64 切片与 ad-hoc 签名、收集第三方许可并压缩；
结束时打印体积与 SHA256，可直接贴到 Release 说明里。

### 测试

```bash
xcodebuild test -project HDRViewer.xcodeproj -scheme HDRViewer -derivedDataPath build
```

测试素材全部在运行时生成（PNG / JPEG / HEIC / AVIF 增益图 / float TIFF / JXL / Ultra HDR / EXR / Radiance / JP2），
覆盖线性 BT.2020 数值、headroom、EXIF 方向、`rgba16Float` 纹理回读，以及 GMNet gain map 的线性域应用。
真实 RAW 素材不入库，需要时指定目录：

```bash
HDRVIEWER_TEST_SAMPLES=~/Pictures/2025/04 xcrun xctest \
  build/Build/Products/Debug/HDRViewerTests.xctest
```

### 图像基准集

[`Tests/Fixtures/Baseline`](Tests/Fixtures/Baseline) 收录了 24 个重命名后的典型样本：JPEG/PNG/WebP/HEIC/HEIF/AVIF/JXL/TIFF/DNG，以及 GIF/APNG/BMP/PSD/JP2/EXR/Radiance/Ultra HDR/ISO gain map/16-bit/float HDR 等变体。`BaselineFixturesTests` 会让每个文件走一遍 `DecodePipeline`，清单与观测 metadata 见 [`manifest.json`](Tests/Fixtures/Baseline/manifest.json)。

## 已知限制

- 未开启 App Sandbox：发布形态是 GitHub 直发的 ad-hoc 签名包，不走 Mac App Store
- 仅 arm64：当前不提供 Intel 预编译包
- RAW 的内容 headroom 固定按 4.0 估计，没有按实际高光统计
- float TIFF 经 ImageIO 解码后不带色彩空间，按线性直通
- 超过 8192 长边的 JXL 默认按整数倍代理解码（不分配全尺寸缓冲），100% 查看会略软，可在设置里切回全尺寸
- 单帧且超过 16MP 的 ImageIO 大图（JPEG/HEIC/AVIF/WebP/TIFF 等）先按长边 ≤4096 出代理，选 1:1 或手动放大到 100% 后再解码上限尺寸；适应窗口时画面是代理分辨率
- Ultra HDR JPEG、RAW 和动画仍由各自解码器全尺寸输出，未接入两阶段代理
- SDR→HDR 保存为 **16-bit BT.2020 PQ PNG** 或 SDR PNG/JPEG；暂不写 ISO 21496-1 gain map 容器（AVIF/Ultra HDR）。Core ML 模型固定 2048×2048 输入（实际内容按长边 1/2 缩小后左上对齐、边缘填充），小图也走同一 square；导出长边上限 4096；8K 源图先复用 4096 代理。全局开关默认关闭、跨启动保持，强度 10% 一档、默认 50%；已生成 gain map 的缓存不做跨启动持久化
- 全局开关开启时，已解码/预取的邻图会在低优先级队列后台生成 gain map，避免切换时先闪 SDR；网格缩略图不触发推理
- SDR→HDR 开启后 inspector 直方图会按当前 gain map、strength 和基础调整重算；HUD/inspector 的 content headroom 显示生成后的值
- 「每个目录上次查看的那张」只在本次运行内有效，退出后不保留
- 目录树与胶片条之间还没有 Tab 循环，需要点击切换焦点
- 目录只有子目录、没有直接图片时，胶片条会整条隐藏，只显示提示
- EXIF 仅在 ImageIO 解码路径（JPEG/HEIC/TIFF 等）可用，JXL / RAW / Ultra HDR 暂不显示拍摄参数

## 教程

从像素码值、sRGB/PQ/HLG、色彩管理到 EDR 显示和 tone mapping 的入门教程见 [`HDR_IMAGE_TUTORIAL.md`](HDR_IMAGE_TUTORIAL.md)。

## 设计文档

完整技术方案见 [`HDR_VIEWER_DESIGN.md`](HDR_VIEWER_DESIGN.md)：色彩管线、EDR 输出、格式矩阵、缓存策略、实现进展与路线图。

## 许可

本项目源码采用 **Apache License 2.0**，全文见 [`LICENSE`](LICENSE)，署名与归属声明见 [`NOTICE`](NOTICE)。

随包分发的第三方动态库（libjxl、libultrahdr、Brotli、Highway、Little CMS、libjpeg-turbo）各自保留原许可；
GMNet 模型与转换代码使用 MIT 许可。完整清单见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)，
许可全文随每个发布包放在 `Licenses/` 目录。

Apache-2.0 的要点：可以商用、修改、再分发，需保留版权与许可声明、标注修改、附带 `NOTICE` 文件；
不提供任何担保，也不授予商标使用权。

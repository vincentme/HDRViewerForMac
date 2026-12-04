# HDRViewer for Mac

**语言：** 简体中文 · [English](README_en.md)

原生 macOS HDR 图像浏览器。图像统一进入**线性 BT.2020**（`extendedLinearITUR_2020`）浮点工作空间，
完成 gain map 融合和 tone mapping 后写入 `rgba16Float` 的 `CAMetalLayer`，交由系统 EDR 合成器输出。

支持 SDR/HDR 静态图、动画、RAW、Ultra HDR、ISO 21496-1 gain map、基础调整和 HDR/SDR 保存；
也可以对 SDR 静态图运行本地 **GMNet SDR→HDR**。

**文档入口：** [DOCS.md](DOCS.md) · [技术设计](HDR_VIEWER_DESIGN.md) · [SDR→HDR 方案](SDR_TO_HDR_PLAN.md) · [GMNet Spike](SDR_TO_HDR_SPIKE.md) · [HDR 原理教程](HDR_IMAGE_TUTORIAL.md)

**快速导航：** [界面](#界面) · [功能](#功能) · [安装](#安装) · [使用](#使用) · [格式支持](#格式支持) · [从源码构建](#从源码构建) · [已知限制](#已知限制)

## 界面

[![HDRViewer for Mac 中文宣传视频](docs/video/poster_zh.jpg)](docs/video/HDRViewer-for-Mac-promo_zh.mp4)

**宣传视频：** [观看 45 秒中文版宣传视频](docs/video/HDRViewer-for-Mac-promo_zh.mp4)

### 单张视图

![HDRViewer for Mac 单张视图](docs/images/loupe.png)

*目录树、预览、胶片条和右侧信息面板；内容 headroom 超过当前显示范围时，headroom 仪表会提示高光已压缩。截图使用 `Tests/Fixtures/Sample` 样张。*

### 网格视图

![HDRViewer for Mac 网格视图](docs/images/grid.png)

*缩略图网格、文件名筛选、排序和分组控制；图片张数位于网格按钮左侧。截图使用 `Tests/Fixtures/Sample` 样张。*

## 功能

### 浏览与显示

- 本地文件夹递归扫描；左栏目录树、底部悬浮胶片条、右侧 inspector 同步选中。
- 支持 SDR / P3 / Adobe RGB / PQ / HLG / 场景线性内容，不提前裁切色域。
- 按真实内容 headroom 输出；SDR 屏自动做亮度域 tone mapping，HDR 屏交给 EDR。
- 大图两阶段解码：先出长边 ≤4096 代理，1:1 或放大到 100% 时再换全尺寸并保留缩放/平移。
- 网格默认平铺，按文件名升序；支持按文件名 / 拍摄日期 / 创建日期 / 修改日期 / 文件大小排序和正反序。
- 网格支持「全部 / 年 / 月」日期分组、逐组折叠和触控板捏合切换分组颗粒；网格顶部明确标注「分组时间」和「排序依据」。全部（平铺）时隐藏分组时间；按文件名 / 大小排序时分组时间可独立选择拍摄时间 / 修改时间 / 创建时间；按日期排序时分组自动跟随排序日期并隐藏分组时间控件。拍摄时间缺失时回退文件修改时间。
- 网格分组按需读取 EXIF，默认平铺不读取；读取最多 4 路并发，切目录会取消旧任务。
- 网格支持按文件名即时筛选；`Cmd+F` 在网格中聚焦筛选框，在单张模式中聚焦目录搜索。
- 每个目录最后查看的图片会跨会话记住（最多 512 个目录）；文件改名后优先按文件身份跟随，文件被删除时回退到原索引或第一张。
- 网格分组日期（EXIF 拍摄时间/文件时间）会持久化缓存；同一会话最近 4 个目录的扫描结果和分组结果也会复用（扫描缓存 30 秒），返回目录直接恢复网格，缓存只存列表/日期，不存图像或缩略图。
- Finder 右键集成（需启用 Finder 扩展）：文件夹或 Finder 空白处可直接「在 HDRViewer for Mac 中打开」。
- 可以把文件夹（或支持的图片文件）直接拖到 HDRViewer for Mac 窗口打开。

### 编辑与保存

- 曝光、对比度、高光、阴影、白点、黑点六个基础调整实时作用于渲染。
- 调整参数按图片身份持久化到 `~/Library/Application Support/HDRViewer/adjustments.json`，切换图片、文件夹和重启后恢复。
- 双击调整项名称重置单项；右侧数值可直接输入（EV/% 固定不可编辑）；悬停时用 ↑/↓ 微调，Shift 加速。
- `Cmd+S` 或右键「另存为…」保存副本；保存时可选择 HDR PNG（16-bit BT.2020 PQ）、SDR PNG、SDR JPEG。
- 右键/文件菜单还提供「另存为并删除原图…」：副本保存成功后二次确认，再把原图移到废纸篓；若保存目标就是原图路径则拒绝删除。
- 保存包含当前 SDR→HDR gain map、strength 和基础调整；当前不写 AVIF/Ultra HDR 的 gain map 容器。
- 右键菜单支持复制图像（当前调整/HDR 效果的 SDR PNG）、复制文件 URL、复制文件名/路径、Finder 显示、移到废纸篓；单图模式可直接切换到网格。
- 解码失败会显示错误和“重试”按钮；系统内存压力时优先保留当前图，并裁剪非当前图的解码缓存。

### SDR→HDR

- 使用本地 Core ML GMNet（`G_realworld`），一次推理生成单通道 gain map。
- 原生 HDR 图（内容 headroom > 1.01）不需要 SDR→HDR 时，信息面板会整块隐藏强度控件；SDR 图仍保留开关和强度调节。
- 强度 11 档（0–100%，默认 50%）；改变强度只更新 shader uniform 和 headroom，不重新推理。
- 全局开关默认关闭但跨启动保持；开启后已解码/预取的邻图会在低优先级队列后台生成 gain map。
- gain map 缓存在内存中（32 张 / 512MB），不做跨启动持久化；解码和 gain map 都不落盘。
- 仅对 SDR 静态图启用；HDR/RAW/动画走原路径；网格和胶片条不触发推理。
- 推理等待期间在图像顶部显示「正在生成 SDR→HDR…」进度胶囊；不依赖信息面板或工具栏，禅模式 / 全屏下同样可见。
- HUD 调试信息拆分显示执行 / 排队 / 渲染 / 填数 / 推理 / 后处理耗时；缓存命中时仍保留首次耗时。
- 输入展开与 gain map 后处理使用 Accelerate/vImage；2048 档实测总耗时约 0.6–0.9s（M2 Max，随负载和热状态波动）。

### 界面与辅助

- HUD 显示内容/显示 headroom、屏幕亮度档位、色彩空间（色域 · 传递函数，如「BT.2020 · HLG」「Display P3 · sRGB」）、源位深与解码位深（不同时标注为「10-bit 源 / 16-bit 解码」）、gain map 参数，以及 SDR→HDR 推理耗时/缓存状态。潜在 headroom 是屏幕固定能力（常见 16×），只在仪表 tooltip 中展示。
- 右侧 inspector 支持亮度/RGB 直方图、内容/显示 headroom、EXIF、文件信息和调整。headroom 共用一条刻度：蓝条是图像高光余量，绿色竖标是当前屏幕可显示范围；同时显示系统亮度档位。内容超过显示时高光会被压缩，并在仪表中显示「HDR 高光已压缩」；SDR 显示范围会明确标出。亮度/参考模式/热状态会影响屏幕有效的显示 headroom；屏幕最大潜力在 tooltip/HUD 中。
- 中文/英文跟随系统；暗色/浅色/跟随系统外观；`F` 禅模式；目录搜索；动画播放条；幻灯片播放（顺序/随机、子文件夹、间隔、过渡）。

## 系统要求

- macOS 15.0 或更新
- Apple Silicon（当前 Release 包为 arm64）

## 安装

1. 从 [Releases](../../releases) 下载 `HDRViewer-for-Mac-<版本>-macos15-arm64.zip`
2. 解压，把 `HDRViewer for Mac.app`（Finder 显示为 **HDRViewer for Mac**）拖进 `/Applications`
3. 首次打开会被 Gatekeeper 拦截——应用以 ad-hoc 签名分发：
   - 打开「系统设置 → 隐私与安全性」，在底部点「仍要打开」；或
   - 终端执行 `xattr -dr com.apple.quarantine "/Applications/HDRViewer for Mac.app"`
4. 可选 Finder 右键集成：菜单「设置 → Finder 扩展…」打开系统扩展管理，启用 **HDRViewer for Mac Finder**；之后在 Finder 中右键文件夹或窗口空白处，可选择「在 HDRViewer for Mac 中打开」。

   如果右键菜单没有出现，先完全退出 HDRViewer，删除其他位置的旧 `HDRViewer for Mac.app`（例如下载目录或解压目录），只保留 `/Applications/HDRViewer for Mac.app`，重新打开后在终端执行 `killall Finder`，再到系统设置里关闭并重新启用 **HDRViewer for Mac Finder**。macOS 会缓存旧扩展注册，仅覆盖安装有时不会生效。

压缩包内附 `LICENSE`、`NOTICE`、`THIRD_PARTY_NOTICES.md` 与 `Licenses/`。

## 使用

### 浏览与视图

| 操作 | 方式 |
|---|---|
| 打开文件夹 | 菜单「文件 → 打开文件夹…」（`Cmd+O`） |
| 命令行打开 | `open -b com.yunlu.HDRViewer ~/Pictures` 或 `... ~/Pictures/photo.jpg`；也可直接运行 App 内的短名可执行文件 |
| Finder 打开 | 拖文件夹/图片到 Dock 图标，或 `open -b com.yunlu.HDRViewer ~/Pictures` |
| Finder 右键打开文件夹 | 启用「设置 → Finder 扩展…」后，右键文件夹或空白处 →「在 HDRViewer for Mac 中打开」 |
| 拖到窗口打开 | 把文件夹或支持的图片文件拖到 HDRViewer for Mac 窗口 |
| 打开单张 | Finder 右键图片 →「打开方式」→「HDRViewer for Mac」；以父目录为列表并选中该图 |
| 上一张 / 下一张 | `←` / `→`；`Cmd+[` / `Cmd+]` 等价 |
| 首张 / 末张 | `Home` / `End`，或 `Cmd+←` / `Cmd+→`（按当前排序；网格另按当前筛选结果） |
| 切换单张 / 网格 | `E` / `G`，或菜单「查看 → 视图模式」 |
| 网格内导航 | 方向键（分组时在每个年 / 月 section 内独立移动，可跨 section）；Return/Esc 返回单张；双击打开 |
| 单张放大后 Return | 优先回到适应；已适应时 Return 仍按 zen 规则切网格/单张 |
| 查找 / 筛选 | `Cmd+F`：网格聚焦文件名筛选，单张模式聚焦目录搜索 |
| 目录导航 | `⌥↑` / `⌥↓`；点击目录树或使用搜索框 |
| 折叠 / 展开目录 | `⌥Return`、点击三角，或目录无图片时的 `←` / `→` |
| 重新扫描 | `Cmd+R` |
| 动画播放 | 空格播放/暂停；`,` / `.` 上一帧/下一帧，或拖动播放条 |
| 旋转 | 工具栏左右箭头、菜单「浏览 → 旋转」，或图片右键；按图片保存，缩略图与侧栏玻璃底色同步 |
| 幻灯片 | 工具栏 / 菜单「幻灯片播放…」先弹设置（顺序/随机、是否含子文件夹、间隔、过渡、沉浸模式，跨会话保存）；`P` 直接按已保存设置开始/继续/停止；播放中底部悬浮条可上一张/暂停/下一张/停止，空格暂停/继续，3 秒无操作自动隐藏。下一张解码 / AI HDR 未就绪时自动短暂等待，避免硬切闪烁。开启沉浸模式时进入全屏 + 禅模式；`Esc` 只退出全屏、`F` 只退出禅模式，都不会停止幻灯片；停止播放后恢复到开始前的全屏 / 禅模式状态 |

### 显示与布局

| 操作 | 方式 |
|---|---|
| 缩放 / 平移 / 复位 | 滚轮或捏合 / 拖拽；双击：已放大时回到适应并复位平移，未放大时在适应 ↔ 1:1 间切换 |
| 缩放适配 | 菜单「查看 → 缩放适配」：适应窗口 / 1:1 / 填充 |
| 背景样式 | 菜单「查看 → 背景样式」：跟随主题 / 白 / 灰 / 黑 / 自定义 |
| 缩略图尺寸 | 菜单「查看 → 缩略图尺寸」：小 / 中 / 大 |
| 网格分组 | 网格顶部「全部 / 年 / 月」或触控板捏合；「分组时间」下拉框可选拍摄 / 修改 / 创建。全部（平铺）时隐藏分组时间；按日期排序时分组自动跟随排序日期，并隐藏分组时间 |
| 排序 | 单张模式在胶片条右上角，网格模式在网格顶部；两处共用同一排序与方向，胶片条和 ←/→ 切图顺序一致 |
| 网格筛选 | 网格顶部筛选框，按文件名/相对路径即时过滤 |
| 折叠 / 展开胶片条 | 点击标题栏右侧箭头 |
| 隐藏 / 显示目录栏 | `Ctrl+Cmd+S`、工具栏按钮或「查看」菜单 |
| 隐藏 / 显示信息面板 | 工具栏按钮或「查看 → 显示信息面板」；折叠后可从窗口右缘 8pt 命中带按下展开并拖动调宽 |
| HUD | `Cmd+D`、工具栏按钮或「查看 → 显示 HUD」 |
| 禅模式 | `F`：收起左右侧栏、工具栏、胶片条和 HUD，预览铺满窗口；文本输入时放行字符 |
| 直方图模式 | 右侧「直方图」标题旁切换亮度 / RGB |
| 外观 | 菜单「设置 → 外观」：跟随系统 / 浅色 / 深色 |

### 编辑、保存与网格

| 操作 | 方式 |
|---|---|
| 调整 | inspector「调整」：曝光 / 对比度 / 高光 / 阴影 / 白点 / 黑点 |
| 单项重置 | 双击左侧调整名称 |
| 精确输入 | 点击右侧数字输入；EV/% 为固定单位 |
| 微调 | 鼠标悬停调整项后 ↑/↓；Shift 加速 |
| 保存 | `Cmd+S` 或右键「另存为…」 |
| 保存并替换原图 | 右键/文件菜单「另存为并删除原图…」，保存成功后二次确认 |
| 右键文件操作 | 复制图像 / 文件 URL、复制文件名 / 路径、Finder 显示、移到废纸篓、另存为 |
| 网格分组折叠 | 点击「年 / 月」组头 |
| 设置缓存 | 「设置 → 内存缓存上限 / 缓存与预取 / 解码」 |

## 格式支持

| 格式 | 解码路径 | HDR |
|---|---|---|
| HEIC / HEIF | ImageIO | ISO 21496-1 gain map 自融合；可回退系统 HDR 解码 |
| AVIF | ImageIO | 同上 |
| JPEG XL | libjxl（保留原始编码） | PQ / HLG 原样进入管线 |
| JPEG | ImageIO；Ultra HDR 走 libultrahdr | Ultra HDR gain map |
| PNG | ImageIO | 8/16-bit |
| TIFF | ImageIO | 含 32-bit float |
| OpenEXR | ImageIO | 32-bit float，headroom 按峰值估算 |
| Radiance HDR | ImageIO | RGBE |
| JPEG 2000 | ImageIO | 8/16-bit 读取 |
| RAW | `CIRAWFilter` | DNG / ARW / CR2 / CR3 / NEF / RAF / ORF / RW2 等 |

多帧与动画：HEICS、动画 AVIF / WebP、GIF、APNG、多页 TIFF、动画 JXL。
PFM、DPX/Cineon 尚未接入。

## 从源码构建

依赖：Xcode 16+（macOS 15 SDK）、[XcodeGen](https://github.com/yonaskolb/XcodeGen)、CMake / Ninja / pkg-config。

```bash
brew install xcodegen cmake ninja pkg-config
git clone <this repo> && cd hdrviewer_mac
./scripts/build-deps.sh      # 编译 libjxl / brotli / highway / lcms / libjpeg-turbo + libultrahdr
xcodegen generate
open HDRViewer.xcodeproj
```

`build-deps.sh` 首次运行会 clone vcpkg 并源码编译依赖，约 10–20 分钟、占用约 3GB；产物在 `vendor/`，已被 git 忽略。
正常构建不需要 Python；SDR→HDR 模型已放在 `HDRViewer/Resources/`，2048 档 `GMNet.mlpackage` 与 1024 档 `GMNet1024.mlpackage`。

### 重新生成 GMNet 模型

```bash
# 2048 档（长边 >2048 的图）
python3 scripts/gmnet_export.py \
  --gmnet-root /path/to/GMNet_git/codes \
  --checkpoint /path/to/GMNet_git/checkpoints/G_realworld.pth \
  --size 2048 \
  --output HDRViewer/Resources/GMNet.mlpackage

# 1024 档（长边 ≤2048 的图）
python3 scripts/gmnet_export.py \
  --gmnet-root /path/to/GMNet_git/codes \
  --checkpoint /path/to/GMNet_git/checkpoints/G_realworld.pth \
  --size 1024 \
  --output HDRViewer/Resources/GMNet1024.mlpackage
```

需要带 `torch` / `coremltools` 的 Python 环境；模型转换约束见 [SDR_TO_HDR_PLAN.md](SDR_TO_HDR_PLAN.md) 和 [SDR_TO_HDR_SPIKE.md](SDR_TO_HDR_SPIKE.md)。

### 构建、测试、打包

```bash
# Debug 命令行构建
xcodebuild -project HDRViewer.xcodeproj -scheme HDRViewer -configuration Debug build

# 测试
xcodebuild test -project HDRViewer.xcodeproj -scheme HDRViewer -derivedDataPath build  # 151 tests

# 编辑菜单 Cmd+F：网格筛选文件名 / 单张搜索目录
# CI：.github/workflows/ci.yml 在 macOS 15 上跑依赖构建、测试和 Release 编译

# Release 包
./scripts/package-release.sh                 # dist/HDRViewer-for-Mac-<版本>-macos15-arm64.zip
VERSION=0.2 ./scripts/package-release.sh     # 覆盖版本号
```

测试素材在运行时生成，仓库另有 24 个 baseline fixtures（见 [`manifest.json`](Tests/Fixtures/Baseline/manifest.json)）和 6 张 [`Tests/Fixtures/Sample`](Tests/Fixtures/Sample) 界面样张（由 Vincentme 拍摄，CC BY 4.0；见[许可](#许可)）。
真实 RAW 素材不入库，可用 `HDRVIEWER_TEST_SAMPLES=~/Pictures/2025/04` 指定目录。

## 已知限制

- 未开启 App Sandbox，发布形态是 GitHub 直发的 ad-hoc 签名包；仅 arm64。
- RAW 内容 headroom 固定按 4.0 估算；float TIFF 经 ImageIO 解码后无色彩空间，按线性直通。
- 超过 8192 长边的 JXL 默认整数倍代理解码；单帧 >16MP 的 ImageIO 大图先出 4096 代理，适应窗口可能略软。
- Ultra HDR JPEG、RAW、动画没有两阶段代理；8K 图仍由各自解码器全尺寸输出。
- SDR→HDR 只支持 SDR 静态图；保存为 HDR PQ PNG 或 SDR PNG/JPEG，暂不写 ISO 21496-1 / AVIF / Ultra HDR gain map 容器。
- 解码和 gain map 缓存只在内存，重启后重算；调整参数持久化，缩略图有磁盘缓存。
- 网格支持单选和文件名筛选，不做多选或递归图片列表；分组日期解析需要遍历当前目录元数据，超大目录以平铺模式最快。
- 「每个目录上次查看的那张」持久化到 Application Support，跨会话有效；EXIF 仅 ImageIO 路径可读，JXL/RAW/Ultra HDR 暂无拍摄参数。

## 文档

完整文档导航见 [DOCS.md](DOCS.md)。常用入口：

- [技术设计与实现状态](HDR_VIEWER_DESIGN.md)
- [SDR→HDR 当前方案](SDR_TO_HDR_PLAN.md)
- [GMNet Spike 历史记录](SDR_TO_HDR_SPIKE.md)
- [HDR 原理教程](HDR_IMAGE_TUTORIAL.md)

## 许可

本项目源码采用 **Apache License 2.0**，全文见 [`LICENSE`](LICENSE)，署名与归属声明见 [`NOTICE`](NOTICE)。

随包分发的第三方动态库（libjxl、libultrahdr、Brotli、Highway、Little CMS、libjpeg-turbo）各自保留原许可；
GMNet 模型与转换代码使用 MIT 许可。完整清单见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)，
许可全文随每个发布包放在 `Licenses/` 目录。

### 样张许可

[`Tests/Fixtures/Sample`](Tests/Fixtures/Sample) 中的 6 张照片由 **Vincentme** 拍摄，采用
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) 许可。可以自由复制、分发、修改和商用，
但需要保留署名、附上许可链接，并注明是否做过修改。该许可仅适用于这些样张照片，不改变源代码的 Apache-2.0 许可；
详见 [`Tests/Fixtures/Sample/LICENSE.md`](Tests/Fixtures/Sample/LICENSE.md)。

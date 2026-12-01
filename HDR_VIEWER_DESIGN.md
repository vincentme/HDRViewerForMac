# HDR Viewer for macOS 技术方案

> 版本：0.1（Draft）
>
> 日期：2026-11-29
>
> 目标平台：macOS 15+（设计和当前源码构建均为 15.0）
>
> 核心输出色彩空间：`extendedLinearITUR_2020`

## 0. 摘要

本文档描述一个 macOS 原生 HDR 图像浏览器的完整技术方案。

核心决策只有一句话：**所有图像在内部统一转换到线性 BT.2020（`extendedLinearITUR_2020`）浮点工作空间，完成增益图融合和 tone mapping 后，以 `rgba16Float` 写入 `CAMetalLayer`，交给 macOS EDR 合成器输出。**

这样做的直接收益：

- BT.2020 是 PQ（BT.2100）和 HLG（BT.2100）的原生原色空间，HDR 内容不需要先缩到 P3。
- P3、sRGB、Adobe RGB 内容都能转换进来，不会被工作空间裁色域。
- `extendedLinearITUR_2020` 允许分量小于 0、大于 1，天然适合 EDR 的扩展范围。
- 输出层始终是线性 BT.2020，不需要在 PQ/HLG/线性之间反复编码。

代价是：在只覆盖 P3 的 Mac 面板上，系统会把 BT.2020 映射到面板色域，超出部分由 ColorSync 处理。对浏览器类应用这是可接受的；如果要做色彩关键型比对，再在输出前自己做一次到显示器色彩空间的转换。

---

## 1. 目标与非目标

### 1.1 目标

- 支持静态图像格式：HEIC/HEIF、AVIF、JPEG XL、WebP、JPEG（含 Ultra HDR）、PNG、TIFF（含 float TIFF）、JPEG 2000、OpenEXR、Radiance HDR、PFM。
- 支持 alpha/透明通道：AVIF、HEIC/HEIF、JPEG XL、PNG、WebP；HDR 内容同样保留 alpha。
- 支持多帧/动画：GIF、APNG、animated WebP、animated AVIF、animated JXL、HEICS、multi-page TIFF、MPO。
- 支持 RAW：DNG（含 Apple ProRAW）、CR2/CR3、NEF、ARW、RAF、ORF、RW2、PEF、SRW 等（取决于解码器覆盖）。
- 可选专业/领域格式：DPX/Cineon、PSD（合成图）、JPEG XR、DICOM、FITS；不阻塞主流程。
- 本地文件夹浏览：只支持用户选择的本地文件夹，提供“仅当前文件夹”和“包含所有子目录”两种范围模式。
- 支持 HDR：
  - PQ（SMPTE ST 2084 / BT.2100）
  - HLG（BT.2100）
  - 基于增益图的方案：ISO 21496-1、Apple Adaptive HDR、Google Ultra HDR
  - 场景线性浮点：OpenEXR
- 正确感知显示器 EDR headroom，在 SDR 屏、HDR 屏、HDR 关闭时都能正确显示。
- 浏览体验：缩放、平移、适应窗口、100% 像素检视、上一张/下一张、元数据面板。
- 可扩展的解码器抽象：后续可以替换 ImageIO、增加 libavif/libheif 的精确路径。

### 1.2 非目标

- 图像编辑（调色、修复、导出）。
- 视频播放。
- 跨平台。Windows/Linux 版本不在本文档范围内。
- 完整的色彩管理 SDK。ICC 解析、LUT 转换优先交给 ColorSync/Core Image。
- 矢量/文档格式（SVG、PDF）不做完整支持；如需只做栅格化预览。
- 系统照片库（Photos.app/PhotoKit）集成与云相册同步；首版只浏览本地文件夹。
- 应用内相册/收藏夹管理；不建立自己的图库数据库。
- Mac App Store 上架与沙盒化改造：发布形态是 GitHub（源码 + 预编译包），不启用 App Sandbox；目标是 universal + Developer ID 公证直发，详见 12.6。

---

## 2. 关键决策

| 决策 | 选择 | 理由 |
|---|---|---|
| 工作色彩空间 | 线性 BT.2020（float32） | PQ/HLG 原生原色；P3/sRGB 是子集；扩展范围 |
| 输出色彩空间 | `extendedLinearITUR_2020` | 与工作空间一致，避免输出前再转换 |
| 渲染后端 | Metal + `CAMetalLayer` / `MTKView` | 16-bit float、EDR、可控 tone mapping |
| 像素格式 | `.rgba16Float` | 支持 >1.0，避免 8/10-bit 中间量化 |
| UI | Swift + AppKit，`MTKView` 承载画布 | 原生 EDR API 全部可用，依赖少 |
| 浏览范围 | 仅本地文件夹；始终递归扫描子目录 | 不接入 Photos.app，不做应用内图库 |
| 解码（MVP） | ImageIO + libjxl + libultrahdr + CIRAWFilter | 最快覆盖主流格式与 HDR/RAW |
| 解码（增强） | libavif + libheif | 需要原始位深、gain map 精确控制时替换 |
| 增益图 | 自研融合（Metal），参考 ISO 21496-1 | 需要按显示器 headroom 实时变化 |
| Tone mapping | 自研 Metal，BT.2390 EETF 为参考 | `CAMetalLayer` 不会自动 tone map |
| 色彩管理 | ICC 走 ColorSync/Core Image，简单矩阵走 shader | 兼顾准确性与性能 |
| 最低系统 | macOS 15 | libjxl / libultrahdr 均由源码按 minos 15.0 编译 |

---

## 3. 总体架构

```text
┌──────────────────────────────────────────────────────────────┐
│                         App Shell                            │
│  AppKit 窗口 / 工具栏 / 文件浏览器 / 元数据面板 / 状态栏      │
└───────────────────────────────┬──────────────────────────────┘
                                │ URL / 选择事件
                                ▼
┌──────────────────────────────────────────────────────────────┐
│                     DecodeService（后台队列）                 │
│  格式探测 → 选择解码器 → 解码 → 统一到线性 BT.2020           │
│                                                              │
│  ImageIO       HEIC/AVIF/JPEG/PNG/WebP/...                  │
│  libjxl        JPEG XL                                      │
│  libultrahdr   Ultra HDR JPEG                               │
│  CIRAWFilter   RAW（默认）                                   │
│  LibRaw        RAW（可选，跨平台/更多控制）                   │
│  libavif       AVIF（精确路径，可选）                        │
│  libheif       HEIC/HEIF（精确路径，可选）                   │
└───────────────────────────────┬──────────────────────────────┘
                                │ DecodedImage
                                ▼
┌──────────────────────────────────────────────────────────────┐
│                      Image Model / Cache                     │
│  base: MTLTexture(rgba16Float, linear BT.2020)              │
│  gainMap: MTLTexture?(r8/r16, log2 gain)                    │
│  metadata: primaries/transfer/headroom/mDCv/cLLi/orientation │
└───────────────────────────────┬──────────────────────────────┘
                                │
                                ▼
┌──────────────────────────────────────────────────────────────┐
│                     Renderer（Metal）                        │
│  1. 采样 base + gain map                                     │
│  2. 增益图融合（按 display headroom 加权）                    │
│  3. tone mapping（内容 headroom → 显示 headroom）            │
│  4. 输出线性 BT.2020 到 drawable                             │
└───────────────────────────────┬──────────────────────────────┘
                                │
                                ▼
┌──────────────────────────────────────────────────────────────┐
│  CAMetalLayer                                                │
│  wantsExtendedDynamicRangeContent = true                     │
│  pixelFormat = .rgba16Float                                  │
│  colorspace = extendedLinearITUR_2020                        │
└───────────────────────────────┬──────────────────────────────┘
                                │
                                ▼
                    macOS EDR compositor
                                │
                                ▼
                          Display / Panel
```

### 3.1 模块职责

| 模块 | 职责 |
|---|---|
| `AppShell` | 窗口、菜单、打开文件、拖放、键盘快捷键 |
| `Browser` | 本地文件夹导航（当前文件夹/递归子目录）、缩略图、预取 |
| `DecodeService` | 格式探测、解码、色彩空间归一化、取消与错误处理 |
| `ImageModel` | 像素、元数据、gain map、方向、内容 headroom |
| `ColorPipeline` | 传递函数、色域矩阵、增益图、tone mapping |
| `Renderer` | Metal 管线、异步纹理上传、缩放/平移、EDR 输出 |
| `Cache` | 解码结果 LRU、缩略图缓存、内存预算 |
| `MetadataInspector` | 位深、原色、传递函数、headroom、gain map 参数 |

### 3.2 浏览范围

只浏览本地文件夹，不接入 Photos.app。用户选择一个根文件夹后**始终递归扫描**子目录，
目录树展示层级；胶片条只显示当前目录的直接图片。不再提供「当前文件夹 / 包含子目录」切换——
树本身就是递归结构，两种模式只会让同一份数据出现两套入口。

| 内容 | 行为 |
|---|---|
| 扫描 | `FileManager.enumerator(...)` 递归枚举，跳过隐藏文件、package 与符号链接 |
| 目录树 | 按相对路径建树，根目录也是可见行；徽标为本目录直接图片数 |
| 胶片条 | 只显示选中目录的直接图片；没有直接图片时整条隐藏 |
| 目录改名 / 删除 | FSEvents 增量 + `fileID` 配对，迁移前缀而不重新枚举子树 |

统一规则：

- 默认跳过隐藏文件（`.skipsHiddenFiles`）。
- 默认跳过 package 目录（`.skipsPackageDescendants`），避免进入 `.app`、`.photoslibrary`、`.rtfd` 等。
- 默认不跟随符号链接；如需跟随，用 inode/URL 去重，避免循环。
- 只列出可解码的图像；用支持的 UTI/扩展名白名单过滤，不依赖 `UTType.image` 单一判断。
- 递归模式下，列表项显示相对于根目录的路径，避免同名文件无法区分。
- 枚举在后台进行，结果增量返回，可取消；不要在主线程遍历大目录。
- 无权限的子目录跳过并计数，不中断整个枚举。
- 排序默认按文件名自然排序；可切换修改时间/拍摄时间。
- 树里只展示目录（根目录也是一个节点）：图片不再出现在树里，统一放进胶片条。
- 目录徽标是本目录**直接**包含的图片数，与胶片条一致；含子目录的总数只用于胶片条的空状态提示。
- 选中目录后胶片条换成该目录的直接图片，并自动选中「该目录上次查看的那张」；从没看过就选第一张。
- Finder「打开方式」/命令行传单张图片：以父目录为根扫描，扫描完成后优先选中该文件并切到单张；`Info.plist` 以 `LSHandlerRank = Alternate` 注册 `public.image`、JXL 和常见 RAW UTI，不抢系统默认图片查看器。
- 不启用 App Sandbox（发布形态是 GitHub 直发，见 12.4），根文件夹直接持久化路径；若将来上架 Mac App Store，改为 security-scoped bookmark，根目录内的子目录随根授权可读。
- 首版用“手动刷新”；文件系统监听（FSEvents）作为后续增强。

### 3.3 键盘与鼠标约定

| 操作 | 行为 |
|---|---|
| ↑ / ↓ | 单张模式下普通上下键不移动目录；⌥↑ / ⌥↓ 显式移动选中目录；网格模式下由网格接管 |
| ← / → | 当前目录有图片时直接切上一张 / 下一张；没有图片时沿用 `NSOutlineView` 原生折叠 / 展开 |
| 网格模式方向键 | 始终移动网格选中项，不依赖当前第一响应者 |
| 网格模式 Return / Esc | 回到单张视图 |
| Return | 单张 ↔ 网格循环切换；网格内为打开选中项 |
| ⌥Return | 展开 / 折叠选中的目录（原 Return 行为） |
| 空格 / `,` / `.` | 播放暂停 / 上一帧 / 下一帧 |
| `G` / `E` | 切换网格视图 / 单张视图；文本输入获得焦点时放行字符 |
| 网格内方向键 | 按当前列数移动选中项，不跨行、不绕回；自动滚动跟随并避开底部悬浮胶片条 |
| 网格内双击 | 打开选中项并切回单张视图 |
| 网格内 Esc | 返回单张视图（Return 已可循环，Esc 作为备用） |
| 点击目录 | 选中目录，胶片条换成该目录的图片并回到上次查看的那张；焦点留在目录树 |
| 点击缩略图 | 切换预览；单张时焦点回到目录树，网格时回到网格（延后一帧，避开 AppKit 在 mouseDown 后恢复焦点） |
| `Cmd+[` / `Cmd+]` | 当前目录内上一张 / 下一张（菜单等价） |
| `Cmd+R` | 重新扫描当前文件夹 |
| 鼠标滚轮 / 捏合 | 缩放 |

### 3.4 查看菜单

「查看」菜单集中可见性与显示模式；「浏览」菜单只保留导航与播放。

| 分组 | 选项 |
|---|---|
| 可见性 | 显示/隐藏目录栏（外层侧栏）、信息面板、胶片条、调试信息 |
| 视图模式 | 网格视图（`G`）/ 单张视图（`E`），两段互斥并带勾选 |
| 缩放适配 | 适应窗口（默认）/ 实际像素 1:1 / 填充窗口（裁切） |
| 背景样式 | 跟随主题（默认，深色炭灰 / 浅色暖灰）/ 白色 / 灰色 / 黑色 / 自定义（NSColorPanel 选色，持久化） |
| 缩略图尺寸 | 小 / 中（跟随条高，默认）/ 大 |

四项显示偏好写入 `ViewPreferences`（UserDefaults），启动时应用到视图。

「设置」菜单另有：外观（跟随系统 / 浅色 / 深色，写入 `HDRViewer.appearance`，默认跟随系统）、内存缓存上限、大图解码。

### 3.5 窗口布局

统一工具栏 + 三栏：左「全高目录树」、中「预览 + 胶片条」、右「信息 inspector」。
窗口使用 `.fullSizeContentView` + 透明标题栏；侧栏与检查器全高，预览从工具栏下方开始。
两侧分隔线可拖动改宽度，宽度与检查器折叠状态持久化。

| 区域 | 尺寸 | 行为 |
|---|---|---|
| 工具栏 | 系统统一工具栏 | 侧栏开关、打开 / 最近 / 刷新、居中标题、状态计数、检查器开关 |
| 目录树 | 220–360pt，默认 220pt，全高 | 只留目录；`NSTableView.style = .sourceList`，内嵌圆角选中；底部显示根路径 |
| 预览 | 自适应 | 从工具栏下方开始；缩放 / 平移保持不变 |
| 网格 | 覆盖预览画布 | 当前目录的直接图片，列数随内容宽度自适应；单选 + 文件名，底部为悬浮胶片条留白；隐藏 Metal 预览层，避免暗色下残留层盖住网格 |
| 胶片条 | 默认 112pt；折叠 28pt；悬浮在预览底部（左右/底部 16pt） | 当前目录的直接图片，横向缩略图；玻璃背景 + 阴影；选中项与预览同步；没有直接图片时整条隐藏 |
| 信息 inspector | 260–360pt，全高 | 名称、尺寸、位深、帧、色彩空间、headroom、方向、代理；有 EXIF 时追加「拍摄」分组；支持复制全部与逐行右键复制 |

实现要点：

- 外层 `MainSplitViewController` 用三个 `NSSplitViewItem`：sidebar、content、inspector；侧栏 `allowsFullHeightLayout = true`，检查器用 `NSSplitViewItem(inspectorWithViewController:)`。
- 统一工具栏用 `NSTrackingSeparatorToolbarItem`（`.sidebarTrackingSeparator`）与侧栏分隔线对齐；居中标题用 `centeredItemIdentifiers` 固定。
- 侧栏 / 检查器头部用 `safeAreaLayoutGuide` 避开交通灯与工具栏；预览用安全区上边界，避免图像被工具栏覆盖。
- 窗口底层 `ImageBackdropView` 放当前图像的模糊放大版；侧栏、检查器与工具栏的 `GlassSurfaceView` 采样它，得到「图像在界面后面」的观感，预览本身仍是清晰 Metal 图。
- 浮动播放条背景用 `GlassSurfaceView`：macOS 26 走 `NSGlassEffectView`，15 退回 `NSVisualEffectView(.hudWindow)`。
- 胶片条改为悬浮胶囊：`GlassSurfaceView` 背景 + 阴影，不再有可拖分隔线；播放条 / HUD 通过 `setBottomOverlayInset` 自动抬到它上方。
- 折叠胶片条只收起内容、保留 28pt 标题栏与箭头；侧栏 / 检查器的折叠由 split item 负责。
- 外层 sidebar 的 `.thin` 分隔线命中区向两侧各加宽 4pt；折叠后没有分隔线可拖，窗口左缘留一条 8pt 透明的 `SidebarEdgeHandleView`，按下即展开、继续拖动调宽。
- 外观支持跟随系统 / 浅色 / 深色；`Theme` 用动态色，侧栏选中在浅色下用浅蓝底深字，深色下用蓝底白字；玻璃、底图与层背景在 `viewDidChangeEffectiveAppearance` 里刷新。
- 图片画布默认跟随主题：深色炭灰 / 浅色暖灰；`ToneMapPipeline` 的清屏色改用 `MTKView.clearColor`，不再硬编码黑色。
- 右侧 inspector 顶部固定 HDR 直方图（-8…+4 EV，标出 1× 与内容 headroom，可切换亮度 / RGB）和内容 / 显示 headroom 仪表；直方图在 192px 缩略图上异步计算，用 token 丢弃换图后的旧结果；参数按图像 / 拍摄 / 文件分组并可折叠，文件分组放最后，显示目录、大小、修改时间、格式。
- 潜在 headroom 是屏幕的固定能力（如 16×），不作为常驻仪表行；放在仪表 tooltip 与 Cmd+D HUD 里。
- 主菜单补全标准「编辑」菜单，搜索框与可选中的参数值支持 Cmd+A / C / V。
- 左栏顶部是目录搜索框，按名称定位并选中目录；F 通过本地 key monitor 一键收起 / 恢复左右侧栏、胶片条和 HUD，文本输入获得焦点时放行字符；启动时信息面板按 `HDRViewer.MetadataHidden` 恢复，避免 split autosave 记住禅模式下的折叠状态。
- HUD 默认关闭，`Cmd+D`、工具栏 HUD 按钮或「查看 → 显示 HUD」切换；禅模式不写入胶片条 / HUD 的用户偏好，退出时恢复进入前状态。
- 图片总数只在工具栏状态显示；左侧目录标题不再重复显示张数。
- 界面语言由 `L10n` 按 `Locale.preferredLanguages.first` 决定：中文显示中文，其他语言（包括英文）显示英文；所有可见字符串以 `L10n.t(中文, 英文)` 成对维护，非中英文系统自动回退英文。
| 拖拽 | 平移 |
| 双击 | 复位缩放和平移 |

设计原则：**只有左右键切换图像**。上下键不再参与图像切换，避免“列表选中移动 = 图像切换”带来的额外心智负担；图像视图只处理鼠标缩放/平移，点击图像时把焦点交回列表。

焦点策略：单张模式的键盘焦点在目录树；网格模式由窗口级 `ViewCommandRouter` 无条件接管方向键 / Return / Esc，不再需要判断焦点在树还是网格。单张模式的普通 ↑/↓ 不移动目录，避免与网格方向键混淆；需要键盘切目录时用 `⌥↑` / `⌥↓`、搜索框或鼠标。要在网格模式下用键盘切目录，先按 `E` 回到单张。

---

## 4. 色彩管线

### 4.1 色彩空间定义

`extendedLinearITUR_2020` 的定义：

- 原色：BT.2020
  - R: $(0.708, 0.292)$
  - G: $(0.170, 0.797)$
  - B: $(0.131, 0.046)$
- 白点：D65 $(0.3127, 0.3290)$
- 传递函数：线性（gamma = 1.0）
- 范围：扩展，允许分量 $<0$ 或 $>1$

约定：

- **1.0 = 内容的 SDR 参考白**。HDR 内容按 BT.2408 的参考白 203 nits 归一化：
  $$
  L_{\text{rel}} = \frac{L_{\text{abs}}}{203}
  $$
- `contentHeadroom` 表示内容峰值相对 SDR 白的倍数，例如 4.0 表示 4 倍 SDR 白。
- `displayHeadroom` 来自系统 API，表示当前显示器可用的 EDR 余量。
- 所有计算在线性光空间完成；只有最终输出到非浮点目标时才做编码。

> 注意：实际 SDR 白的绝对亮度由系统/显示器决定，203 nits 是内容归一化约定，不是显示器定标。最终亮度仍由 EDR headroom 控制。

### 4.2 处理顺序

```text
解码
  → 读取 CICP/ICC、gain map、mDCv/cLLi、orientation
  → 归一化到 [0,1]（整数码值除以最大值）
  → 传递函数解码到线性光
  → 原色矩阵转换到 BT.2020
  → 增益图融合（在 BT.2020 线性光中）
  → tone mapping（内容 headroom → 显示 headroom）
  → 输出线性 BT.2020（可 >1.0）
```

顺序约束：

1. **先线性化，再做色域转换**。矩阵只对线性 RGB 有效。
2. **先色域转换，再做增益图融合**。base 和 gain map 必须在同一色彩空间中运算。
3. **tone mapping 必须最后做**。在 tone mapping 之前做 clamp 会永久丢失高光。
4. **不要重复做色彩管理**。如果 ImageIO/Core Image 已经输出到 BT.2020，就不要再手动乘一次矩阵。

### 4.3 传递函数

#### PQ（SMPTE ST 2084）

PQ 是绝对亮度编码，$N \in [0,1]$ 对应 $0 \sim 10000$ cd/m²。

EOTF：

$$
L = 10000 \left( \frac{\max\left(N^{1/m_2} - c_1,\, 0\right)}{c_2 - c_3 N^{1/m_2}} \right)^{1/m_1}
$$

常数：

$$
m_1 = \frac{2610}{16384},\quad
m_2 = \frac{2523}{32},\quad
c_1 = \frac{3424}{4096},\quad
c_2 = \frac{2413}{128},\quad
c_3 = \frac{2392}{128}
$$

逆 EOTF：

$$
N = \left( \frac{c_1 + c_2 (L/10000)^{m_1}}{1 + c_3 (L/10000)^{m_1}} \right)^{m_2}
$$

实现建议：

- 用 `half`/`float` 计算，避免 `pow` 在极端值处溢出。
- 输入 $N$ 先 clamp 到 $[0,1]$，但不要 clamp 线性输出。
- PQ 内容通常使用 BT.2020 原色；转换到线性 BT.2020 后，按 203 nits 归一化。

#### HLG（BT.2100）

HLG 的 OETF：

$$
E' =
\begin{cases}
\sqrt{3E}, & 0 \le E \le \frac{1}{12} \\
a \ln(12E - b) + c, & \frac{1}{12} < E \le 1
\end{cases}
$$

常数：

$$
a = 0.17883277,\quad
b = 0.28466892,\quad
c = 0.55991073
$$

逆 OETF：

$$
E =
\begin{cases}
\dfrac{E'^2}{3}, & 0 \le E' \le 0.5 \\
\dfrac{1}{12}\left(e^{(E'-c)/a} + b\right), & 0.5 < E' \le 1
\end{cases}
$$

HLG 还需要 OOTF：

$$
F_D = \alpha \, Y_S^{\gamma-1} E_S
$$

其中系统 gamma 与显示峰值有关：

$$
\gamma = 1.2 + 0.42 \log_{10}\left(\frac{L_W}{1000}\right)
$$

实现建议：

- **优先使用 ColorSync 的 `CGColorSpace.itur_2100_HLG` 做转换**，不要自己手写 OOTF。HLG 的显示亮度依赖系统峰值和参考白，自己实现容易偏暗或偏亮。
- 如果必须自己实现，固定参考白 203 nits、峰值 1000 nits，$\gamma=1.2$，并把结果归一化到 SDR 白。
- HLG 内容通常也是 BT.2020 原色。

#### sRGB / Display P3 / 线性

- sRGB 传递函数：分段函数，低段线性、高段 2.4 指数。
- Display P3 使用 sRGB 传递函数，原色为 P3。
- 线性空间：直接使用码值，不做幂运算。
- ICC 描述的文件优先走 ColorSync，不要假设它一定是矩阵+曲线。

### 4.4 色域转换

#### 优先方案：ColorSync / Core Image

- ICC 可能是 LUT、矩阵、曲线组合，手写矩阵无法覆盖。
- 用 `CIContext` 的 `workingColorSpace` 设为 `extendedLinearITUR_2020`，让 Core Image 完成输入色彩空间到工作空间的转换。
- 用 `CIContext.render(_:to:commandBuffer:bounds:colorSpace:)` 直接渲染到 `rgba16Float` 的 `MTLTexture`，目标色彩空间也设为 `extendedLinearITUR_2020`。
- 这样 ICC、P3、BT.2020、PQ、HLG 都由系统处理，且保留扩展范围。

#### 快速方案：3×3 矩阵

当输入是已知的 BT.2020 / Display P3 / sRGB，且没有复杂 ICC 时，可以用矩阵。矩阵见附录 B。

注意：

- 矩阵只对**线性 RGB** 有效。
- 矩阵通常假设 D65 白点；如果输入是其他白点，需要先做色适应。
- Adobe RGB、ProPhoto RGB 等非 BT.2020 原色空间不要直接套 BT.2020 矩阵，走 ColorSync；尤其 ProPhoto 是 D50，需要色适应。

#### 双重转换

以下情况容易发生双重转换：

- ImageIO 返回的 `CGImage` 已经带有 BT.2020 色彩空间，却又被当作 sRGB 再转一次。
- 先用 Core Image 转到 BT.2020，又在 shader 里乘了一次 BT.2020 矩阵。
- 把 PQ 码值当成线性值，再做矩阵。

规则：**每一层只做一次转换，并显式记录当前数据所在的色彩空间。**

### 4.5 增益图（Gain Map）

增益图解决的是“一份基础图 + 一张局部增益图 = 可适配不同显示能力的 HDR”。基础图通常是 SDR，增益图记录每个像素可以提亮多少。

#### ISO 21496-1

元数据关键字段：

- `base_hdr_headroom`：基础图 headroom（通常是 1.0）
- `alt_hdr_headroom`：目标 HDR 图 headroom（例如 4.0）
- `gain_map_min`、`gain_map_max`：log2 增益范围
- `gamma`：增益图编码 gamma
- `base_offset`、`alternate_offset`：对数域零值保护（实现时按规范处理）

概念公式（省略 offset）：

$$
g = 2^{\,g_{\min} + (g_{\max}-g_{\min}) \cdot v^{1/\gamma}}
$$

其中 $v \in [0,1]$ 是增益图像素归一化值。带 offset 的完整形式：

$$
L_{\text{out}} = \max\left(0,\ (L_{\text{base}} + o_{\text{base}}) \cdot g - o_{\text{alt}}\right)
$$

按显示 headroom 加权：

$$
w = \mathrm{clamp}\left(
\frac{\log_2 H_{\text{disp}} - \log_2 H_{\text{base}}}
     {\log_2 H_{\text{alt}} - \log_2 H_{\text{base}}},
0,\,1
\right)
$$

$$
L_{\text{out}} = L_{\text{base}} \cdot g^{w}
$$

含义：

- 显示器只有 SDR 能力（$H_{\text{disp}}=1$）时，$w=0$，输出基础图。
- 显示器达到目标 HDR 能力时，$w=1$，输出完整增益。
- 介于两者之间时，按 log2 headroom 线性插值。

实现要点：

- 在**线性 BT.2020**中做乘性融合。
- 先把 base 从它的原色空间转到 BT.2020，再应用增益。
- 增益图本身可能是单通道或三通道；三通道分别乘到 RGB。
- 增益图分辨率通常低于基础图，采样时用线性过滤，避免块状边界。
- 元数据里的 headroom 如果给的是倍数，先取 $\log_2$；如果已经是 log2（stops），直接使用。

本项目的实现（`GainMapFusion.swift`）：

- 元数据从 ImageIO 的 `kCGImageAuxiliaryDataTypeISOGainMap`（或旧版 `HDRGainMap`）取出 `CGImageMetadata`，按 `HDRToneMap` 命名空间读取 `BaseHeadroom` / `AlternateHeadroom` 以及 `ChannelMetadata` 里的 `GainMapMin` / `GainMapMax` / `Gamma` / offset。
- macOS 15+ 的 HEIC 只通过辅助数据接口暴露元数据、不暴露增益图像素，增益图改用 `CIImage(contentsOf:options:[.auxiliaryHDRGainMap:])` 读取。
- 融合用 `CIColorKernel`（工程没有 Metal Toolchain，内核在运行时编译），增益图先缩放到基础图尺寸。
- 融合结果按 `2^{AlternateHeadroom}` 作为内容 headroom，再交给后续 tone mapping 适配显示 headroom。

#### Apple Adaptive HDR

- Apple 的旧版 gain map 使用 `kCGImageAuxiliaryDataTypeHDRGainMap`；新版 HEIC 走 ISO 21496-1 的 `kCGImageAuxiliaryDataTypeISOGainMap`，元数据是 `HDRToneMap` 命名空间的 XMP。
- 单靠 `CGImageSourceCopyAuxiliaryDataInfoAtIndex` 只能拿到 HEIC 的元数据，拿不到增益图像素；像素需要 `CIImage(contentsOf:options:[.auxiliaryHDRGainMap:])`。
- 已按 ISO 21496-1 自行融合并与 `kCGImageSourceDecodeToHDR` 的结果做过数值对比（线性域平均绝对差约 0.0045），默认开启；「调试」菜单可切回 ImageIO。
- 元数据不完整或拿不到增益图时直接回退 ImageIO，不要在两套元数据之间做字段猜测。

#### Google Ultra HDR

- 基础图是 8-bit JPEG，增益图放在 MPF/XMP 中。
- 用 `libultrahdr` 解码最稳；它可以直接输出 HDR（线性/PQ/HLG）。
- 如果自己融合，公式与 ISO 21496-1 类似，但元数据位置和编码不同。

#### Adobe / DNG gain map

- Adobe Camera Raw 的 gain map 走 ISO 21496-1 体系。
- DNG 中可借助 Adobe DNG SDK；JPEG 中可借助 libultrahdr 或自行解析。
- 不要在 Apple/ISO 两套元数据之间做字段猜测，按文件实际标记的格式选择解析器。

#### 融合顺序

```text
base(SDR) ──线性化──→ BT.2020 线性 ─┐
                                      ├─→ × g^w ─→ HDR 线性 BT.2020
gain map ──解码──→ log2 gain ────────┘
```

### 4.6 Tone Mapping

Tone mapping 的目标：**在有限显示 headroom 下，尽量保留中间调，把高光压缩进去。**

#### 判定

- 若 $H_{\text{content}} \le H_{\text{disp}}$：不需要压缩，可以直接显示。
- 若 $H_{\text{content}} > H_{\text{disp}}$：需要压缩高光。
- 若显示器是 SDR（$H_{\text{disp}}=1$）：必须完整 tone map 到 SDR。

#### 参考算法

- **BT.2390 EETF**：广播/HDR 领域的参考曲线，适合“内容峰值 → 显示峰值”的映射。
- **Reinhard**：实现简单，但会压暗中间调。
- **分段 shoulder**：中间调保持 1:1，高光用 tanh 或指数滚降。

一个可用的简单 shoulder（亮度域）：

```text
knee = 0.75 * displayHeadroom
if Y <= knee:
    Y' = Y
else:
    Y' = knee + (displayHeadroom - knee) * tanh((Y - knee) / (displayHeadroom - knee))
```

然后按亮度比例缩放 RGB，保持色相：

$$
RGB' = RGB \cdot \frac{Y'}{Y}
$$

注意：

- 不要对 R/G/B 分别做 shoulder，否则高光会偏色。
- tone mapping 前不要 clamp；tone mapping 后再 clamp 到 $[0, H_{\text{disp}}]$。
- SDR 输出时，把参考白映射到 1.0，保留中间调，再压缩高光。

#### 内容 headroom 的来源

- ImageIO：`CGImageGetContentHeadroom`。
- libavif/libheif：从 HDR 元数据或 nclx/PQ 峰值推算。
- gain map：`alt_hdr_headroom`。
- EXR / Radiance / float TIFF：`CGImageGetContentHeadroom` 恒为 0，由 `HeadroomEstimator` 在解码后用 `CIAreaMaximum` 统计峰值通道（线性 BT.2020 下取值），按路径缓存。
- RAW：由 `CIRAWFilter.extendedDynamicRangeAmount` 或自建管线决定。

### 4.7 输出

```swift
let layer = CAMetalLayer()
layer.wantsExtendedDynamicRangeContent = true
layer.pixelFormat = .rgba16Float
layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
layer.isOpaque = true
layer.framebufferOnly = true
layer.maximumDrawableCount = 3
layer.displaySyncEnabled = true
```

输出约定：

- shader 写出的值就是**线性 BT.2020**，允许大于 1.0。
- `CAMetalLayer` 不会自动 tone map；tone mapping 必须在 shader 里完成。
- 不要把 `colorspace` 设成 `itur_2100_PQ` 却写线性值；也不要设成 `extendedLinearDisplayP3` 却写 BT.2020 值。
- 系统会把 BT.2020 映射到实际面板色域。若面板是 P3，超出 P3 的颜色由 ColorSync 处理。
- 如果以后需要严格匹配显示器，可在输出前用 `CGDisplayCopyColorSpace` 取得显示器色彩空间，自己做 gamut mapping，再把 layer 设为该空间。

#### 为什么不是 P3

- P3 只是色域，不是 HDR 的必要条件；但 P3 比 BT.2020 小。
- 用 P3 作为工作空间会在进入显示前裁掉 BT.2020 内容的部分颜色。
- 用 BT.2020 作为唯一工作空间，格式覆盖更统一，未来换宽色域显示器也不用改管线。
- 代价是多一次系统 gamut mapping；对浏览器可接受。

#### 为什么不是 PQ 输出

- 写 PQ 码值意味着 tone mapping 必须在 PQ 域完成，且和其他图层的合成更复杂。
- 线性 BT.2020 + EDR 是 Apple 推荐的静态图像路径，`CAMetalLayer` 直接支持扩展范围。
- 只有需要“严格 PQ 参考输出”时，才考虑 `itur_2100_PQ`。

### 4.8 精度

- 工作空间：`float32`（CPU/GPU compute）。
- 输出：`rgba16Float`。16-bit float 有 10 位显式尾数（11 位有效精度），足以覆盖 EDR 范围，避免 8/10-bit 量化。
- 不要用 `rgba16Unorm`：它会 clamp 到 $[0,1]$，HDR 直接丢失。
- 8-bit SDR 输出时加轻微 dithering，避免渐变带。
- 中间计算不要反复在 `half` 和 `float` 之间转换；增益图和 tone mapping 用 `float`。

---

## 5. 显示与 EDR

### 5.1 Headroom API

| API | 用途 |
|---|---|
| `NSScreen.maximumPotentialExtendedDynamicRangeColorComponentValue` | 显示器最大潜在 EDR 余量 |
| `NSScreen.maximumExtendedDynamicRangeColorComponentValue` | 当前可用 EDR 余量 |
| `CGImageGetContentHeadroom(_:)` | 图像内容 headroom |
| `CGDisplayCopyColorSpace(_:)` | 显示器色彩空间 |
| `NSWindow.didChangeScreenNotification` | 窗口移动到另一块屏 |
| `NSApplication.didChangeScreenParametersNotification` | 显示器配置变化 |

约定：

- SDR 屏或 HDR 关闭时，headroom 为 1.0。
- `displayHeadroom` 取当前屏幕的 `maximumExtendedDynamicRangeColorComponentValue`；做上限保护时再参考 `maximumPotential...`。
- 窗口跨屏时重新计算 headroom，并触发重绘。
- 系统 HDR 开关变化不一定有专门通知，可在窗口激活/屏幕参数变化时刷新。

### 5.2 `CAMetalLayer` 与 `CALayer` 的差异

- `CAMetalLayer.wantsExtendedDynamicRangeContent = true`：**不会**自动 tone map，内容原样进入合成器。
- `CALayer.wantsExtendedDynamicRangeContent = true`：系统会对 layer 内容做 tone mapping。
- 本方案自己控制 tone mapping，因此使用 `CAMetalLayer` / `MTKView`，不要依赖 `CALayer` 的自动行为。

### 5.3 参考白与亮度

- 内容归一化：BT.2408 参考白 203 nits。
- 显示端：1.0 对应系统 SDR 白，具体亮度由系统和显示器决定。
- 因此“绝对亮度”只在内容侧有意义；显示侧以 headroom 为准。
- 元数据面板可以同时显示：内容峰值 nits、参考白 nits、当前显示 headroom。

### 5.4 HDR 状态 UI

状态栏建议显示：

- 当前屏幕：SDR / HDR，headroom 数值
- 图像：位深、原色、传递函数、内容 headroom
- 增益图：有/无、base/alt headroom、gain 范围
- 当前 tone mapping：关闭 / shoulder / BT.2390

这些信息对调试和用户理解都很重要。

### 5.5 显示验证矩阵

tone mapping 的唯一实现是 `ToneMapPipeline`（Metal shader + 参数），实时渲染与离线测试共用同一份代码，
因此下表里的「自动」几行测的是真实 shader，而不是另写一份 Swift 参考实现。

曲线：`knee = 0.75 × displayHeadroom`，`mapped = knee + (headroom − knee) × tanh((L − knee) / (headroom − knee))`，
再按 `mapped / L` 等比缩放 RGB（亮度域，保色相）。内容 headroom ≤ 1.01 时整段跳过。

| 内容 headroom | 显示 headroom | 期望行为 | 覆盖方式 |
|---|---|---|---|
| 1.0（SDR） | 1.0 | 原样输出，不做任何映射 | 自动：`testSDRContentOnSDRDisplay` |
| 1.0（SDR） | 2 / 4 | 原样输出，不因屏幕变亮而提亮 | 自动：`testSDRContentOnHDRDisplay` |
| 4.0 | 1.0 | 0.75 以下不动；高光压进 [0,1]，4.0 → 1.0 | 自动：`testHDRContentOnSDRDisplay` |
| 4.0 | 2.0 | 4.0 → 1.98，整体不越过 2.0 | 自动：`testHDRContentOnHeadroom2Display` |
| 4.0 | 4.0 | 4.0 → 3.76（膝点以上仍压缩），不越过 4.0 | 自动：`testHDRContentOnMatchingDisplay` |
| 16.0 | 4.0 | 渐近 4.0，不越过显示上限 | 自动：`testExtremeContentOnHDRDisplay` |
| 彩色高光 (4,2,1) | 1.0 | RGB 比例保持 4:2:1 | 自动：`testHueIsPreserved` |
| 0 → 8 渐变 | 1.0 | 输出单调不反转 | 自动：`testToneMapIsMonotonic` |
| 任意 | 任意 | headroom < 1 时按 1.0 兜底 | 自动：shader 里 `max(params.z, 1.0)` |
| SDR 面板实机 | 1.0 | 高光不发灰、不偏色 | 人工：SDR 显示器或「参考模式」 |
| HDR 面板实机 | 2–16 | 高光不过曝、暗部不发亮、EDR 开关切换正常 | 人工：HDR 显示器 + 系统「高动态范围」开关 |
| 换屏 / 改显示模式 | 变化 | 画面随 `maximumExtendedDynamicRangeColorComponentValue` 重算，无需重新解码 | 人工：拖动窗口到另一块屏 |

人工项之所以留着：headroom 来自 `NSScreen`，无法在测试进程里伪造；离线测试能保证「给定 headroom 时的映射正确」，
实机验证的是「headroom 读得对、切换及时」。

---

## 6. 格式与解码器

### 6.1 支持矩阵

| 格式 | 首选解码器 | HDR | 增益图 | 备注 |
|---|---|---|---|---|
| HEIC/HEIF | ImageIO；libheif 备用 | 10-bit PQ/HLG | ImageIO auxiliary | HEVC 专利；系统解码最省事 |
| AVIF | ImageIO（macOS 14+）；libavif 精确路径 | 10/12-bit PQ/HLG | libavif / ImageIO ISO gain map | libavif 控制力最强 |
| JPEG XL | libjxl | 10/12-bit PQ/HLG | libjxl `jhgm` | ImageIO 不支持 |
| WebP | ImageIO / libwebp | 否 | 否 | 8-bit，不纳入 HDR 路径 |
| Ultra HDR JPEG | libultrahdr | 是 | 是 | 基础 JPEG + gain map |
| PNG | ImageIO | 16-bit，cICP 少见 | 否 | 按 SDR 处理，检测到 cICP 再走 HDR |
| TIFF | ImageIO / libtiff | 16-bit；float TIFF 可 32-bit | 否 | float TIFF 直接进 HDR 管线 |
| JPEG 2000 / JP2 | ImageIO（按系统版本实测）/ OpenJPEG | 16-bit；HDR 取决于 ICC | 否 | 专业/医疗/电影；必要时用 OpenJPEG |
| DPX / Cineon | OpenImageIO | 10-bit log | 否 | 电影；需要 log→linear |
| PFM | 自研解析 / OpenImageIO | 32-bit float | 否 | 渲染/科研；线性浮点 |
| OpenEXR | OpenEXR | 场景线性浮点 | 否 | 需要 tone mapping |
| RAW/DNG（含 ProRAW） | CIRAWFilter；LibRaw 备用 | 是（EDR） | DNG gain map 需 DNG SDK | RAW 是场景线性，需要相机 profile |
| 动画/多帧 | ImageIO / libavif / libwebp / libjxl | 视格式 | 否 | AVIF/WebP/JXL 动画、HEICS、多页 TIFF、MPO |
| GIF/APNG | ImageIO | 否 | 否 | 动图按帧处理 |

> 上表中 JPEG 2000、DPX/Cineon、PFM/float TIFF、动画/多帧、MPO 是建议补齐项；PSD、JPEG XR、DICOM、FITS 等可选格式见 6.9/6.10。
>
> AVIF、HEIC/HEIF、JPEG XL、PNG、WebP 可带 alpha；HDR + alpha 时先在线性空间合成，再 tone map，避免透明边缘发黑。

### 6.2 ImageIO HDR 路径

macOS 15+ 用显式 HDR 解码选项：

```swift
import ImageIO
import CoreGraphics

func decodeHDR(url: URL) throws -> (CGImage, Float) {
    let options: [CFString: Any] = [
        kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR,
        kCGImageSourceDecodeRequestOptions: [
            kCGComputeHDRStats: true
        ]
    ]

    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    else {
        throw DecodeError.imageIO
    }

    let headroom = CGImageGetContentHeadroom(image)
    return (image, headroom)
}
```

注意：

- 不加 `kCGImageSourceDecodeToHDR` 时，很多文件会返回 SDR/8-bit 结果。
- `kCGComputeHDRStats` 用于让系统计算 content headroom / average light level。
- `CGImage` 的位深和像素格式要检查；不要假设一定是 16-bit float。
- ImageIO 是“面向显示”的接口，不保证暴露原始 10/12-bit 码值和全部 HDR 元数据。
- JXL 不支持；AVIF 的原生支持从较新 macOS 开始，HDR 行为建议实测。

### 6.3 读取 Gain Map auxiliary data

```swift
func loadGainMapPayload(from source: CGImageSource) -> GainMapPayload? {
    let keys: [(CFString, GainMapKind)] = [
        (kCGImageAuxiliaryDataTypeISOGainMap, .iso21496),
        (kCGImageAuxiliaryDataTypeHDRGainMap, .appleLegacy)
    ]

    for (key, kind) in keys {
        guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
            source, 0, key
        ) as? [CFString: Any] else { continue }

        let data = info[kCGImageAuxiliaryDataInfoData] as? Data
        let description = info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any]
        let metadata = info[kCGImageAuxiliaryDataInfoMetadata] as? Data

        if let data {
            return GainMapPayload(
                kind: kind,
                data: data,
                description: description,
                metadata: metadata
            )
        }
    }
    return nil
}
```

实现建议：

- 优先 `kCGImageAuxiliaryDataTypeISOGainMap`，它对应 ISO 21496-1。
- `kCGImageAuxiliaryDataTypeHDRGainMap` 是 Apple 旧版，元数据不同。
- 读取后先校验尺寸、位深、通道数，再上传 GPU。
- 如果 gain map 损坏，忽略它并显示 base，不要整张图失败。

### 6.4 libavif

用途：AVIF 的精确解码、10/12-bit 原码、gain map 控制。

关键点：

- `avifDecoderCreate` → `avifDecoderSetIOFile` → `avifDecoderParse` → `avifDecoderNextImage`。
- `avifImage` 包含 `depth`、`yuvFormat`、`colorPrimaries`、`transferCharacteristics`、`matrixCoefficients`、`iccProfile`。
- 用 `avifImageYUVToRGB` 转成 16-bit RGB，再在 CPU/GPU 转线性 BT.2020。
- 较新版本的 gain map API 已默认开启，`avifImage` 上有 `gainMap` 字段。
- AV1 解码用 dav1d 性能最好。

集成建议：

- 第一版可以作为 ImageIO 的 fallback。
- 需要检查 `avifDecoder` 的 gain map 解析结果与 Apple 旧格式的差异。
- 不要假设所有 AVIF 都是 BT.2020；按文件 CICP 处理。

### 6.5 libheif

用途：HEIC/HEIF 的精确解码、10-bit 原码、nclx 元数据。

关键点：

- `heif_context_read_from_file` → `heif_context_get_primary_image_handle` → `heif_decode_image`。
- 输出 `heif_colorspace_RGB` + 16-bit interleaved，或 planar。
- 读取 `heif_image_handle_get_color_profile_type`、`heif_image_handle_get_nclx_color_profile`。
- 需要编译 decoder 插件（libde265、dav1d 等）。
- gain map 支持随版本变化；没有把握时用 ImageIO 的 auxiliary API。

注意：

- libheif 是 LGPL-3.0，静态链接上架 App Store 需要评估。
- x265 是 GPL，编码路径不要随手打进产品。
- HEVC 解码本身还有专利授权问题；系统 ImageIO 可以绕开一部分。

### 6.6 libjxl

用途：JPEG XL 唯一可靠路径。

关键点：

- `JxlDecoderCreate` → `JxlDecoderSubscribeEvents` → `JxlDecoderSetInput` → `JxlDecoderProcessInput`。
- 用 `JxlDecoderSetImageOutBuffer` 输出 `JXL_TYPE_FLOAT16`。
- 保留文件原始 PQ/HLG 编码，用 `CGColorSpace.itur_2100_PQ` / `itur_2100_HLG` 创建 `CIImage`，交给 Core Image 转到线性 BT.2020。
- 不要依赖 `JxlDecoderSetPreferredColorProfile` 把非 XYB 图转成线性：没有 CMS 时它不会转换，且可能返回错误；必须检查返回值。
- 对 PQ/HLG，content headroom 用 `intensity_target / 203` 估算；SDR 则为 1.0。
- 增益图通过 `jhgm` box / gain map bundle API 读取（较新版本提供）。
- JXL 本身支持 PQ/HLG，原始编码保留后统一走同一条 EDR/tone mapping 管线。

### 6.7 libultrahdr

用途：Ultra HDR JPEG（基础 JPEG + gain map）。

关键点：

- 直接解码并融合，输出 HDR 的线性/PQ/HLG 数据。
- 如果只想拿 gain map 自己融合，也可以只解码增益图；但要按 MPF/XMP 定位，容易出错。
- 建议第一版直接用库的融合结果，减少元数据解析风险。

### 6.8 RAW

RAW 是场景线性数据，不是“另一个 8-bit 格式”。需要 demosaic、白平衡、相机矩阵、tone curve。

#### CIRAWFilter（首选）

```swift
guard let filter = CIRAWFilter(imageURL: url) else {
    throw DecodeError.raw
}

// 快速预览
filter.isDraftModeEnabled = true
let preview = filter.previewImage

// 完整解码 + HDR
filter.isDraftModeEnabled = false
filter.extendedDynamicRangeAmount = 1.0
let full = filter.outputImage
```

优点：

- 系统自带，无需额外依赖。
- 自带相机 profile、镜头校正、默认影调。
- 直接输出 `CIImage`，可以进同一条 Core Image → Metal 管线。
- `extendedDynamicRangeAmount` 可以控制 HDR 提亮程度。
- Apple ProRAW 也是 DNG，优先走这条路径。

缺点：

- 新相机支持依赖 macOS 版本。
- 可调参数不如 LibRaw 细。
- 不同系统的默认渲染可能有差异。

#### LibRaw（可选）

- `libraw_open_file` → `libraw_unpack` → `libraw_dcraw_process`。
- 输出 16-bit；设 `output_bps = 16`，并把 gamma 设为线性，避免默认 sRGB 曲线。
- 需要自己做相机矩阵、白平衡、tone curve。
- 适合跨平台或需要完全控制的场景。
- 覆盖厂商比 CIRAWFilter 更广：RW2、PEF、SRW、IIQ、X3F 等；新机型支持取决于 LibRaw 版本。
- DNG 的 HDR gain map 不在 LibRaw 的标准处理范围内，需要 Adobe DNG SDK。

#### 浏览体验

- 先用内嵌预览图（`CIRAWFilter.previewImage` 或 LibRaw thumb）快速出图。
- 后台解码全尺寸，完成后替换。
- RAW 解码慢，必须有取消和缓存。

### 6.9 其他格式与多帧

- **WebP**：8-bit，ICC 可以携带，但不具备真正的 HDR 动态范围；按 SDR 处理。
- **PNG**：16-bit 可保留精度；PNG 3.0 的 cICP 可以携带 HDR 元数据，但生态支持有限。检测到 cICP 再走 HDR，否则按 sRGB。
- **TIFF**：16-bit SDR 居多；32-bit float TIFF 可直接进 HDR 管线，按 ICC/白点处理。
- **OpenEXR**：场景线性浮点，直接映射到线性 BT.2020，然后 tone map。注意 EXR 可能是 ACEScg/AP0，需要先转换。实测 ImageIO 会以 32-bit float + `extendedLinearSRGB` 解出，值不做任何 tone map；`contentHeadroom` 为 0，需要按峰值估算。
- **JPEG 2000 / JP2**：ImageIO 支持 `public.jpeg-2000`（扩展名 `jp2/jpf/jpx/j2k/j2c`）；读取端可解 16-bit，但写入端只支持 8-bit sRGB（float/16-bit 会被降位），测试素材因此只覆盖 8-bit。HDR 取决于位深和 ICC/颜色标记。它不是主流 HDR 容器，但在医疗、电影和归档里仍常见。
- **DPX / Cineon**：电影扫描/数字中间片，常见 10-bit log；用 OpenImageIO 解码，先做 log→linear，再进 BT.2020 管线。不要当 SDR 直接显示。
- **PFM**：简单的线性浮点格式，适合渲染/科研；解析成本很低，可自研。
- **动画/多帧**：GIF/APNG 之外，animated WebP 用 libwebpdemux，animated AVIF 用 libavif 的 sequence API，animated JXL 用 libjxl；HEICS 和多页 TIFF 用 ImageIO 的 `CGImageSourceGetCount` 逐帧。首帧优先，播放按需。
- **MPO / 多图 JPEG**：3D/VR 和 Ultra HDR 的容器基础；ImageIO 可能只返回主图，Ultra HDR 交给 libultrahdr。
- **PSD**：ImageIO 可读合成图（多图层 PSD 的 `CGImageSourceGetCount` 返回 1）；图层/调整层不在范围。
- **BMP / TGA / ICO**：传统格式；ImageIO 覆盖 BMP/ICO，TGA 可用 OpenImageIO；不涉及 HDR。
- **SVG**：矢量；用 WebKit/NSImage 栅格化，不属于 HDR 管线。
- **Live Photo / Spatial Photo**：静态帧仍是 HEIC，可正常显示；动态/双目播放需要视频/空间管线，不在首版范围。
- **辅助图像（depth/disparity/matte）**：HEIF/AVIF 的 auxiliary image；首版可忽略，元数据面板标记存在即可。

### 6.10 可选/领域格式

| 格式 | 解码 | 说明 | 优先级 |
|---|---|---|---|
| JPEG XR | libjxr / 系统能力需实测 | 32-bit float/scRGB，HDR 能力有，但生态小 | P2 |
| DICOM | DCMTK / GDCM | 16-bit 灰度，医用；不是消费级 HDR | P2 |
| FITS | CFITSIO | 16/32-bit，天文/科研 | P2 |
| WebP2 / JPEG AI | 实验性 | 编码/生态未稳定，不建议现在投入 | P3 |

> 如果愿意引入 **OpenImageIO**，可以一次获得 DPX、Cineon、PSD、FITS、TGA、JPEG 2000、BMP、HDR、EXR 等多种格式，代价是二进制体积和依赖复杂度上升。建议把它作为“专业格式可选后端”，而不是主解码路径。

---

## 7. 渲染器设计

### 7.1 MTKView / CAMetalLayer 配置

```swift
let view = MTKView(frame: .zero, device: device)
view.colorPixelFormat = .rgba16Float
view.framebufferOnly = true
view.enableSetNeedsDisplay = true
view.isPaused = true

if let layer = view.layer as? CAMetalLayer {
    layer.wantsExtendedDynamicRangeContent = true
    layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
    layer.maximumDrawableCount = 3
    layer.displaySyncEnabled = true
}
```

静态图像用“按需绘制”：

- `isPaused = true`，在缩放/平移/换图/屏幕变化时 `setNeedsDisplay`。
- 不要持续 60fps 空转，省电。
- 动画/过渡时才临时打开连续绘制。

### 7.2 渲染通道

```text
Pass 1：采样 base（线性 BT.2020）
Pass 2：采样 gain map，按 headroom 融合
Pass 3：tone mapping（亮度域）
Pass 4：输出到 drawable（线性 BT.2020）
```

如果图像带 alpha，先在线性 BT.2020 中合成到背景（预乘 alpha），再 tone map；不要把透明边缘直接当黑色。

如果图像已经由 CPU 预融合（例如 ImageIO 的 decode-to-HDR），可以跳过 Pass 2，只做 tone mapping。

### 7.3 Shader 伪代码

```metal
struct GainParams {
    float gainMinLog2;
    float gainMaxLog2;
    float gamma;
    float baseHeadroom;
    float altHeadroom;
    float displayHeadroom;
};

float3 applyGain(float3 baseLinearBT2020,
                 float gainSample,
                 constant GainParams& p) {
    float g = exp2(p.gainMinLog2 +
                   (p.gainMaxLog2 - p.gainMinLog2) * pow(gainSample, p.gamma));

    float w = clamp(
        (log2(p.displayHeadroom) - log2(p.baseHeadroom)) /
        (log2(p.altHeadroom) - log2(p.baseHeadroom)),
        0.0, 1.0
    );

    return baseLinearBT2020 * pow(g, w);
}

float3 toneMap(float3 rgb, float headroom) {
    // BT.2020 亮度权重
    float y = dot(rgb, float3(0.2627, 0.6780, 0.0593));

    float knee = 0.75 * headroom;
    float yMapped;
    if (y <= knee) {
        yMapped = y;
    } else {
        yMapped = knee + (headroom - knee) *
                  tanh((y - knee) / (headroom - knee));
    }

    return rgb * (yMapped / max(y, 1e-6));
}
```

注意：

- `pow(g, w)` 中 `g` 是线性增益。
- `toneMap` 用亮度域，不要逐通道做 shoulder。
- `headroom` 为 1.0 时就是 SDR 路径。
- 最终 clamp 到 `[0, displayHeadroom]`，但不要在中间步骤 clamp。

### 7.4 缩放与平移

- 用顶点着色器的变换矩阵做缩放/平移，不要每次重建纹理。
- 缩小时开 mipmap + 线性过滤；放大到 100% 以上时用最近邻，方便像素检视。
- 大图（超过 16384 像素）需要切 tile，或先降采样到屏幕尺寸。
- 用 `CAMetalLayer.drawableSize` 和 `contentScaleFactor` 处理 Retina。

### 7.5 大图与纹理上限

- Metal 纹理最大尺寸通常 16384×16384；超过要分块。
- 50MP 的 RGBA16F 纹理约 400 MB；100MP 约 800 MB。不要同时保留多张全尺寸纹理。
- 浏览时保留屏幕分辨率纹理；100% 检视时按 tile 加载原始分辨率。
- 纹理用 `.private` 存储，通过 staging buffer 上传。

---

## 8. 数据模型

```swift
enum ColorPrimaries {
    case bt709
    case displayP3
    case bt2020
    case unknown
}

enum TransferFunction {
    case srgb
    case linear
    case pq
    case hlg
    case unknown
}

struct MasteringDisplay {
    var red: SIMD2<Float>
    var green: SIMD2<Float>
    var blue: SIMD2<Float>
    var whitePoint: SIMD2<Float>
    var minLuminance: Float
    var maxLuminance: Float
}

struct ContentLightLevel {
    var maxContentLightLevel: Float
    var maxFrameAverageLightLevel: Float
}

enum GainMapKind {
    case iso21496
    case appleLegacy
    case ultraHDR
}

struct GainMapPayload {
    var kind: GainMapKind
    var data: Data
    var description: [CFString: Any]?
    var metadata: Data?
}

struct GainMapMetadata {
    var kind: GainMapKind
    var baseHeadroom: Float
    var altHeadroom: Float
    var minLog2: Float
    var maxLog2: Float
    var gamma: Float
}

struct ImageMetadata {
    var width: Int
    var height: Int
    var bitDepth: Int
    var hasAlpha: Bool
    var frameCount: Int
    var primaries: ColorPrimaries
    var transfer: TransferFunction
    var contentHeadroom: Float
    var averageLightLevel: Float?
    var masteringDisplay: MasteringDisplay?
    var contentLightLevel: ContentLightLevel?
    var orientation: CGImagePropertyOrientation
    var gainMap: GainMapMetadata?
}

struct DecodedImage {
    var base: MTLTexture          // rgba16Float, linear BT.2020
    var gainMap: MTLTexture?      // r8/r16, log2 gain
    var metadata: ImageMetadata
}

enum BrowserSortOrder {
    case name
    case modificationDate
    case captureDate
}

struct BrowserState {
    var rootURL: URL
    var sortOrder: BrowserSortOrder
}
```

原则：

- 颜色空间、传递函数、headroom 必须显式建模，不能靠“约定”。
- `DecodedImage` 一旦创建就代表“线性 BT.2020”，不要再猜。
- `BrowserState` 只描述本地文件夹范围，不建模相册/图库。
- 元数据面板直接读这些字段。

---

## 9. 缓存与性能

### 9.1 内存预算

- RGBA16F：每像素 8 字节。
- 50MP：$50 \times 10^6 \times 8 = 400$ MB。
- 100MP：约 800 MB。
- 增益图通常 1/4 分辨率、单通道，成本较小。

策略：

- 全尺寸纹理只保留当前图 + 上一张/下一张预取。
- 屏幕尺寸纹理用于浏览，原始分辨率按需 tile。
- LRU 按字节计，不按张数计。
- 内存压力时优先释放 gain map 和缩略图，再释放全尺寸。

### 9.2 解码流水线

- 解码在后台队列，带取消令牌和 generation ID。
- 快速滚动时，旧请求直接取消，不要排队。
- 目录枚举也在后台，结果增量返回；先显示首屏，再继续扫描。
- 递归模式只预取当前可见范围及前后 N 张，不要预取整棵树。
- 目录浏览先用缩略图；停下来后再解码当前图。
- RAW：先预览图，再全尺寸。
- 大图：先降采样解码，再按需 tile。

当前实现（`ImageLoader`）：

- **已解码缓存**：总预算可在「设置 → 内存缓存上限」调整，默认「自动」= 物理内存的 1/4（限制在 2–8GB），也可固定 2/4/8/16GB。预算约 1/4 分给 `NSCache`（上限 1GB），其余分给大图 LRU 槽位；单张 ≤256MB 进 `NSCache`，更大的进大图槽位，单张上限随预算为 768MB–2GB，当前显示的图不会被淘汰。改设置立即生效并裁掉超出部分。
- **预取**：用户开始加载当前图时就预读移动方向上的 3 张，再带 1 张反方向，不再等 250ms；预取队列并发，最多 2 张同时解码，用户解码单独占一个槽位。窗口变化时取消已经跳过太远的预取。
- **JXL 解码**：每个解码器配置 4 个 worker 线程（libjxl 默认单线程），77MP 从约 1.9 秒降到约 1.2 秒；快速浏览主要靠预取覆盖。
- **同步命中**：命中内存缓存或大图槽位时直接出图，不显示加载态；同一张图正在预取时被用户选中，直接接管在途解码，不再重新排队。
- **取消**：JXL 分块喂输入，取消能在约 100ms 内退出 `ProcessImage` 循环；用户解码队列串行，配合 80ms 防抖，连按方向键只解最后一张。
- **预览**：JXL 切换时先显示 Quick Look 预览（1600px），全分辨率解码完成后再替换；小图 150ms 内解完则不闪加载提示。

### 9.3 性能目标

- 首次显示：缩略图/预览图即时；全尺寸在可接受时间内完成。
- 缩放/平移：60fps 或按需绘制不卡顿。
- 4K/8K 图像：不爆内存。
- 切换图片：无闪烁、无旧图残留。

（具体耗时取决于机器和格式，不在此设固定数字。）

---

## 10. 错误处理

| 情况 | 处理 |
|---|---|
| 格式不支持 | 显示占位图 + 元数据面板提示 |
| 解码失败 | 错误面板，可重试；不要崩溃 |
| 缺少 ICC/CICP | 按 sRGB 处理，并在元数据面板标记“假定 sRGB” |
| gain map 损坏 | 忽略 gain map，显示 base |
| 增益图尺寸不匹配 | 缩放或忽略，记录警告 |
| 显示器 SDR | headroom=1，走 SDR tone mapping |
| 系统 HDR 关闭 | 同 SDR |
| 窗口跨屏 | 重新计算 headroom，重绘 |
| 内存不足 | 清缓存；必要时降采样 |
| 文件损坏 | 沙盒内安全失败，显示错误 |
| RAW 解码失败 | 回退到内嵌预览图 |
| 动画格式 | 第一帧优先；播放时按帧解码 |
| 子目录无读取权限 | 跳过该目录，状态栏显示跳过数量 |
| package 目录（.app/.photoslibrary 等） | 递归模式默认跳过 |
| 符号链接循环 | 默认不跟随；如跟随则按 inode/URL 去重 |
| 空文件夹 | 显示空状态，不报错 |

---

## 11. 测试与验证

### 11.1 色彩数学单元测试

- PQ EOTF / 逆 EOTF 往返误差（目标 $<10^{-4}$）。
- HLG OETF / 逆 OETF 往返。
- BT.2020 / P3 / sRGB 矩阵：白点映射后仍为白。
- 增益图：$w=0$、$w=1$、中间值的期望输出。
- tone mapping：单调性、无负值、无溢出。

### 11.2 合成测试图

- 18% 灰 + 增益图渐变，验证 headroom 插值。
- PQ 灰阶（0–1000 nits），验证 SDR/HDR 两条路径。
- HLG 灰阶，验证 OOTF。
- 色域边界图：BT.2020 原色在 P3 屏上的映射。

### 11.3 真实素材

- HEIC 10-bit HLG。
- AVIF 10-bit PQ（含 gain map）。
- JPEG XL HDR。
- Ultra HDR JPEG。
- Apple Adaptive HDR HEIC。
- DNG/CR3/NEF RAW、Apple ProRAW DNG。
- 16-bit PNG/TIFF、float TIFF、EXR。
- JPEG 2000 16-bit、DPX/Cineon 10-bit log、PFM。
- animated AVIF/WebP/JXL、HEICS、multi-page TIFF、MPO。
- PSD 合成图（可选）。

### 11.4 交叉验证工具

- `avifdec --info`：AVIF 元数据。
- `heif-info` / `heif-dec`：HEIF 元数据。
- `djxl --print_info`：JXL 元数据。
- `ultrahdr_app`：Ultra HDR 解码参考。
- `exrheader`：EXR 通道。
- `raw-identify` / `dcraw_emu`：RAW 信息。
- `oiiotool --info`：DPX/Cineon/PSD/JP2 等专业格式信息。
- `opj_decompress`：JPEG 2000 参考解码。

### 11.5 显示测试

- 内建 XDR/mini-LED 屏（headroom > 1）。
- 外接 SDR 屏（headroom = 1）。
- 系统 HDR 开关切换。
- 窗口跨屏拖动。
- 全屏/退出全屏。

### 11.6 性能测试

- 50MP / 100MP 图像解码与显示。
- 连续快速切换 100 张图。
- 缩放/平移帧率。
- 内存峰值。

### 11.7 文件夹浏览测试

- 递归扫描：所有子目录图像出现，相对路径正确。
- 目录树：每层只出现目录（含根目录），胶片条只显示所选目录的直接图片。
- 隐藏文件、package、符号链接、无权限目录的跳过行为。
- 同名文件在递归模式下可区分。
- 10k+ 文件目录的首屏时间、枚举取消、滚动流畅度。
- 切换模式后列表与当前选中图的状态。

---

## 12. 构建与依赖

### 12.1 开发环境

- Xcode（完整版）：Swift、AppKit、Metal、SwiftUI、打包工具。
- Command Line Tools 只能满足部分构建；`.app` 打包和 Metal 工具建议完整 Xcode。
- macOS 15+ 是部署目标；libjxl / libultrahdr 用 `scripts/build-deps.sh` 按 macOS 15.0 源码编译，不链接 Homebrew 的 27.x 动态库。
- 依赖构建需要 `cmake`、`ninja`、`pkg-config` 和 vcpkg；这些只是构建工具，不进入 App。

### 12.2 依赖

当前工程使用源码构建的 vendor 依赖：

```bash
brew install cmake ninja pkg-config
./scripts/build-deps.sh
```

脚本使用 vcpkg 自定义 triplet `arm64-osx-min15`，把 brotli / highway / lcms / libjpeg-turbo / libjxl 全部按 `minos 15.0` 构建，再单独编译 libultrahdr，输出到：

```text
vendor/vcpkg_installed/arm64-osx-min15/
vendor/macos-15-arm64/
```

`vendor/` 已被 `.gitignore` 忽略；Xcode 构建时会把 dylib 拷进 `HDRViewer.app/Contents/Frameworks`，并用 `@rpath` 加载。

发布期仍需处理：

- 把 vendor 动态库做成 XCFramework，或继续随 App embed 并签名。
- 如需同时支持 Intel，再按 `x86_64` 编一套依赖并 lipo/XCFramework。
- 不要让发布包依赖 `/opt/homebrew` 下的 dylib。

### 12.3 SwiftPM 集成

方式 A：system library target

```swift
.systemLibrary(
    name: "CJXL",
    pkgConfig: "libjxl",
    providers: [.brew(["jpeg-xl"])]
)
```

需要提供 `module.modulemap`，并在 Xcode 里设置：

```text
HEADER_SEARCH_PATHS = $(PROJECT_DIR)/vendor/macos-15-arm64/include $(PROJECT_DIR)/vendor/vcpkg_installed/arm64-osx-min15/include
LIBRARY_SEARCH_PATHS = $(PROJECT_DIR)/vendor/macos-15-arm64/lib $(PROJECT_DIR)/vendor/vcpkg_installed/arm64-osx-min15/lib
LD_RUNPATH_SEARCH_PATHS = @executable_path/../Frameworks
```

方式 B：XCFramework binary target（推荐发布）

```swift
.binaryTarget(name: "libjxl", path: "Frameworks/libjxl.xcframework")
```

### 12.4 沙盒与权限

发布形态决定了这一节的范围：目标是 **GitHub 直发（源码 + 预编译包）**，不进入 Mac App Store。

| 发布形态 | 沙盒 | universal | 签名 | 公证 | 首次打开体验 |
|---|---|---|---|---|---|
| 只发源码（clone + `build-deps.sh` + Xcode） | 否 | 否 | ad-hoc | 否 | 自行编译，无 Gatekeeper 问题 |
| 当前 Release（arm64 预编译包） | 否 | 否 | ad-hoc | 否 | 需在「系统设置 → 隐私与安全性」点「仍要打开」 |
| universal 预编译包（中间形态） | 否 | 是 | ad-hoc | 否 | 同上；Intel 用户可运行，但仍会被 Gatekeeper 拦 |
| **目标：universal + 公证发布** | 否 | 是 | Developer ID Application + hardened runtime | 是（$99/年） | 下载解压后双击直接打开 |

结论：

- **不开启 App Sandbox**。沙盒是 MAS 的上架要求，不是 macOS 的运行要求。对一个「浏览任意目录」的工具，沙盒只会增加授权链路：打开面板、最近文件夹、FSEvents 监听根目录三处都要保存并续授权，还要处理授权失效，收益为零。
- **当前 ad-hoc 包能分发，但体验不完整**。未公证的包会带 quarantine 标记；macOS 15 起已移除「右键 → 打开」的绕过方式，用户需要去系统设置点「仍要打开」。目标方案见 12.6。
- **arm64 不能靠 Rosetta 兜底**。Rosetta 只做 x86_64 → arm64 的翻译，方向不可逆，所以 Intel 用户必须等 universal 版本。
- **公证不要求沙盒，但要求 hardened runtime + Developer ID 证书**；自签证书对 Gatekeeper 无效。公证只消除警告，不影响功能，因此放在 universal 构建稳定之后。
- **通用二进制和公证是两条独立工作**：前者解决 Intel/Apple Silicon 覆盖，后者解决 Gatekeeper 体验；可以分别验收，但最终发布包应同时满足。具体步骤见 12.6。
- 若将来改变主意要上架 MAS，需要补：App Sandbox、`com.apple.security.files.user-selected.read-only`、所有持久化目录改用 security-scoped bookmark。根目录访问已收成单一入口，将来上架再在这一层补授权。
- 网络权限：不需要。

### 12.5 许可证

本项目源码采用 **Apache-2.0**（见 `LICENSE`、`NOTICE`）。下表是随发布包分发的第三方库；
`scripts/package-release.sh` 会把它们的许可全文收进包内的 `Licenses/`。

| 库 | 许可证 | 备注 |
|---|---|---|
| libavif | BSD-2-Clause | 可静态链接 |
| libheif | LGPL-3.0 | 静态链接上架需评估 |
| libde265 | LGPL-3.0 | HEVC 解码 |
| x265 | GPL-2.0 | 编码用，避免带入 |
| libjxl | BSD-3-Clause | 可静态链接 |
| libwebp | BSD-3-Clause | 可静态链接 |
| libultrahdr | Apache-2.0 | 可静态链接 |
| LibRaw | LGPL-2.1 / CDDL-1.0 | 注意静态链接 |
| OpenEXR | BSD-3-Clause | 可静态链接 |

以各仓库最新 LICENSE 为准；上架前做一次法务核对。

### 12.6 Universal binary 与公证发布（目标方案）

目标产物：

```text
dist/HDRViewer-<version>-macos15-universal.zip
  HDRViewer.app
    Contents/MacOS/HDRViewer          # arm64 + x86_64
    Contents/Frameworks/*.dylib       # arm64 + x86_64，全部 Developer ID 签名
    _CodeSignature/CodeResources
    embedded notarization ticket      # stapled
  LICENSE / NOTICE / THIRD_PARTY_NOTICES.md / Licenses/
```

发布形态仍然是 **GitHub 直发，不进 Mac App Store，不启用 App Sandbox**。公证使用
**Developer ID Application** 证书，不是 Mac App Store 证书；zip 直发不需要
Developer ID Installer（只有分发 `.pkg` 时才需要）。

#### 12.6.1 当前阻碍

| 项目 | 当前状态 | 目标 |
|---|---|---|
| 签名身份 | `project.yml`：`CODE_SIGN_IDENTITY = "-"`，ad-hoc | Developer ID Application |
| Hardened Runtime | `ENABLE_HARDENED_RUNTIME = NO` | `YES`，所有嵌套代码带 `--options runtime` |
| Team ID | `DEVELOPMENT_TEAM = ""` | Apple Developer Team ID |
| 架构 | `package-release.sh` 只构建/校验 arm64 | `arm64 + x86_64` |
| vendor | `arm64-osx-min15`、`vendor/macos-15-arm64` | 两套依赖合并成 universal dylib |
| 打包 | 只校验 arm64，`spctl` 预期失败 | 公证 + `stapler staple` + `spctl` 通过 |
| CI | 无发布流水线 | 证书/API key 注入，自动构建、公证、校验 |

#### 12.6.2 前置条件

1. 加入 **Apple Developer Program**（个人/组织，年费 $99）。
2. 在 Certificates, Identifiers & Profiles 创建 **Developer ID Application** 证书：
   - 用 Keychain Access 生成 CSR → 上传 → 下载 `.cer` → 导入登录钥匙串；
   - 确认私钥存在：`security find-identity -v -p codesigning`；
   - 记录 Team ID（10 位）。
3. 生成 notarization 凭据，二选一：
   - Apple ID + **app-specific password**（本机开发/手动发布）；
   - App Store Connect **API Key**（`.p8` + Key ID + Issuer ID，推荐 CI）。
4. 不需要为 Developer ID 公证开启 App Sandbox；但必须开启 Hardened Runtime。
5. 准备一台干净的 macOS 15 Apple Silicon 和一台 Intel Mac（或可靠的 Intel VM/CI）
   做最终验收；Rosetta 只能用于冒烟，不能替代 Intel 上的 Metal/EDR 验证。

#### 12.6.3 Universal 依赖

当前 `build-deps.sh` 只处理 arm64：

```text
vendor/vcpkg_installed/arm64-osx-min15/
vendor/macos-15-arm64/
```

需要新增 x86_64 构建，并合并为 universal：

1. 新增 `scripts/vcpkg-triplets/x86_64-osx-min15.cmake`，内容与 arm64 triplet 对齐：
   ```cmake
   set(VCPKG_TARGET_ARCHITECTURE x86_64)
   set(VCPKG_CRT_LINKAGE dynamic)
   set(VCPKG_LIBRARY_LINKAGE dynamic)
   set(VCPKG_CMAKE_SYSTEM_NAME Darwin)
   set(VCPKG_OSX_ARCHITECTURES x86_64)
   set(VCPKG_OSX_DEPLOYMENT_TARGET 15.0)
   ```
2. 分别安装两套 vcpkg 依赖：
   ```bash
   vcpkg install libjxl libjpeg-turbo --triplet=arm64-osx-min15 ...
   vcpkg install libjxl libjpeg-turbo --triplet=x86_64-osx-min15 ...
   ```
   brotli / highway / lcms 作为 libjxl 依赖会一起生成；不要在最终包里依赖 Homebrew。
3. libultrahdr 单独构建两次：
   ```bash
   cmake -S vendor/src/libultrahdr -B vendor/build-uhdr-arm64 \
     -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 ...
   cmake -S vendor/src/libultrahdr -B vendor/build-uhdr-x86_64 \
     -DCMAKE_OSX_ARCHITECTURES=x86_64 -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 ...
   ```
4. 对每个真实 dylib 执行 `lipo -create arm64/... x86_64/... -output universal/...`。
   注意保留 soname / symlink（`libjxl.dylib`、`libjxl.0.13.dylib`、`libjxl.0.13.0.dylib`），
   不要只复制被解引用后的文件名；当前 post-build 的 soname 去重逻辑要同步 universal 路径。
5. 新目录建议：
   ```text
   vendor/macos-15-universal/include/
   vendor/macos-15-universal/lib/          # 所有 dylib 都是 fat
   ```
   `project.yml` 的 `VENDOR_PREFIX` / `VCPKG_PREFIX` 改指向 universal 目录；头文件两套相同。
6. Universal 合并后逐个检查：
   ```bash
   for f in HDRViewer.app/Contents/MacOS/HDRViewer \
            HDRViewer.app/Contents/Frameworks/*.dylib; do
     echo "$f: $(lipo -archs "$f")"
     lipo -thin arm64 "$f" -output /tmp/a; vtool -show-build /tmp/a | grep minos
     lipo -thin x86_64 "$f" -output /tmp/x; vtool -show-build /tmp/x | grep minos
   done
   ```
   每个切片都必须是 `minos 15.0`；不能出现 arm64-only 依赖。

如果以后改用 SwiftPM/XCFramework，可以把 universal 动态库封装成 `.xcframework`；
当前直接 `lipo` 合并动态库更简单，也与现有 `Contents/Frameworks + @rpath` 结构一致。

#### 12.6.4 Universal App 构建

`project.yml` 增加/覆盖：

```yaml
ARCHS: "arm64 x86_64"
ONLY_ACTIVE_ARCH: NO
MACOSX_DEPLOYMENT_TARGET: "15.0"
ENABLE_HARDENED_RUNTIME: YES
CODE_SIGN_STYLE: Manual
CODE_SIGN_IDENTITY: "Developer ID Application"
DEVELOPMENT_TEAM: "<TEAM_ID>"
```

`package-release.sh` 建议增加 `UNIVERSAL=1` 模式：

```bash
xcodebuild \
  -project HDRViewer.xcodeproj \
  -scheme HDRViewer \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO \
  build
```

先在 `CODE_SIGNING_ALLOWED=NO` 下构建，再由发布脚本统一签名，避免 Xcode 中间产物
出现 ad-hoc 签名；如果保留 Xcode 签名，则必须确保 post-build 脚本对所有 dylib
重新签名时使用同一个 Developer ID + hardened runtime，而不是当前的 `-`。

`ARCHS` 只有依赖全是 universal 时才会得到 universal App；任一 vendor dylib 只有单架构，
Xcode 会链接失败或产生只在单架构可加载的包。先在依赖阶段解决，不要用 `lipo` 只拼主程序。

#### 12.6.5 Developer ID 签名

签名顺序必须 **inside-out**：嵌套 dylib → 主 App，不要用 `--deep` 来“一次性签所有东西”。

```bash
IDENTITY="Developer ID Application: Your Name (TEAMID)"
APP="dist/HDRViewer.app"

# 1) 所有内嵌 dylib，先签
for f in "$APP/Contents/Frameworks"/*.dylib; do
  codesign --force --options runtime --timestamp \
    --sign "$IDENTITY" "$f"
done

# 2) 主 App 最后签；当前没有沙盒 entitlement
codesign --force --options runtime --timestamp \
  --sign "$IDENTITY" "$APP"
```

要求：

- 所有 Mach-O（主程序、dylib、helper）都带 **secure timestamp**；
- 所有代码使用同一个 Team 的 Developer ID；不要混 ad-hoc 或自签；
- `Hardened Runtime` 开启；不要为图省事关掉；
- Release 包不能有 `com.apple.security.get-task-allow`；
- 只有确实需要加载非同 Team 插件时才考虑
  `com.apple.security.cs.disable-library-validation`；本项目应优先把所有 dylib 签成同一身份，
  不要默认加这个 entitlement。
- 用 `codesign --verify --deep --strict --verbose=2` 做**验证**是安全的；
  用 `--deep` 做**签名**会掩盖嵌套签名问题，不推荐。

#### 12.6.6 公证与 staple

先创建 notarization 凭据（只做一次，本机）：

```bash
xcrun notarytool store-credentials "HDRViewer-notary" \
  --apple-id "you@example.com" \
  --team-id "TEAMID" \
  --password "app-specific-password"
```

CI 推荐 App Store Connect API Key（不要提交 `.p8` 到仓库）：

```bash
xcrun notarytool store-credentials "HDRViewer-notary" \
  --key "AuthKey_XXXXXXXXXX.p8" \
  --key-id "KEYID" \
  --issuer "ISSUER-UUID"
```

生成待公证 zip（必须保留 App 顶层目录）：

```bash
ditto -c -k --keepParent "$APP" "dist/HDRViewer-notarize.zip"
xcrun notarytool submit "dist/HDRViewer-notarize.zip" \
  --keychain-profile "HDRViewer-notary" --wait
```

`notarytool` 返回 `Accepted` 后，把票据 stapling 到 App 上；再打包最终 zip：

```bash
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=4 "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
```

如果 `Invalid`/`Rejected`：

```bash
xcrun notarytool log <submission-id> \
  --keychain-profile "HDRViewer-notary" notary-log.json
```

常见原因：

- 有 dylib 没签名、签名身份不一致，或没有 `--options runtime` / `--timestamp`；
- Release 里带 `get-task-allow` 或调试 entitlement；
- 用了 ad-hoc/自签，而不是 Developer ID；
- 对嵌套代码只做了 `--deep` 签名；
- 重新签名后仍提交旧 zip / 旧 archive，而不是当前 App（每次重签都要重新生成 zip 并提交）；
- 主程序架构与内嵌库不一致。

`staple` 只作用于 App；最终 zip 里还应包含 `LICENSE`、`NOTICE`、`THIRD_PARTY_NOTICES.md`、
`Licenses/`。最终 zip 的 SHA256 和 notarization submission id 写进 Release 说明。

#### 12.6.7 CI 发布流水线

普通 PR/CI：

- arm64 Debug/Release 构建 + 全量测试 + baseline fixtures；
- 不跑公证，节省凭据和时间；
- 可选：`arch -x86_64` 冒烟（需要 Rosetta）。

Release tag/手动触发：

1. 导入 Developer ID `.p12` 到临时 keychain；
2. 解析/缓存 universal vendor 依赖；
3. 构建 universal App；
4. 校验所有 Mach-O 的双架构与 `minos 15.0`；
5. inside-out 签名；
6. 生成 zip → `notarytool submit --wait`；
7. `stapler staple` + `spctl` + `codesign --verify`；
8. 生成最终 zip + SHA256 + 上传 artifact/Release。

CI secrets：`DEVELOPER_ID_P12`、`P12_PASSWORD`、`TEAM_ID`、`NOTARY_KEY_ID`、
`NOTARY_ISSUER_ID`、`NOTARY_PRIVATE_KEY`（或 Apple ID app-specific password）。
不要把证书、`.p8`、密码写进 `project.yml`、脚本或日志。

#### 12.6.8 验收清单

- [ ] 主程序和 `Contents/Frameworks/*.dylib` 都是 `arm64 + x86_64`
- [ ] 每个切片 `vtool -show-build` 的 `minos` 都是 15.0
- [ ] `codesign --verify --deep --strict` 通过
- [ ] `codesign -dv --verbose=4` 显示 Developer ID，且 Hardened Runtime 开启
- [ ] Release 无 `get-task-allow`
- [ ] `xcrun stapler validate` 通过
- [ ] `spctl --assess --type execute --verbose=4` 接受
- [ ] 从最终 zip 解压到干净 macOS 15 后，第一次双击无 Gatekeeper 警告
- [ ] Intel Mac 上实际打开、解码、HDR/EDR、缩放/网格正常
- [ ] Apple Silicon 上同样通过
- [ ] Release 说明包含 submission id、SHA256、universal 标识

#### 12.6.9 实施顺序与风险

推荐顺序：

1. 先做 universal 依赖 + universal App（即使仍 ad-hoc 签名）；
2. 在干净 Intel/Apple Silicon 上验收架构与运行；
3. 再开 Hardened Runtime + Developer ID 签名；
4. 最后接 notarytool/staple 和 CI。

风险：

- **体积**：universal 会让主程序和所有内嵌 dylib 基本翻倍；下载包会明显变大，
  具体体积以产物为准，需要在 Release 说明里标注。
- **x86_64 依赖**：libjxl 的 highway/SIMD、libjpeg-turbo、libultrahdr 都必须有 x86_64 切片；
  任意一个漏掉，universal App 会在 Intel 上加载失败。
- **公证被拒**：优先看 notary log，按“签名身份/嵌套代码/hardened runtime/entitlement”顺序排查，
  不要盲目加宽 entitlement。
- **Intel 真机缺口**：Rosetta 冒烟不等于 Intel 验收，尤其 Metal/EDR 和旧 GPU 行为。
- **凭据管理**：Developer ID 私钥和 notarization API key 只能进 keychain/CI secret；
  证书泄露需要立即吊销并重新签名发布。

#### 12.6.10 参考资料

- [Apple: Notarizing macOS software before distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
- [Apple: Customizing the notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)
- [Apple: Hardened Runtime](https://developer.apple.com/documentation/security/hardened-runtime)
- [Apple: Building a universal macOS binary](https://developer.apple.com/documentation/apple-silicon/building-a-universal-macos-binary)
- `xcrun notarytool --help`、`xcrun stapler --help`、`codesign --help`（随 Xcode 工具链更新）

---

## 13. 里程碑

### M0：骨架

- AppKit 窗口 + `MTKView`。
- `extendedLinearITUR_2020` + `rgba16Float` + EDR。
- 棋盘格/测试图，headroom HUD。
- 验证内建屏和 SDR 屏的 headroom 差异。

### M1：SDR 浏览

- ImageIO 解码 JPEG/PNG/HEIC/WebP。
- 缩放、平移、适应窗口、100%。
- 元数据面板：尺寸、位深、色彩空间。
- 缩略图与缓存。

### M2：HDR PQ/HLG

- ImageIO `kCGImageSourceDecodeToHDR`。
- Core Image 转线性 BT.2020。
- PQ/HLG 线性化。
- tone mapping + SDR fallback。
- 内容 headroom 显示。

### M3：增益图

- libavif AVIF gain map。
- libultrahdr Ultra HDR。
- ImageIO ISO/Apple auxiliary 读取。
- headroom 模拟/调试滑杆。
- 增益图元数据面板。

### M4：JXL 与 RAW

- libjxl 解码，保留原始 PQ/HLG，Core Image 转到线性 BT.2020 输出。
- `CIRAWFilter` RAW 支持。
- 预览图优先、全尺寸后台。
- RAW 元数据与 HDR 提亮。

### M5：打磨

- 大图 tile、性能优化。
- 错误处理与格式矩阵测试。
- 打包 arm64 Release（`ditto` zip）并补 README；universal + 公证的目标流程见 12.6。
- 许可证核对。

---

## 14. 风险与对策

| 风险 | 影响 | 对策 |
|---|---|---|
| ImageIO HDR 行为随系统版本变化 | 显示不一致 | 解码器抽象；golden tests；关键格式用原生库 |
| gain map 格式碎片化 | 融合错误 | 按 ISO/Apple/Ultra HDR 分开实现；优先系统合成 |
| HEVC 专利与许可 | 分发风险 | 优先 ImageIO；必要时法务评估 |
| LGPL 静态链接 | App Store 风险 | 动态链接或替换实现；法务核对 |
| 未公证的预编译包 | 首次打开被 Gatekeeper 拦截 | README 写明「仍要打开」步骤；介意体验再上 Developer ID + 公证 |
| 面板只有 P3 | BT.2020 被映射 | 接受系统映射；需要时先转显示器空间 |
| 大图内存 | OOM | tile、降采样、字节级 LRU |
| 双重色彩管理 | 颜色错误 | 显式状态机；每层只转一次 |
| RAW 默认渲染差异 | 观感不一致 | 固定 CIRAWFilter 参数；提供“中性”开关 |
| tone mapping 偏色 | 高光异常 | 亮度域映射，按比例缩放 RGB |
| HDR 关闭/跨屏 | 过曝或发灰 | 监听屏幕变化，重算 headroom |

---

## 15. 实现进展（M0）

> 更新时间：2026-11-30
>
> 代码位置：`hdviewer_mac/HDRViewer/`
>
> 工程：`hdviewer_mac/HDRViewer.xcodeproj`（由 `project.yml` 生成）

### 15.1 已完成

| 模块 | 状态 | 说明 |
|---|---|---|
| Xcode 工程 | 完成 | Swift 5、AppKit 纯代码 UI；部署目标 macOS 15.0 |
| 本地文件夹浏览 | 完成 | 始终递归扫描子目录；目录树按层级展示，胶片条只显示当前目录的直接图片 |
| 单文件打开 | 完成 | Finder「打开方式」/命令行传图片文件时，以父目录为根扫描，扫描完成后选中该文件并切到单张；`Info.plist` 注册 `public.image`、JXL 与常见 RAW 为 Viewer |
| 扫描规则 | 完成 | 跳过隐藏文件、package、符号链接；递归模式显示相对路径；自然排序 |
| ImageIO 解码 | 完成 | `kCGImageSourceDecodeToHDR`；macOS 26+ 开启 `kCGComputeHDRStats` |
| JXL 解码 | 完成 | libjxl，4 worker 线程；保留原始 PQ/HLG；全量解码后由 Core Image 缩放到最长边 8192 |
| RAW 解码 | 完成 | `CIRAWFilter`；`extendedDynamicRangeAmount = 1.0`；方向统一 |
| Ultra HDR | 完成 | libultrahdr；JPEG gain map 融合；失败回退 ImageIO |
| 元数据 | 完成 | 尺寸、位深、色彩空间、content headroom、帧数、alpha、方向 |
| 线性 BT.2020 | 完成 | Core Image → `rgba16Float` 纹理 |
| EDR 输出 | 完成 | `CAMetalLayer`、`extendedLinearITUR_2020`、`rgba16Float` |
| Tone mapping | 完成 | 亮度域 shoulder；SDR 内容直接输出；HDR 内容按显示 headroom 压缩 |
| 缩略图 | 完成 | 异步生成 + `NSCache`；JXL 走系统 Quick Look，其他走 ImageIO；带 EXIF 方向 |
| 缩略图缓存 | 完成 | 内存 `NSCache` 上限 600 张 / 256MB（按像素字节计 cost）；磁盘缓存 key 为 `文件 ID + mtime + 尺寸`（拿不到 ID 时退回路径），文件名带 `v2-` 前缀，旧 key 条目启动时清理；上限 512MB，超过后裁到 256MB，60 天过期；菜单「文件 → 清理缩略图缓存…」可手动清空 |
| 文件夹监听 | 完成 | FSEvents 递归监听当前根目录，0.3 秒去抖，按事件路径增量更新列表；目录改名用文件 ID 配对后按前缀迁移，不重新枚举；只在当前图像内容变化时重新解码 |
| 空状态 | 完成 | 未打开文件夹、扫描中、无匹配图像三种提示 |
| 最近文件夹 | 完成 | `UserDefaults` 持久化，顶部“最近”下拉 |
| 刷新 / 键盘 | 完成 | 刷新按钮、`Cmd+R`；←/→ 上一张/下一张；↑/↓ 不切换图像；点击图像焦点回列表 |
| 缩放/平移 | 完成 | 鼠标滚轮/触控板/拖拽；双击复位 |
| 增益图自融合 | 完成 | 解析 ISO 21496-1 / `HDRToneMap` 元数据，用 Core Image 内核在 GPU 上融合 `HDR = max(0, (SDR + baseOffset) * recovery - alternateOffset)`；失败回退 ImageIO |
| 调试面板 | 完成 | 「调试」菜单 / `Cmd+D`：gain map 来源、base/alt headroom、增益范围、gamma、offset；「Gain map 自融合」可切换实现 |
| 浏览性能 | 完成 | 可配置内存缓存预算（默认自动）、小图 `NSCache` + 大图 LRU 槽位、方向感知 3 张预读（最多 2 路并发）、在途预取接管、可取消解码、JXL 切换先出预览、命中时零加载态 |
| 纹理上传异步化 | 完成 | `ImageRenderer.setImage` 不再在主线程序列化 `CIContext.render` + `waitUntilCompleted`：纹理创建与渲染移到串行上传队列，主线程只提交请求；上传 / 绘制使用不同 `MTLCommandQueue`，旧帧重绘不被上传阻塞；可取消 token 只允许最新一次上传落地，成功后回主线程原子替换 texture / imageSize / headroom 并触发重绘；新增 `ImageRendererUploadTests` |
| HUD | 完成 | 内容/显示/潜在 headroom、色彩空间、位深等 |
| 解码管线 | 完成 | 从 `ImageLoader` 抽出 `DecodePipeline`：URL → `CIImage` + 元数据的纯解码入口，不依赖缓存、队列与 UI；`ImageLoader` 只保留缓存、预取与调度 |
| 解码集成测试 | 完成 | `Tests/DecodePipelineTests.swift`，素材在运行时生成（32×32 / 64×64）：PNG 8/16-bit、JPEG（EXIF 方向）、HEIC、32-bit float TIFF、JXL（无损 sRGB + PQ）、Ultra HDR、EXR、Radiance、JPEG 2000、`rgba16Float` 纹理回读；真实 RAW 通过环境变量做可选回归 |
| OpenEXR / Radiance / JP2 | 完成 | 三者都走 ImageIO：EXR 保持 32-bit float 与 `extendedLinearSRGB`，Radiance 解为 16-bit half float 线性，JP2 走 `public.jpeg-2000`；扩展名由 ImageIO 的 UTI 自动进入白名单，无需手工维护 |
| float 容器 headroom | 完成 | EXR / Radiance / float TIFF 的 `CGImageGetContentHeadroom` 恒为 0，新增 `HeadroomEstimator` 用 `CIAreaMaximum` 统计峰值，headroom 从 1.0 修正为实际峰值（实测 EXR 7.66、Radiance 4.24） |
| 查看菜单与显示模式 | 完成 | 可见性（信息面板/胶片条/调试信息）、视图模式（网格/单张）、缩放适配（适应/1:1/填充）、背景样式（深/浅/跟随系统）、缩略图尺寸（小/中/大），偏好持久化 |
| 网格视图 | 完成 | `GridViewController` 覆盖预览画布，显示当前目录的直接图片；单选、进入网格时自动滚到当前图、方向键按列导航并自动滚动跟随（底部让开悬浮胶片条）、Return 在网格/单张间循环（`⌥Return` 保留目录展开/折叠）、双击进入单张、Esc 返回；胶片条与 inspector 同步；`G`/`E`、工具栏单按钮和「查看 → 视图模式」切换，`ViewPreferences.viewMode` 持久化；网格与胶片条共享 `ThumbnailProvider`（同 key 合并请求、4 路并发上限）；暗色/空目录用 `--grid-snapshot` 验收 |
| 解码 / 帧缓存稳定性 | 完成 | `FrameCache` 所有公开入口加锁，修复主线程展示与 `frameQueue` 解码的并发读写；`ImageLoader.cancelAllRequests()` 在清空预览 / 空目录时取消用户与预取任务并作废在途回调；`MainViewController` 用当前图像身份丢弃过期解码 / 预览结果；新增 LRU、超预算与并发访问测试，Thread Sanitizer 通过 |
| 浏览层复用 | 完成 | `ImageIdentity` 统一文件身份、`isSameFile`/`hasSameContent` 与缓存 key，供解码、预览、缩略图、FolderMemory 和浏览器共用；`DecodeCoordinator` 接管加载去抖、预览、预取与取消，`MainViewController` 只做视图同步；Filmstrip/Grid 共用 `ThumbnailBrowserViewController`、缩略图 cell、选择 / index / 滚动钩子，`selectInBrowsers` 统一双视图选中；`FolderItemMerger` 以纯函数合并 FSEvents diff（改名前缀迁移、删除前缀、自然排序） |
| 解码缓存拆分 | 完成 | `MemoryCachePreferences` / `MemoryCacheBudget` 与 `DecodedImageCache` 从 `ImageLoader` 移出；小图 `NSCache` + 大图 LRU/pin 独立测试，覆盖超预算跳过、LRU、pin、小图升级大图和预算切换 |
| 解码调度拆分 | 完成 | `DecodeScheduler` 接管用户 / 预取队列、在途去重、generation 取消和并发门；`ImageLoader` 只组合缓存与预取策略；新增冷解码 → 缓存命中的 `ImageLoaderTests` |
| 元数据构造统一 | 完成 | `ImageMetadataBuilder` 统一 ImageIO / gain map / JXL / RAW / Ultra HDR 五个入口的帧字段、尺寸、headroom 和代理归一化；单帧自动清空动画时长与循环数，新增 builder 单测 |
| 渲染 / 键盘常量 | 完成 | `RenderLimits.maxTextureDimension` 统一 JXL 代理上限、`ImageRenderer` 纹理尺寸与菜单文案；`KeyCode` 常量替代视图里的裸 keyCode；缩略图点击后的焦点统一走 `focusNavigationView` |
| 窗口 / 调试拆分 | 完成 | `MainWindowController` 的工具栏、菜单校验与调试入口拆到独立扩展文件，主文件 803→359 行；调试截图、按键注入与 `--ui-script` 驱动入口集中到 `HDRViewer/Debug/` |
| 键盘路由统一 | 完成 | 新增 `ViewCommandRouter`：网格模式无条件接管方向键 / Return / Esc，zen 单张接管左右键 / Return；文本输入、sheet 和带修饰键的组合放行；视图切换延迟一轮 runloop，避免同一事件被新第一响应者二次处理 |
| 空状态复用 | 完成 | 新增 `EmptyStateView`，统一网格、胶片条和图像区的居中提示文字；浏览器目录空状态保留标题 + 副标题结构 |
| EXIF 信息与复制（第 3 期） | 完成 | `ExifSummary` 从 ImageIO 属性解析机身 / 镜头 / 光圈 / 快门 / ISO / 焦段 / 拍摄时间，拼进「拍摄」分组；面板标题栏「复制」按钮复制全部，逐行右键复制值或整行 |
| 窗口三段式布局（第 1 期） | 完成 | 左栏目录树 + 236pt 信息面板（名称/尺寸/位深/帧/色彩空间/headroom/方向/代理），右栏预览 + 112pt 胶片条占位（可折叠到 28pt）；外层保留可拖动 sidebar，内层用 Auto Layout 固定高度 |
| 侧边栏文件夹树 | 完成 | 树里只留目录（含根节点），图片移入胶片条；`BrowserTreeBuilder` 按 `displayPath` 建树并归集每个目录的直接图片，徽标显示本目录张数；`NSOutlineView` + source list，重建时保留展开与选中 |
| 胶片条与逐目录记忆 | 完成 | `NSCollectionView` 横向缩略图，选中与预览双向同步；切换目录时由 `FolderMemory` 回到该目录上次查看的图片（按 URL → fileID → 原索引兜底）；缩略图磁盘缓存改由胶片条负责 |
| 大图内存 | 完成 | JXL 超过 8192 长边时改用 `JxlDecoderSetImageOutCallback` 按整数倍格点降采样，不再分配全尺寸输出缓冲；菜单「设置 → 大图解码」可在代理/全尺寸间切换。3 张 75MP 实测进程占用 2697MB → 1151MB |
| HDR 显示验证矩阵 | 完成 | 把 tone mapping 抽成 `ToneMapPipeline`（实时渲染与测试共用同一 shader），用离线 Metal 渲染覆盖「内容 headroom × 显示 headroom」矩阵：SDR/HDR 直通、4× 压到 1×/2×/4×、16× 渐近上限、保色相、单调性；实机项（SDR 屏、HDR 屏、换屏）列入 5.5 的人工清单 |
| 多帧 / 动画 | 完成 | ImageIO 容器（HEICS、动画 AVIF/WebP、GIF、APNG、多页 TIFF）按需逐帧解码；JXL 动画由 libjxl 顺序解出全部帧。播放条支持播放/暂停、拖动进度、上一帧/下一帧（空格、`,`、`.`），HUD 显示「第 k/N 帧 · fps」 |
| 逐帧缓存 | 完成 | `FrameCache` 按字节预算做 LRU（默认 256MB），播放时提前解下一帧；`ImageIOFrameProvider` 内存里只留缓存中的几帧 |
| 开源许可 | 完成 | 源码采用 **Apache-2.0**（`LICENSE` 全文 + `NOTICE` 署名）；发布包根目录附 `LICENSE`、`NOTICE`、`THIRD_PARTY_NOTICES.md` 与 `Licenses/`，满足 Apache-2.0 的随分发义务 |
| README 与 Release 打包 | 完成 | `README.md` 覆盖安装（含 Gatekeeper 放行）、命令行/Finder 打开、格式矩阵、构建与测试；`scripts/package-release.sh` 构建 Release、校验 arm64 与签名、收集第三方许可，产出 `dist/HDRViewer-<版本>-macos15-arm64.zip` |
| ISO 21496-1 端到端 | 完成 | 用 ImageIO 的 `kCGImageDestinationEncodeToISOGainmap` 生成 HEIC/AVIF（float 图 + `CGImageCreateCopyWithContentHeadroom` 标记 headroom），测试覆盖「解析 `HDRToneMap` 元数据 → 取增益图像素 → GPU 融合」，并与 ImageIO 的 HDR 解码逐带对照 |
| 目录栏可达性 | 完成 | 外层 sidebar 分隔线的命中区两侧各加宽 4pt；折叠后没有分隔线可拖，窗口左缘留一条 8pt 透明命中带（`SidebarEdgeHandleView`），按下即展开、继续拖动调宽；菜单项补上 `⌃⌘S` |
| A+B 暗房界面 | 完成 | 统一 `NSToolbar`（侧栏跟踪分隔线 + 居中标题）、全高目录树、右侧信息 inspector；`sourceList` 内嵌圆角选中、等宽数字；窗口底层模糊底图 + 侧栏/检查器/工具栏玻璃；悬浮玻璃胶片条 + 播放条/HUD 自动避让；`GlassSurfaceView` 在 26 用 Liquid Glass、15 用 HUD/sidebar 毛玻璃 |
| 浅色主题 | 完成 | `Theme` 改动态色（窗口/分隔线/玻璃 tint/底图压暗/选中色）；「设置 → 外观」支持跟随系统 / 浅色 / 深色并持久化；侧栏浅蓝底深字、深色下蓝底白字；胶片条、播放条随主题切换玻璃与文字；层背景与底图在 `viewDidChangeEffectiveAppearance` 刷新 |
| 画布配色与目录树单选 | 完成 | 背景样式新增「跟随主题」并设为默认（深色炭灰 / 浅色暖灰）；`ToneMapPipeline` 清屏色改用 `MTKView.clearColor`，修复纯黑背景；目录树通过 proposed selection / selectionDidChange / `selectAll` 三重约束保证单选 |
| 右侧 inspector 分析区 | 完成 | 顶部 HDR 亮度直方图（log 亮度、1× 与内容 headroom 标记）、内容 / 显示 / 潜在 headroom 仪表；元数据分组折叠；直方图在后台 192px 缩略图上计算并用 token 丢弃旧结果 |
| 直方图 RGB、文件分组与编辑菜单 | 完成 | 直方图支持亮度 / RGB 切换并持久化；headroom 仪表去掉固定的潜在行；文件分组移到最后并增加目录、大小、修改时间、格式；补全标准编辑菜单，搜索框 Cmd+A 恢复 |
| HUD 开关与禅模式扩展 | 完成 | HUD 默认关闭，Cmd+D / 工具栏按钮切换；F 本地 key monitor 一键收起左右侧栏、胶片条和 HUD（文本输入时放行）；总数只保留工具栏状态，移除左栏头重复计数 |
| 中英双语 | 完成 | 新增 `L10n`：系统首选中文显示中文，其他语言回退英文；菜单、工具栏、目录栏、胶片条、HUD、inspector、提示与解码错误全部接入；`-AppleLanguages` 验证中文 / 英文 / 法语回退 |
| 目录搜索与禅模式 | 完成 | 左栏搜索框定位目录；F 用本地事件监听一键收起 / 恢复左右侧栏，文本输入时放行；启动时按显式偏好恢复信息面板，避免禅模式退出后右栏消失 |

### 15.2 已验证

- 递归扫描 `/tmp/hdrviewer-test`：5 张全部进入目录树，树里只显示目录。
- Apple gain map JPEG：解码为 10-bit、content headroom 8.0；Core Image 输出最大线性值 4.07，确认 HDR 未被截断。
- 4096×2731 JPEG：Metal 纹理回读 `max = 1.0, mean = 0.46`，确认纹理有实际像素。
- JPEG EXIF orientation 1–8、HEIF orientation 8、ARW orientation 8：与 `CIImage(contentsOf:options:[.applyOrientationProperty: true])` 参考结果比对，方向一致。
- 缩略图、刷新按钮、`Cmd+R`、`Cmd+[` / `Cmd+]` 已接入；←/→ 切换，↑/↓ 不参与图像切换；点击图像后焦点回到列表。
- 网格视图：内容宽 420pt 时 2 列、640pt 时 3 列；方向键、`G`/`E`、Return/Esc、胶片条与 inspector 选中同步均通过 `--ui-script` 验证；48 张目录连续下移/上移时选中格始终可见，末行自动停在胶片条上方；亮色/暗色/空目录用 `--grid-snapshot` 检查。
- FSEvents 增量：运行中新增 + 删除文件，网格和胶片条从 3→4→3，计数与选中同步；`FolderItemMergerTests` 覆盖 upsert、删除、目录前缀删除、改名迁移和自然排序。
- 最近文件夹已写入 `UserDefaults`；Debug 启动后可用“最近”下拉重新打开。
- JXL：10147×7610（77MP）样本为 PQ、intensity 2306 nits，headroom 11.36，纹理为 8192×6144；解码+上传约 1.8 秒。
- SDR JXL 回归：sRGB、intensity 255，headroom 1.0，4096×2731 解码约 0.3 秒。
- RAW：ARW 4240×2832、orientation 8，经 `CIRAWFilter` 输出后纹理为 2832×4240，headroom 4.0。
- Ultra HDR：Apple gain map JPEG 经 libultrahdr 解码，384×512，headroom 8.0，Display P3 线性输出。
- 普通 JPEG 回归通过，仍走 ImageIO 路径。
- JXL 缩略图：由 `QLThumbnailGenerator` 生成 96px 缩略图（与 `qlmanage -t` 同源），列表不再显示占位图。
- FSEvents：向已打开目录新增 / 删除 / 修改文件都会触发重扫；只有当前查看文件的 mtime 变化时才重新解码，其他文件变更不动画面。
- FSEvents 增量：事件只解析涉及到的路径，不再整目录枚举；新增/删除、新增目录补扫、整目录删除均已验证，列表按 URL diff 增删行并保留选中项。
- 目录改名：递归模式下旧目录和新目录的 `fileResourceIdentifier` 相同即判定为改名，`moves=1`、零 upsert，不重新枚举子树；列表路径立即变成新路径，选中项按文件 ID 跟随，不重新解码。
- 文件改名：走 `removals + upserts`，选中项同样按文件 ID 跟随，缩略图磁盘缓存文件数不变（key 用文件 ID），HUD 路径同步更新。
- 目录移出/移入监视根：移出走前缀删除（选中项消失时落到下一张），移入走子树补扫。
- 缩略图磁盘缓存：写入 `~/Library/Caches/com.yunlu.HDRViewer/Thumbnails`；二次启动命中磁盘后不再重写文件，也不再调用 Quick Look。
- 解码管线集成测试：23 个用例（1 个按需跳过）全部通过。素材全部在临时目录现场生成，不依赖仓库外的样本：

| 用例 | 素材 | 断言 |
|---|---|---|
| PNG 8-bit | 32×32，灰 128 / 红 255 两条竖带 | 尺寸、位深 8、无 alpha、headroom 1.0、`kCGColorSpaceSRGB`；灰 → 0.2159、红 → (0.6274, 0.0691, 0.0164) |
| JPEG | 同上 + EXIF Orientation 6 | 方向 `.right`；色值误差 <0.008 |
| HEIC | 同上 + Orientation 6 | 方向 `.right`；色值误差 <0.008 |
| PNG 16-bit | 32×32，32768 / 65535 | `bitDepth == 16`；白色 1.0、中灰 0.2140 |
| float TIFF | 手写 32-bit RGB，ICC=linear sRGB，0.5 / 4.0 | `bitDepth == 32`；4.0 完整保留，未被裁到 1.0 |
| JXL 无损 | libjxl 编码 64×64 sRGB | 无损往返，色值误差 <0.002 |
| JXL PQ | 16-bit PQ，BT.2020，intensity 1000 | headroom 4.93；色带值 = nits/203 |
| Ultra HDR | libultrahdr 编码，HDR 1.0/4.0 + SDR 全白 + 峰值 1000 nits | headroom 4.0；解码回 1.0 与 4.0（误差 <5%） |
| EXR | ImageIO 写 32-bit float，0.5 / 4.0 | 位深 32、`extendedLinearSRGB`、值原样保留、headroom 由峰值补到 4.0 |
| Radiance | 手写 RGBE + 新式 RLE 扫描线，0.5 / 4.0 | 位深 16（half float）、线性色彩空间、误差 <1%、headroom 4.0 |
| JPEG 2000 | ImageIO 写 8-bit sRGB，灰 128 / 红 255 | 位深 8、headroom 1.0、色值与 PNG 一致（误差 <0.002） |
| HEIC 增益图 | ImageIO 写 ISO 21496-1，base 8-bit + 增益图 32×32 | 元数据 base 0 / alt 2.0、headroom 4.0；自融合 0.4965 / 3.3878，ImageIO 0.4986 / 3.3742 |
| AVIF 增益图 | 同上，AVIF 容器 | 与 HEIC 数值一致（同一编码器） |
| 渲染器纹理 | 4×1 的 0.25 / 1.0 / 4.0 / 8.0 | `CIContext` → `rgba16Float`（`.private`）回读误差 <0.5%，扩展范围未被裁 |

- Core Image 的 PQ 线性化基准是 **1.0 = 203 nits**：PQ 码值 0.5 → 0.4544、码值 0.7518（1000 nits）→ 4.93。这与 §4.1 的 203 nits 归一化约定、以及 JXL 路径按 `intensity_target / 203` 估算 headroom 完全一致，不需要额外缩放。
- 色彩矩阵与附录 B 逐项核对：sRGB 灰 0.5 → 0.214041；sRGB 红 → (0.627377, 0.069125, 0.016384)；Display P3 红 → (0.753827, 0.045751, −0.001210)，确认 P3 是 BT.2020 子集、负值在扩展范围内被保留。
- 手写 32-bit float TIFF（`tag 34675` 嵌入 ICC）可被 ImageIO 正常解码为 32 位、96bpp，0.5 与 4.0 两个色带在线性 BT.2020 中保持原值。
- JXL PQ 素材由 libjxl 编码器在测试里生成（16-bit、`JXL_PRIMARIES_2100`、`JXL_TRANSFER_FUNCTION_PQ`、`intensity_target = 1000`），解码后 `metadata.colorSpaceName` 为 `kCGColorSpaceITUR_2100_PQ`。
- Ultra HDR 素材用 libultrahdr 编码器生成（同时给 HDR/SDR intent，`target_display_peak_brightness = 1000`），解码端 `max_content_boost = 4.0`，在 16× 显示 boost 下取回完整 1.0 / 4.0。
- 真实素材回归：`HDRVIEWER_TEST_SAMPLES=~/Pictures/2025/04` 下取首个 ARW，解码约 5.5 秒，尺寸/方向/headroom（4.0）与元数据一致，中心像素非全黑/全白。
- ISO 21496-1 增益图端到端：自融合与 ImageIO 的 HDR 解码在 SDR 带差 0.002、高光带差 0.014（0.4%），HUD 与渲染器都拿到 headroom 4.0；App 日志为 `gain map fusion gainmap.heic base=0.0 alt=2.0 min=0.0 max=2.0 gamma=1.0 headroom=4.0`。
- 关键前提：float 图如果不带 headroom 标记，ImageIO 会当成 SDR 编码，写出的增益图全为 0（`AlternateHeadroom = 0`）；必须先用 `CGImageCreateCopyWithContentHeadroom` 打上 4.0 的 headroom。
- 系统写出的增益图是半分辨率 32×32、`L008`（PixelFormat 1278226488）、`BytesPerRow` 带 5 字节对齐；解码端 `CIImage(contentsOf:options:)` 能直接取到，`GainMapFusion.apply` 会缩放到 base 尺寸。
- macOS 26 起有 `CGImage.calculatedContentHeadroom`：对 0.5/4.0 的 float 图和 EXR 都返回 4.0，与 `HeadroomEstimator` 的 CI 峰值统计一致；当前保留 CI 实现，保证 macOS 15 上行为一致。
- EXR / Radiance / JP2 在 App 内实测（2048×1024 EXR、1024×512 HDR、2048×1024 JP2）：三者都进入列表，解码结果分别为 `depth=32 headroom=7.66`、`depth=16 headroom=4.24`、`depth=8 headroom=1.0`，色彩空间均为 `kCGColorSpaceExtendedLinearSRGB`（JP2 为 sRGB），纹理上传正常。
- 三者在解码阶段都不受 `kCGImageSourceDecodeToHDR` 请求影响：EXR/HDR 的 4.0 不会被 tone map 或裁切，ImageIO 只做解码。
- JPEG 2000 的写入受 ImageIO 限制：float 与 16-bit 输入都会被降成 8-bit sRGB（日志 `Error creating a JP2 color space: falling back to sRGB`），所以 golden 只覆盖 8-bit；外部编码器产出的 16-bit JP2 解码路径不受影响。
- 侧边栏树：递归扫描一个含 `sub1/nested`、`sub2` 的目录，树为 4 个文件夹节点、6 张图；文件夹行 32pt、图片行 44pt，侧边栏最小宽度 240pt。
- 键盘：文件夹行上 `←`/`→` 折叠展开、图片行上 `←`/`→` 切图，`↑`/`↓` 移动选中行并即时预览，`Return` 切换文件夹展开。
- 目录树只剩目录：`tree-test`（本目录 2 张）、`sub1`（2）、`sub2`（1），头部总数 6；根目录行可直接浏览根下的图片。
- 逐目录记忆脚本（`sub1 → d.exr → 根目录 → sub1`）结束后预览与胶片条选中都回到 `d.exr`，而不是首张 `c.heic`。
- 用 ImageIO 写入完整 EXIF 的 JPEG 实测：机身 Canon EOS R5、镜头 RF50mm F1.2 L USM、光圈 f/1.2、快门 1/250 s、ISO 800、焦段 50 mm、拍摄时间在面板中正确显示，滚动可达；「复制」按钮写入剪贴板的文本已核对。
- 布局在 980×660、1100×720、1440×900 三个尺寸下截图核对：目录树与预览吸收窗口变化，信息面板固定 236pt、胶片条 112pt，折叠后只留 28pt 标题栏与向上箭头。
- 排查过一次「窗口自己变成 1760×1087」：AeroSpace 之类的窗口管理器会通过 Accessibility API 反复设置窗口 frame。不是应用行为；调试窗口尺寸前需要退出这类工具。
- 点击文件夹：选中行停在文件夹上，预览切到该目录的第一张图（`sub` 有 `c.heic` 和 `nested/d.jxl` 时跳 `c.heic`；只有 `nested` 时跳 `nested/d.jxl`），`BrowserSelectionTests` 覆盖。
- 大图内存（75MP / 10000×7500 的 JXL，Debug 构建、三张同目录）：
  - 全尺寸：解码峰值 701MB/张（其中输出缓冲 572MB），三张驻留时进程占用 **2697MB**；
  - 代理 1/2：回调路径不再分配全尺寸缓冲，单张解码峰值 270MB，三张驻留 **1151MB**；
  - 解码耗时：全尺寸 220ms、代理 234ms（格点采样只处理 1/4 像素）；
  - 曾试过 N×N 盒式平均：需要跨行累加器加锁，Release 下 75MP 要 3.9 秒，已放弃并记录在代码注释里。
- tone mapping 矩阵：9 个离线渲染用例覆盖 5.5 的自动行，全部通过；4× 内容在 SDR 屏上 0.5 保持不变、4.0 压到 1.0，2× 屏上 4.0 → 1.98，4× 屏上 4.0 → 3.76，(4,2,1) 压缩后 R:G:B 仍为 4:2:1。
- 重构后 App 冒烟运行通过：EXR / Radiance / HEIC 增益图 / AVIF 照常解码与上屏，`first draw`、`texture` 日志正常。
- 多帧解码：HEICS / GIF / APNG / 动画 JXL 各 3 帧的素材，`frameCount` 与逐帧时长（0.12–0.2 秒）都被正确读出，逐帧取色的误差 <0.02；多页 TIFF 无动画时长，按 100ms 兜底。
- 播放节奏：3 帧 × 120ms 的 GIF 实测每轮 0.363 秒（理论 0.36），改用 `DispatchSourceTimer`（leeway 1ms）并把「排下一拍」放在换帧之前，消除了原本 ~5% 的累积漂移。
- 动画帧全部走 `FrameCache`：解码完当前帧就预取下一帧，播放时不再等解码；单帧超过预算则不缓存，避免挤空整个缓存。
- 发布包实测：Release app 6.0MB（10 个 dylib）、zip 2.2MB；解压后 `codesign --verify --deep --strict` 通过，运行 EXR / Radiance / HEIC 增益图 / AVIF / JXL 五种样本全部正常，扫描、纹理上传、自融合日志齐全。
- 重构后 App 冒烟运行通过：5 张样本扫描、HEIC/PNG/JPEG 解码、`3840x2160` 纹理上传、预取均正常。

- 缓存手动清理：菜单「文件 → 清理缩略图缓存…」弹出确认（显示当前占用），清理后状态栏提示释放大小、4 秒后恢复张数，列表缩略图自动重建。
- 旧缓存迁移：启动时删除无 `v2-` 前缀的旧条目（实测清掉 1806 个 / 20MB），之后目录里的文件全部由新 key 方案生成。
- ISO 21496-1 自融合：HEIC 样本解析出 `base 0.00 EV / alt +2.77 EV / gain -1.23~+2.77 EV / γ 1.00 / offset 0.0296`，融合后 headroom 6.82×，与 ImageIO 解出的 6.82× 一致。
- 自融合与 ImageIO 的数值对比：同一样本裁 256×192 区域在线性域比较，平均绝对差 0.0045，肉眼与 ImageIO 结果一致。
- 自融合失败（无增益图、元数据不完整、内核不可用）会静默回退 ImageIO，JXL/RAW/JPEG 回归正常。
- Golden tests：`Tests/GainMapFusionTests.swift` 共 9 个用例全部通过，覆盖元数据解析、`recovery`/`fusedValue` 数学、gamma、offset 与负值截断、以及 2×2 内核输出和 1×1 增益图放大。
- 浏览性能（77MP JXL 样本）：4 worker 线程下单张解码约 1.2 秒（单线程约 1.9 秒，8 线程约 0.84 秒）；预取完成后前后切换命中大图槽位，约 60–76ms 出图，日志为 `memory hit`。
- 预取窗口：首屏后立即预读后 3 张，约 1.2 秒内完成两张、1.4 秒内完成第三张；连按 → 或 ← 时窗口按方向切换。
- 连续快速切换（0.35 秒/张）：前进 6 张、后退 6 张全部 `memory hit`，没有重新解码；8GB 预算下可保留 10 张以上 77MP 图。
- 在途预取被用户选中时日志为 `promote prefetch`，直接接管原解码任务，不再重复解码同一张图。
- 内存缓存上限：默认「自动」在本机（32GB+ 物理内存）取 8GB，日志为 `memory cache total=8 GB small=1 GB large=7 GB`；切到 4GB 后立即重算为 `total=4 GB small=1 GB large=3 GB`，菜单勾选状态正确，选择写入 `UserDefaults`。
- 小图（HEIC / JPEG）二次访问命中 `NSCache`，日志为 `memory hit`，不重新解码，也不显示加载提示。
- 连按 ←/→：过期的 JXL 解码约 100ms 内退出，冷启动的最终图像约 1.2 秒显示；命中预取时直接出图。
- JXL 切换时 Quick Look 预览在 0.4 秒内铺满画面，同时显示「正在解码」提示；命中缓存或槽位时不显示该提示。
- 空状态：启动未选目录显示“打开一个文件夹开始”，空目录显示“没有找到可显示的图像”，扫描期间显示“正在扫描…”。
- 源码依赖构建通过：vcpkg `arm64-osx-min15` 编译的 libjxl / brotli / highway / lcms / libjpeg-turbo 以及 libultrahdr 全部为 `minos 15.0`。
- App 二进制只引用 `@rpath/libjxl*`、`@rpath/libuhdr*`；运行时从 `HDRViewer.app/Contents/Frameworks` 加载，不再依赖 `/opt/homebrew`。
- Debug 构建和运行通过。
- Debug/Release 均可构建；Debug 支持命令行参数：

```bash
HDRViewer.app/Contents/MacOS/HDRViewer /path/to/folder
```

### 15.3 已修复问题

| 问题 | 根因 | 修复 |
|---|---|---|
| 选图后黑屏 | `CIContext.render` 使用 `CIRenderDestination`，目标纹理 usage 缺少 `.shaderWrite`，渲染目标为 nil | 纹理 usage 改为 `[.shaderRead, .shaderWrite, .renderTarget]` |
| 图像上下方向不对（部分图片更明显） | `CIContext.render` 写入 Metal 纹理时相对 `CGImage` 上下翻转；shader 的 V 方向按未翻转处理 | 顶点 UV 的 V 翻转，屏幕顶部采样纹理底部行 |
| 大量 headroom 日志 | 每次屏幕参数变化都打印 | 移除调试日志 |
| JXL 解码器初始化失败 | `JxlDecoderSubscribeEvents` 只能订阅 informative 事件；把 `NEED_IMAGE_OUT_BUFFER` 混进订阅会导致返回错误 | 只订阅 `BASIC_INFO | FULL_IMAGE` |
| 77MP JXL 内存过高 | 全量 RGBA 半浮点缓冲约 617MB，再加复制和纹理容易触发内存压力 | 用 `Data(bytesNoCopy:)` 直接持有解码缓冲，避免复制；Core Image 在 GPU 上缩放到 8192 |
| JXL HDR 丢失 | `JxlDecoderSetPreferredColorProfile` 在无 CMS 时返回错误，像素仍是 PQ 编码却被当成线性 BT.2020 | 保留原始 PQ/HLG 编码，用 `CGColorSpace.itur_2100_PQ`/`HLG` 创建 CIImage，由 Core Image 转线性 |
| JXL 打开慢 | 在 Swift 输出回调里逐像素降采样，77MP 从约 0.5 秒拖到约 10 秒 | 去掉逐像素回调，全量解码后交给 Core Image/Metal 缩放 |
| 部署目标 15.0 与 Homebrew 依赖 27.x 不一致 | Homebrew libjxl/libultrahdr 的 `minos` 为 27.2/27.0 | vcpkg 自定义 triplet `arm64-osx-min15` 源码编译全部依赖，libultrahdr 单独按 15.0 编译；部署目标恢复 15.0 |
| 增量更新把已存在文件当成新文件 | FSEvents 回调没带路径（未加 `kFSEventStreamCreateFlagUseCFTypes`），且 `/tmp` 与 `/private/tmp` 两种写法混用 | 打开 `UseCFTypes` 解析路径；根目录用 `canonicalPathKey` 取真实路径，事件路径按前缀归一后再与列表项比对 |
| 递归模式子目录项显示成纯文件名 | `standardizedFileURL` 不展开 `/tmp`，和目录枚举返回的 `/private/tmp` 前缀对不上 | 相对路径直接比较真实路径，不再二次 standardize |
| 窗口每次启动都是 900×600 | 给 `contentViewController` 赋值时窗口会收缩到视图 fitting size（即 `minSize`），而 autosave 在此之前已经设置 | 先设置 `contentViewController`，再 `setContentSize`、`center`、`setFrameUsingName` 和 `setFrameAutosaveName` |
| 删空文件夹后残留上一张图像、提示文字看不见 | 增量路径只显示提示文本，没有清纹理；提示用的动态灰色在黑色背景上不可见 | 列表清空时先 `clear()`；图像区提示文字固定为浅色 |
| 点击目录后方向键不切图 | 点击后键盘焦点仍在目录树，`←`/`→` 被 `NSOutlineView` 用于折叠目录 | `ImageOutlineView.mouseDown` 检测行点击（排除展开三角）后把焦点交给胶片条 |
| 点击目录后焦点又被列表抢回 | AppKit 在 `mouseDown` 返回之后才设置第一响应者，同步交焦点会被覆盖 | 改为统一焦点模型：焦点始终在目录树，不再把焦点交给胶片条；点击缩略图后延后一帧交回树 |
| 目录树与胶片条焦点不一致 | 两套焦点导致 ↑/↓ 与 ←/→ 分属不同控件，交互不直觉 | 树统一接管四个方向键：←/→ 有图切图、无图折叠展开，↑/↓ 选目录，Return 展开折叠 |
| 胶片条连按方向键只在两张之间来回 | `selectItems(at:)` 是追加选中：选第二张后集合变成 `[1, 0]`，下次按键读到的仍是 0 | 选中前先 `collectionView.deselectAll(nil)`，保证单选 |
| 胶片条收起时 Auto Layout 冲突 | 高度为 0 时，内部 scrollView 的「顶部 28pt + 底部贴合」无法同时满足 | 顶部约束优先级降到 `defaultHigh`，收起时允许断开 |
| 信息面板折叠入口 | 只有菜单「隐藏信息面板」（连标题栏一起隐藏），没有胶片条那样的 chevron 折叠 | `MetadataPanelViewController` 加折叠箭头，折叠到 28pt 只留标题栏，隐藏内容与复制按钮；折叠状态持久化 |
| 内层分栏可拖动 / 可隐藏 | `NSSplitViewController` 的 `setPosition` 在 Auto Layout 下无效；裸 `NSSplitView` 的 `isHidden` 不会让另一块占满，恢复时比例错乱 | 自定义 `PaneDividerView` 拖动改高度约束，隐藏时把高度设为 0，高度与隐藏状态写 UserDefaults |
| 目录树失焦时选中行变黑 | source list 样式在失焦状态下把选中行画成黑底，文字不可见 | 改用 `.plain` 样式 + 自定义 `SidebarRowView`：聚焦用强调色、失焦用系统灰色，文字始终可读 |
| 进入网格 / 禅模式后胶片条不跟随当前图 | `selectItems(at:scrollPosition:)` 在手动管理 frame 的 collection view 上不滚动；隐藏 / 折叠时选中变化没有延迟处理 | 按布局属性手动横向滚动；隐藏 / 折叠时记下索引，恢复可见后再滚，进入网格时也主动 reveal |
| 禅模式左右键 / Return 失效 | 禅模式折叠目录栏后第一响应者链失效，方向键和 Return 没有响应者 | 本地 key monitor 在 zen 下接管方向键与 Return：网格移动选中，单张切图；Return 循环网格 / 单张 |
| 退出禅模式后网格不在当前图片位置 | 折叠 / 展开侧栏改变网格宽度和滚动范围，动画期间旧的滚动位置被重算 | 禅模式动画完成后按新布局把选中格滚回视野；网格用 pending reveal + `viewDidLayout` 兜底 |
| 胶片条选中项贴边，后续缩略图看不见 | 原来只按「最近边缘」滚动，选中项总停在可视区边缘；每步都居中又会让光标「黏」在中间 | 改为带死区的步进滚动：中段移动不滚，越过左右约 20% 缓冲带只滚一个缓冲步长，不再整屏跳中心；新增 `ThumbnailStripLayout` 纯函数测试 |
| 网格模式下方向键受目录树焦点影响 | 点击目录后焦点留在树，方向键会移动目录而不是网格，需要用户记住焦点位置 | `ViewCommandRouter` 在网格模式无条件接管方向键 / Return / Esc；目录树普通上下键只在单张模式保留（且改为 `⌥↑`/`⌥↓`），网格模式下改用鼠标或先按 `E` 回单张 |
| 网格左右键一次跳两张 | `ViewCommandRouter` 和网格 keyDown 各处理了一次方向键 | 路由只负责把焦点交给网格；方向键由网格 keyDown 处理一次 |
| 默认侧栏过宽 | 侧栏吸收了窗口多余空间，空状态副标题的单行宽度也参与 fitting width | 侧栏 `holdingPriority` 提高、内容 / 检查器降低；空状态限宽；侧栏范围 220–360、默认 220 |
| 单张模式上下键切目录与网格方向键混淆 | 目录树默认响应普通上下键 | 普通 ↑/↓ 禁用；`⌥↑`/`⌥↓` 作为显式键盘入口，目录仍可用鼠标或搜索框定位 |
| 触控板捏合缩放的中心不在光标处 | `InteractiveMTKView` 默认是 AppKit 的 y-up 坐标，而 `ImageRenderer.anchoredPan` 的锚点数学按 y-down 计算；竖向锚点被镜像，fit 模式的底部让位还放大了偏差。另外 `locationInWindow` 只保证对鼠标事件有效，magnify 是手势事件 | 在 `InteractiveMTKView.zoomAnchor` 的统一边界把视图点转成 y-down；magnify 使用 `NSEvent.mouseLocation` 转窗口坐标，确保围绕当前光标；新增 `InteractiveMTKViewTests` 锁住转换方向 |
| 切换 Gain map 自融合后画面不变 | 解码缓存 key 不包含融合开关，重新加载会命中旧缓存 | 切换后先清空解码缓存，再重新解码当前图 |
| 只有子目录的目录仍显示空胶片条 | 胶片条只按折叠状态控制，没有考虑当前目录没有直接图片 | `ContentContainerViewController.setFilmstripAvailable`：无直接图片时高度归零并隐藏整条 |
| 点击文件夹不更新预览 | `outlineViewSelectionDidChange` 对文件夹直接 return，注释写的是「选中文件夹时保持当前画面不变」 | 文件夹分支改为预览 `firstImageNode`（本目录优先，其次子目录）；同时记住选中的文件夹路径，重建树后还原的是文件夹行而不是被预览的图片 |
| 目录改名会丢选中并重新解码 | 改名被拆成「旧路径删除 + 新目录补扫」，选中项按 URL 找不到 | 扫描时记录目录的 `fileResourceIdentifier`，改名配对后按前缀迁移 URL/displayPath；选中项在 URL 失配时按文件 ID 找回 |
| 增益图自融合静默回退 | `GainMapFusion` 的 Core Image 内核源码被误改成 `clamp(g£ain.r, ...)`，内核编译失败后 `apply` 返回 nil，自融合一直悄悄走 ImageIO | 源码恢复为 `gain.r`；内核编译失败时打印日志，把「内核不可用」与「文件没有增益图」区分开 |
| Frameworks 里每个 dylib 存了三份 | post-build 用 `cp -f *.dylib` 复制会把 vendor 的符号链接解引用，`libjxl` / `libjxl.0.13` / `libjxl.0.13.0` 各存一份，包体 16MB | 复制后按「被引用的 soname」去重（dylib 的 `otool -L` 首条是自身的 install name，必须跳过），只留 10 个真实依赖，包体降到 6.0MB / zip 2.2MB |
| 删除副本后签名失效 | 该脚本排在 Xcode 的 CodeSign 之后，`_CodeSignature/CodeResources` 仍引用已删除的文件，`codesign --verify` 报 `file missing` | 脚本末尾对 dylib 与 app 重新 ad-hoc 签名并封包，`codesign --verify --deep --strict` 通过 |
| Release 版忽略命令行目录 | 打开目录的逻辑被 `#if DEBUG` 包住，打包后无法脚本化验收 | 放开到所有配置，并补 `application(_:open:)` 支持 `open -a` 与拖拽到 Dock |
| float 容器的 headroom 被压成 1 | EXR / Radiance / float TIFF 的 `contentHeadroom` 为 0，取 `max(0, 1.0)` 后 HUD 显示 1.0、渲染器也不做 tone mapping，4× 高光直接顶到 EDR 上限 | 新增 `HeadroomEstimator`：float 容器且 headroom ≤ 1 时用 `CIAreaMaximum` 统计峰值通道（转成线性 BT.2020 后取值），按文件路径缓存，上限 64 |
| 目录树点击后高亮有时不出现 | `selectionHighlightStyle = .none` 时 AppKit 不传播 emphasis（窗口 key）变化、也不保证失效选中行视图：启动/FolderWatcher 重建在窗口未激活时选中一行，行按失焦档（55% alpha，浅色下近不可见）绘制后不再更新；点击已选中行也完全不重绘 | `SidebarRowView` 绘制时直接读 `window.isKeyWindow`（不信任行视图自带的 `isEmphasized` 旧值）；失焦用中性灰 `Theme.selectionFillInactive`、聚焦用全强度 `selectionFill`；窗口 `didBecomeKey`/`didResignKey` 通知异步一拍 `enumerateAvailableRowViews` 失效可见行；`outlineViewSelectionDidChange` 也显式失效可见行；外观切换时行自行 `needsDisplay`。顺带修正浅色模式选中行文字对比度（浅蓝底保留深字，不再误用 emphasized 白字） |
| 胶片条悬浮胶囊挡住竖图底部 | 预览画布铺满整个右侧区域，fit 模式按整窗构图，悬浮胶片条（112pt + 底部 16pt）正好盖住竖图的底边 | `ImageRenderer` 新增 `bottomInset`：fit 模式把图像完整放进「去掉胶片条后的可见区域」并在其中居中（`fitMapping` 纯函数，NDC 上移半个 inset；inset 为 0 时与旧整窗公式逐项一致）；fill / 1:1 / 缩放平移保持整窗构图；胶片条隐藏、折叠或当前目录无图时 inset 自动归零。`fitMapping` 数值与离线渲染几何（真实 shader 读回像素）均有单元测试 |
| 调试脚本污染用户真实偏好 | `--ui-script` 的 zoom:/bg:/thumb:/hidestrip/appearance:/togglemeta 步骤复用会持久化的用户设置路径，而调试二进制与正式版同 bundle ID、共享 defaults——一次验收运行把用户默认缩放模式写成了填充、胶片条写成隐藏 | 调试路径全部改走非持久化变体：`MainViewController.setZoomMode/setBackground/setThumbnailSize/toggleMetadata` 加 `persist: Bool = true` 参数，`--ui-script` 与 `--hide-meta`/`--hide-strip` 分支统一传 `persist: false`；`debugSetHistogramMode` 直接应用模式不写偏好；zen 模式本来就传 persist: false 不变。实测跑完整污染脚本后 defaults 逐键比对无变化 |
| fill（填充）模式宽高比失真 | 基础映射（scale 1,1）本身是把图像拉伸到整窗，fill 的修正系数被放错轴（单轴 >1、另一轴=1 的组合比例恰好相反），fill 实际是拉伸变形——竖图横向被压扁、横图纵向压扁 | `ImageRenderer.fillMapping` 重写为等比 cover：`sx/sy = ai/va` 且两轴都 ≥ 1（图更宽时宽度溢出裁切、高度正好铺满；图更窄反之）。`ImageRendererFillMappingTests` 锁死比例不变性 + cover 性质，`testFillRendersUniformCover` 用四象限纹理离线渲染读回像素验证（旧公式下象限位置完全不同，必然失败） |

### 15.4 当前限制

- **预览构图**：fit 模式把图像完整放进胶片条上方的可见区域（底部安全边随胶片条隐藏/折叠/无图自动归零）；fill 与 1:1 仍按整窗构图——裁切与自由平移语义下，图像内容经过胶片条下方属预期行为。
- **格式覆盖**：JXL、RAW（`CIRAWFilter`）、Ultra HDR JPEG、EXR、Radiance、JPEG 2000 已接入；DPX/Cineon、PFM、DICOM、FITS 等仍未接入。Ultra HDR 的 HEIF/AVIF 容器仍走 ImageIO。
- **界面（第 2 期）**：「上次那张」只在本次运行内记忆，退出后丢失；树徽标只显示本目录张数，含子目录总数仅用于胶片条空状态；只有子目录的目录胶片条为空；键盘焦点仍需点击切换（目录树 ↔ 胶片条），统一焦点模型在第 4 期。
- **EXIF**：只有 ImageIO 路径（JPEG/HEIC/TIFF/WebP/AVIF 等）能取到 EXIF；JXL、RAW、Ultra HDR 走各自解码器，目前不解析拍摄参数。快门时间按 `1/N s` 取整，低于 1 秒的长曝光按小数显示。
- **界面（第 1 期）**：胶片条折叠状态尚未持久化（高度与隐藏状态已在第 4 期持久化）。
- **界面**：侧边栏支持展开/折叠与选中跟随，但还没有拖放、右键菜单、多选，展开状态也只保存在本次运行内（未写入磁盘）；工具栏已统一且无居中标题——左侧「目录栏开关 | 打开簇 [📁|🕐▾]」，右侧「状态(张数·缩放%) / 缩放簇 [适应|1:1|填充|−|+] / 胶片条 / HUD(柱状图图标) / 信息面板」；两个簇都是单胶囊分段控件——**macOS 26 Liquid Glass 工具栏相邻项与 NSToolbarItemGroup 子项都各自渲染成独立圆胶囊，真分组只能用分段控件**（打开簇段 1 用 `setShowsMenuIndicator + setMenu` 挂最近菜单；缩放簇 −/+ 为动作段，点击后恢复当前模式段高亮）。刷新不在工具栏——自动刷新（FSEvents 增量）是主路径，兜底走「文件 → 刷新 ⌘R」。
- **大图代理**：目前只对 JXL 生效（ImageIO 容器仍全尺寸解码，后续可用缩略图接口做同样的事）；代理按长边 8192 一次性决定，**不随窗口/缩放变化**；格点采样在高频细节上会有锯齿，放大到 100% 时可在「设置 → 大图解码」切回全尺寸（会清缓存并重新解码）。
- **显示验证**：tone mapping 的数值行为已用离线 Metal 渲染覆盖；SDR/HDR 实机、EDR 开关与换屏行为仍需人工按 5.5 的清单验证，因为 `NSScreen` 的 headroom 无法在测试进程里伪造。
- **动画**：ImageIO 容器（HEICS、动画 AVIF/WebP、GIF、APNG、多页 TIFF）与 JXL 动画都支持，默认打开即循环播放；HEIC/AVIF/WebP 的动画素材无法用系统 API 生成，测试用 GIF/APNG/HEICS 覆盖同一解码路径。JXL 动画帧全部驻留内存（上限 1GB，超出截断），ImageIO 容器则按需解码。每帧都会重建 `rgba16Float` 纹理，4K 动画的每帧上传开销尚未优化。
- **JXL**：动画/多帧未做；缩略图由系统 Quick Look 异步生成，失败时回退占位图。77MP 全量解码约 1.2 秒（4 worker 线程），单张峰值缓冲约 617MB；预取 2 路并发加用户解码时最多 3 份缓冲，约 1.8GB。纹理最长边 8192，覆盖 6K 显示。解码输入按 1MB 分块喂给 libjxl，配合 `JxlDecoderReleaseInput` 才能在解码途中响应取消。
- **RAW**：content headroom 暂按 4.0 估计，尚未按实际高光统计；`CIRAWFilter` 的解码质量/速度依赖系统版本。
- **增益图**：JPEG Ultra HDR 用 libultrahdr；HEIC/AVIF 的 ISO 21496-1 增益图已自融合（ImageIO 读元数据 + Core Image 取增益图），并有系统生成的 golden 覆盖；拿不到增益图或元数据不完整时仍回退 ImageIO 的 HDR 解码。
- **依赖分发**：libjxl / libultrahdr 已用源码编到 `minos 15.0` 并嵌入 `Contents/Frameworks`，App 只引用 `@rpath`，不依赖 `/opt/homebrew`。当前只编了 arm64，Release 以 ad-hoc 签名分发、未公证；Intel 用户需要先做 universal（Rosetta 不能反向翻译）。`scripts/package-release.sh` 负责构建、架构/签名校验与许可收集。
- **浏览体验**：目录改名依赖 FSEvents 同时给出旧、新两条事件，且该目录在本次扫描时被记录过；跨卷移动会换文件 ID，退化成「删除 + 子树补扫」。缩略图磁盘缓存只支持全量清理，没有按文件夹清理的入口。
- **浏览性能**：内存缓存总预算可配，默认「自动」= 物理内存的 1/4（限制 2–8GB），也可固定 2/4/8/16GB；约 1/4 给 `NSCache`、其余给大图 LRU。每张按 `宽×高×8` 估算，不是硬性内存上限；77MP JXL 每张约 589MB，自动 8GB 时最多约 12 张。预算调大后 RSS 会相应升高，16GB 物理内存的机器不建议选 16GB。预取窗口为前进 3 张 + 后退 1 张，最多 2 路并发；按 0.3 秒/张连续切换时仍可能短暂落后，由 Quick Look 预览兜底。JXL 无 alpha 时本想降到 3 通道省内存，但 Core Image 没有 3×half 的 `CIFormat`（`kCIFormatRGBXh` 仍是 4 通道），该优化未做。
- **沙盒**：不启用 App Sandbox。发布形态是 GitHub 直发、不进 MAS，沙盒只会带来 bookmark 授权链路；根目录访问已收成单一入口，将来上架再补。
- **Metal Toolchain**：当前命令行 `xcrun metal` 仍报缺失，shader 使用 `device.makeLibrary(source:)` 运行时编译；工程不依赖 `.metal` 编译阶段。
- **扫描**：首次打开和手动刷新仍是一次性全量扫描；`ScanTask` 已支持取消，暂未做进度 UI。
- **测试**：已有 `GainMapFusionTests`（元数据、融合数学、内核 golden 值）与 `DecodePipelineTests`（25 个用例，覆盖 PNG/JPEG/HEIC/AVIF 增益图/float TIFF/JXL/Ultra HDR/EXR/Radiance/JP2 与纹理回读）。仍未覆盖：DPX/PFM（格式尚未接入）、动画与多帧、以及 4K/8K 大图的内存峰值。
- **float TIFF**：ImageIO 能解出 32 位浮点与正确像素，但返回的 `CGImage` 不带色彩空间（`properties` 里仍有 `ProfileName = sRGB IEC61966-2.1 Linear`）。当前 Core Image 按「无标记」直通，数值上等价于线性，但属于依赖系统默认行为；要严格色彩管理需要按 `ProfileName` 自行附加 profile。


### 15.5 下一步

> 发布形态定为 GitHub 直发（源码 + 预编译包），不进入 Mac App Store，所以沙盒不在关键路径上；最终目标是 universal + Developer ID 公证（见 12.6）。完整 P0 / P1 / P2 改进路线图见 15.8。

1. ~~补解码管线集成测试~~ **已完成**：`DecodePipelineTests` 用运行时生成的 32×32 / 64×64 素材做 golden，覆盖 JXL、HEIC、JPEG、float TIFF、Ultra HDR、EXR、Radiance、JP2 与纹理路径，校验线性 BT.2020 数值、headroom、方向与色彩空间；RAW 走 `HDRVIEWER_TEST_SAMPLES` 的真实素材回归。
2. ~~用 ImageIO 接入 EXR、Radiance HDR 和 JPEG 2000~~ **已完成**：三者都走 ImageIO，扩展名由 UTI 自动进白名单；实测 EXR 为 32-bit float + 线性、Radiance 为 16-bit half float + 线性、JP2 为 8-bit sRGB，`contentHeadroom` 恒为 0，已由 `HeadroomEstimator` 按峰值补齐。测试素材由 ImageIO 写 EXR/JP2、手写 Radiance。
3. ~~补 README 与 arm64 Release 打包~~ **已完成**：`README.md` 写清安装与 Gatekeeper 放行、命令行/Finder 打开、格式矩阵、构建/测试/打包；`scripts/package-release.sh` 一条命令产出 `dist/HDRViewer-<版本>-macos15-arm64.zip`（6.0MB app / 2.2MB zip），内含 `Licenses/` 与 `THIRD_PARTY_NOTICES.md`。
4. ~~补 HEIF/AVIF 增益图的端到端 golden~~ **已完成**：用 ImageIO 的 `kCGImageDestinationEncodeToISOGainmap` 现场生成 HEIC/AVIF（float 图 + `CGImageCreateCopyWithContentHeadroom` 标记 headroom），覆盖元数据解析、增益图取像素与 GPU 融合，并与 ImageIO 的 HDR 解码逐带对照；不引入第三方样本，也不需要 libheif。
5. ~~支持多帧/动画（JXL、HEIC、AVIF、WebP 与多页图像）~~ **已完成**：ImageIO 容器逐帧按需解码 + JXL 动画顺序解码；播放条支持播放/暂停、拖动、逐帧（空格 / `,` / `.`）；`FrameCache` 按字节预算 LRU 并预取下一帧。
6. ~~建立 HDR 显示验证矩阵~~ **已完成**：`ToneMapPipeline` 抽出后，9 个离线渲染用例覆盖内容/显示 headroom 组合、保色相与单调性；实机项整理成 5.5 的人工清单。
7. ~~大图内存专项~~ **已完成**：`JxlDecoderSetImageOutCallback` 可以完全跳过全尺寸输出缓冲，按整数倍格点降采样后单张峰值从 701MB 降到 270MB，三张驻留从 2697MB 降到 1151MB；未采用「代理 + 空闲全解码」的两段式方案。
8. **universal 二进制（计划）**：`scripts/build-deps.sh` 增加 `x86_64-osx-min15` triplet，对 libjxl / brotli / highway / lcms / libjpeg-turbo / libultrahdr 逐个 `lipo -create`，工程加 `ARCHS = arm64 x86_64`；详见 12.6.3 / 12.6.4。
9. **签名与公证（计划）**：Developer ID 证书 + hardened runtime（所有内嵌 dylib 用同一身份重签并带 `--options runtime`）+ `notarytool submit --wait` + `stapler staple`；详见 12.6.5–12.6.8。
10. ~~确定并补上仓库的 LICENSE~~ **已完成**：采用 Apache-2.0，补 `LICENSE` 全文与 `NOTICE` 署名，README、打包脚本、12.5 节同步；剩余可选事项是给 README 加截图或 demo。
11. ~~界面第 2 期：树只留文件夹，胶片条接入缩略图与逐目录记忆~~ **已完成**：树只保留目录（含根节点），胶片条显示当前目录的直接图片，`FolderMemory` 按 URL → fileID → 原索引兜底恢复上次查看的图片。
12. ~~界面第 3 期：EXIF 解析与复制~~ **已完成**：`ExifSummary` 从 ImageIO 属性提取拍摄参数，追加「拍摄」分组；面板支持一键复制全部与逐行右键复制。
13. ~~界面第 4 期（焦点与布局部分）~~ **已完成**：统一焦点到目录树，←/→ 有图切图、无图折叠，Return 展开；两条内部边界可拖动，信息面板与胶片条可从「浏览」菜单隐藏，高度与隐藏状态持久化。播放条并入胶片条仍待做。
14. ~~工具栏快捷控制与缩放快捷键~~ **已完成**：工具栏新增「缩放适配」分段控件（适应 / 1:1 / 填充，菜单 / 快捷键切换时经 `onZoomModeChange` 回调同步选中段）与胶片条开关按钮（图标随显示状态切换，目录无图时禁用，状态经 `onLayoutChange` 回调同步）；「查看 → 缩放适配」三项加 ⌘1 / ⌘2 / ⌘3（按菜单顺序对应适应 / 1:1 / 填充）。
15. ~~自由缩放交互补全~~ **已完成**：「放大 ⌘+」「缩小 ⌘−」菜单项（每步 ×1.25，以视图中心为锚点）；滚轮/捏合缩放以指针为锚点（`anchoredPan` 数学：中心平移 d·(1−f)，d = 锚点 − 图像中心，fit 模式计入底部让位）；状态栏显示相对 1:1 的缩放百分比（renderer draw 时经 `onZoomPercentChange` 回调）；图像区双击在适应 ↔ 1:1 间切换（已放大时先回到当前模式锚点）。拉伸（非等比）模式经评估不做——破坏几何形状，专业查看器均无此模式。
15. PFM / DPX：PFM 解析成本低（`PF\n` + 行序标记 + 32-bit float），自研即可直达线性管线；DPX/Cineon 是 10-bit log，需要 OpenImageIO 或自建 log→linear，放在专业格式可选后端里做。

### 15.6 复现构建

```bash
brew install cmake ninja pkg-config
cd hdviewer_mac
./scripts/build-deps.sh
xcodegen generate
xcodebuild -project HDRViewer.xcodeproj -scheme HDRViewer \
  -configuration Debug -derivedDataPath build build CODE_SIGNING_ALLOWED=NO
xcodebuild test -project HDRViewer.xcodeproj -scheme HDRViewer \
  -configuration Debug -derivedDataPath build
open build/Build/Products/Debug/HDRViewer.app
```

`scripts/build-deps.sh` 使用 vcpkg triplet `arm64-osx-min15`，输出到 `vendor/`（已被 `.gitignore` 忽略）。构建时 Xcode 会把 vendor dylib 拷进 `Contents/Frameworks`，并用 `@rpath` 加载。

测试 bundle 同样会链接 libjxl / libultrahdr，其 post-build 脚本把 dylib 拷进 `HDRViewerTests.xctest/Contents/Frameworks`，并按 `@loader_path/../Frameworks` 查找。真实 RAW 素材不在仓库里，按需通过环境变量指定样本目录：

```bash
HDRVIEWER_TEST_SAMPLES=~/Pictures/2025/04 xcrun xctest \
  build/Build/Products/Debug/HDRViewerTests.xctest
```

发布包：

```bash
./scripts/package-release.sh                 # 输出 dist/HDRViewer-<版本>-macos15-arm64.zip
VERSION=0.2 ./scripts/package-release.sh     # 覆盖版本号
```

脚本会构建 Release、逐个校验 Mach-O 的 arm64 切片、`codesign --verify --deep --strict`、
把 vendor 里的第三方许可收进 `Licenses/`，最后用 `ditto -c -k` 压缩（zip 根目录直接是
`HDRViewer.app`、`Licenses/`、`THIRD_PARTY_NOTICES.md`），并打印体积与 SHA256。


### 15.7 版本管理

- 已在 `hdviewer_mac` 初始化 git 仓库，默认分支 `main`。
- `.gitignore` 忽略 `build/`、`DerivedData/`、`xcuserdata/`、`.DS_Store`、`*.xcresult`、`*.log`、`vendor/`。
- 首次提交已完成；后续按功能增量提交。
- 「关于 HDR Viewer」显示版本号、构建 Commit、UTC 构建时间和当前 `Bundle.main.bundleURL.path`；`project.yml` 的 post-build 脚本在签名前把 `BuildCommit` / `BuildTime` 写入最终 App 的 Info.plist，工作区有未提交修改时 Commit 带 `-dirty`。这样可以直接区分 Finder「打开方式」实际启动的是哪个构建副本。

### 15.8 改进路线图（P0 / P1 / P2）

这不是承诺清单，而是按“用户价值 / 风险 / 投入”排序的改进池。P0 优先做；P1 取决于产品方向；P2 是持续重构，不阻塞功能。

| 级别 | 方向 | 当前缺口 | 参考 |
|---|---|---|---|
| P0 | 分发体验 | ad-hoc、仅 arm64、首次打开被 Gatekeeper 拦 | 12.6 |
| P0 | 大图内存与首帧 | ImageIO 容器全尺寸解码；缺少内存压力策略和 8K 基准 | 9.2、15.4 |
| P0 | CI 与性能/UI 回归 | 有测试/baseline，但无 CI、性能门槛和自动 UI 截图 | 11、15.4 |
| P1 | HDR 参考能力 | display-relative EDR；没有参考白/绝对 nits 模式 | 4.6、5.1 |
| P1 | 浏览功能 | 无对比/幻灯片/历史/书签；网格明确只做单选 | 3.2、3.3 |
| P1 | 错误与可发现性 | 错误提示偏少；快捷键无速查；可访问性未系统补齐 | 10、3.3 |
| P2 | Swift 6 并发 | 大量 GCD + token + dispatchPrecondition | 9.1 |
| P2 | 控制器拆分 | `MainViewController` 约 1078 行，`ImageViewController`/`BrowserViewController` 各约 640 行 | 9 |
| P2 | 格式细节 | gain map 单通道、RAW headroom 4.0、float TIFF 无 profile、JXL 动画 1GB 预算 | 4.5、6.8、15.4 |

#### 15.8.1 P0：最影响实际使用

**1. 分发体验**

- 现状：`project.yml` 仍是 ad-hoc、Hardened Runtime 关闭；`package-release.sh` 只构建/校验 arm64。
- 下一步：按 12.6 完成 universal 依赖、universal App、Developer ID 签名、公证与 staple。
- 验收：干净 macOS 15 上首次双击无 Gatekeeper 警告；Apple Silicon 和 Intel 都能运行。

**2. 大图内存与首帧延迟**

- 现状：JXL 已有 8192 长边代理和格点采样；ImageIO 的 JPEG/HEIC/AVIF/WebP 仍全尺寸解码，48MP/8K 图容易瞬时占用大量内存。
- 下一步：
  - 给 ImageIO 路径加 `CGImageSourceCreateThumbnailAtIndex` / subsampling 预览，先出低分辨率画面；
  - 放大到 100% 或用户请求时再读全尺寸，保留可取消 token；
  - 给解码缓存、RAW/JXL 峰值加内存压力策略；
  - 建立 48MP/8K 图的首帧时间、峰值 RSS、连续翻图基准。
- 验收：8K 图首帧不阻塞主线程，预览内存显著低于全尺寸解码；100% 时仍能按需取全尺寸。

**3. CI 与性能/UI 回归**

- 现状：本地有 137 个测试和 24 个 baseline fixtures，但没有 CI、内存/CPU 性能门槛，也没有自动 UI 截图回归。
- 下一步：
  - GitHub Actions 跑 macOS 15/26 矩阵：测试、Release、TSan/ASan、baseline 解码；
  - 截图回归覆盖工具栏溢出、网格、侧栏宽度、胶片条死区等关键布局；
  - 性能基准记录 8K/48MP 解码、缩略图吞吐、网格滚动；
  - baseline 现约 29MB，其中 DNG 24MB；长期公开仓库考虑 Git LFS 或更小的 RAW 样本。
- 验收：PR 可自动发现回归；性能指标有基线而不是靠人工感觉。

#### 15.8.2 P1：产品体验上的明显空白

**1. HDR 参考级能力**

- 现状：当前是 display-relative EDR，保留 headroom 比例，不追求绝对 nits/参考白。
- 下一步：
  - 增加“参考模式”：显示当前 nits、参考白、`maximumReferenceExtendedDynamicRangeColorComponentValue`；
  - 提供 BT.2390 或其他可选择的 tone mapping（保留当前 shoulder 作为默认/简单模式）；
  - 在 HUD/inspector 中标明当前是“显示适配”还是“参考映射”。
- 定位：适合专业用户和 HDR 对比；普通浏览不强制开启。

**2. 浏览功能**

- 对比模式：A/B、同场景不同格式（正好可用 baseline fixtures）、before/after tone mapping。
- 幻灯片播放、前进/后退历史、目录书签。
- 网格目前明确不做多选、排序、过滤、递归；如果产品方向变化，这些是最自然的扩展。
- HDR 视频是另一个产品方向，不建议顺手塞进图片浏览器。

**3. 错误与可发现性**

- 明确区分“文件损坏”“格式不支持”“解码器失败”“无权限”，给用户可执行的下一步。
- 增加快捷键速查面板（`⌥↑/⌥↓`、`⌥Return`、`F`、`G/E` 等）。
- 补 VoiceOver/可访问性标签、减少动画、高对比度支持。

#### 15.8.3 P2：工程结构

**1. Swift 6 并发**

- 现状：GCD + token + `dispatchPrecondition` 已经能工作，`SWIFT_STRICT_CONCURRENCY` 仍是 `minimal`。
- 下一步：逐步引入 `@MainActor`、actor 和 `Task` 取消；先把 UI 状态、解码回调、缓存边界标注清楚，再提高严格并发级别。
- 目标不是“全部改成 async/await”，而是让线程契约可被编译器检查。

**2. 继续拆控制器**

- 当前 `MainViewController` 约 1078 行，`ImageViewController` 约 639 行，`BrowserViewController` 约 645 行。
- 可拆：工具栏状态、筛选/搜索、加载/错误展示、元数据同步、目录树选择逻辑。
- 原则：保持行为不变、每步有测试；不要为了行数做一次性大重写。

**3. 格式细节**

- gain map 自融合目前以单通道 `.r` 为主，多通道元数据可完善。
- RAW headroom 固定 4.0，可用实际高光统计替代。
- float TIFF 缺色彩空间的问题仍存在（按 `ProfileName` 附加 profile）。
- JXL 动画最多常驻 1GB 帧，可考虑流式/窗口化帧缓存；4K 动画每帧纹理上传也还可优化。
- 详见 4.5、6.8、15.4；这些是“在需要时补”的专业格式/性能项，不是阻塞主线的 bug。

#### 15.8.4 排序建议

1. 先完成 P0 的分发 + 大图内存 + CI，避免在不可发布的构建上继续堆功能。
2. 再根据用户方向选 P1：专业用户优先参考 HDR；普通用户优先对比/幻灯片/错误提示。
3. P2 与 P1 并行小步做，不做大爆炸重构。

> 基线状态：当前测试 137 个（1 个真实 RAW 跳过），fixtures 24 个（约 29MB）；所有 P0/P1/P2 项在实现后都应先进入本路线图和 baseline/CI 验收，再标记完成。

---

## 附录 A：API 速查

| API | 说明 |
|---|---|
| `kCGImageSourceDecodeRequest` | 解码请求 key |
| `kCGImageSourceDecodeToHDR` | 请求 HDR 解码（macOS 15+） |
| `kCGImageSourceDecodeRequestOptions` | 解码选项 |
| `kCGComputeHDRStats` | 计算 content headroom / 平均亮度 |
| `CGImageGetContentHeadroom` | 读取内容 headroom |
| `kCGImageAuxiliaryDataTypeISOGainMap` | ISO 21496-1 gain map |
| `kCGImageAuxiliaryDataTypeHDRGainMap` | Apple 旧版 gain map |
| `CGImageSourceCopyAuxiliaryDataInfoAtIndex` | 读取 auxiliary data |
| `CGColorSpace.extendedLinearITUR_2020` | 线性 BT.2020 扩展范围 |
| `CGColorSpace.itur_2100_PQ` | PQ 编码 BT.2020 |
| `CGColorSpace.itur_2100_HLG` | HLG 编码 BT.2020 |
| `CAMetalLayer.wantsExtendedDynamicRangeContent` | 开启 EDR |
| `CAMetalLayer.colorspace` | 声明 drawable 的色彩空间 |
| `NSScreen.maximumExtendedDynamicRangeColorComponentValue` | 当前 EDR headroom |
| `CGDisplayCopyColorSpace` | 显示器色彩空间 |
| `CIRAWFilter` | 系统 RAW 解码 |
| `CIRAWFilter.extendedDynamicRangeAmount` | RAW HDR 提亮 |
| `CIToneMapHeadroom` | Core Image 的 headroom tone mapping（可选） |

---

## 附录 B：线性 RGB 转换矩阵

以下矩阵均为 D65 白点、线性 RGB、行向量左乘列向量：

$$
\begin{bmatrix} R' \\ G' \\ B' \end{bmatrix}
=
M
\begin{bmatrix} R \\ G \\ B \end{bmatrix}
$$

### BT.2020 → Display P3

$$
M =
\begin{bmatrix}
0.8224621 & 0.1775380 & 0.0000000 \\
0.0331941 & 0.9668058 & 0.0000000 \\
0.0170827 & 0.0723974 & 0.9105199
\end{bmatrix}
$$

### Display P3 → BT.2020

$$
M =
\begin{bmatrix}
1.2249401 & -0.2249404 & 0.0000000 \\
-0.0420569 & 1.0420571 & 0.0000000 \\
-0.0196376 & -0.0786361 & 1.0982735
\end{bmatrix}
$$

### sRGB → BT.2020

$$
M =
\begin{bmatrix}
0.6274040 & 0.3292820 & 0.0433136 \\
0.0690970 & 0.9195400 & 0.0113612 \\
0.0163916 & 0.0880132 & 0.8955950
\end{bmatrix}
$$

### BT.2020 → sRGB

$$
M =
\begin{bmatrix}
1.6604910 & -0.5876411 & -0.0728499 \\
-0.1245505 & 1.1328999 & -0.0083494 \\
-0.0181508 & -0.1005789 & 1.1187297
\end{bmatrix}
$$

使用注意：

- 只对线性 RGB 使用。
- 只适用于 D65 白点。
- 有 ICC/LUT 时优先 ColorSync。
- 矩阵结果可能略小于 0 或大于 1，这是正常的扩展范围，不要提前 clamp。

---

## 附录 C：参考资料

- Apple: Using color spaces to display HDR content
  https://developer.apple.com/documentation/metal/using-color-spaces-to-display-hdr-content
- Apple: Using system tone mapping on video content
  https://developer.apple.com/documentation/metal/using-system-tone-mapping-on-video-content
- Apple: Adopting advancements in HDR image rendering
  https://developer.apple.com/documentation/coregraphics/adopting-advancements-in-hdr-image-rendering
- WWDC21: Explore HDR rendering with EDR
  https://developer.apple.com/videos/play/wwdc2021/10161/
- WWDC22: Display EDR content with Core Image, Metal, and SwiftUI
  https://developer.apple.com/videos/play/wwdc2022/10114/
- WWDC23: Support HDR images in your app
  https://developer.apple.com/videos/play/wwdc2023/10181/
- WWDC24: Use HDR for dynamic image experiences in your app
  https://developer.apple.com/videos/play/wwdc2024/10177/
- ISO 21496-1:2025, Gain map metadata for image conversion
  https://www.iso.org/standard/86775.html
- Android: Ultra HDR Image Format v1.1
  https://developer.android.google.cn/media/platform/hdr-image-format
- libavif
  https://github.com/AOMediaCodec/libavif
- libheif
  https://github.com/strukturag/libheif
- libjxl
  https://github.com/libjxl/libjxl
- libultrahdr
  https://github.com/google/libultrahdr
- LibRaw
  https://github.com/LibRaw/LibRaw
- ITU-R BT.2100
  https://www.itu.int/rec/R-REC-BT.2100
- ITU-R BT.2390
  https://www.itu.int/rec/R-REC-BT.2390
- ITU-R BT.2408
  https://www.itu.int/rec/R-REC-BT.2408

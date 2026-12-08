# 文档导航

| 文档 | 角色 | 读者 |
|---|---|---|
| [README.md](README.md) | 安装、功能、快捷键、格式支持、构建与发布入口 | 用户 / 首次构建者 |
| [HDR_VIEWER_DESIGN.md](HDR_VIEWER_DESIGN.md) | 架构、色彩管线、渲染、解码、缓存、实现状态与路线图 | 维护者 / 评审者 |
| [SDR_TO_HDR_PLAN.md](SDR_TO_HDR_PLAN.md) | SDR→HDR（GMNet）的当前方案、已交付范围、运行时约束与待办 | 功能维护者 |
| [SDR_TO_HDR_SPIKE.md](SDR_TO_HDR_SPIKE.md) | 2026-12-01 的模型转换/性能实验记录，属于历史归档 | 模型/性能调查 |
| [HDR_IMAGE_TUTORIAL.md](HDR_IMAGE_TUTORIAL.md) | 从码值、色域、传递函数到 EDR 和 tone mapping 的教学材料 | 想理解原理的读者 |
| [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) | 第三方依赖、模型和许可清单 | 发布/合规 |

## 当前状态（2026-12-08）

- 浏览：单张 EDR 预览、网格、递归目录树、FSEvents 增量、胶片条、动画播放、HUD、直方图、EXIF 元数据。
- 编辑：曝光/对比度/高光/阴影/白点/黑点；参数按图片身份持久化；HDR/SDR 导出；「移到废纸篓」菜单项与 ⌘⌫ 快捷键。
- 目录记忆：每个目录最后查看的图片跨会话保存，文件改名按文件 ID 跟随。
- 网格：平铺/年/月分组、分组折叠、文件名/拍摄/创建/修改日期/大小排序、正反序、捏合缩放、文件名筛选和 `Cmd+F`、多选与批量移到废纸篓；分组日期持久化缓存，最近目录扫描和分组结果在同会话内复用；同目录刷新保留筛选词。
- Finder：内置 Finder Sync 扩展，启用后可在文件夹/Finder 空白处右键用 HDRViewer for Mac 打开；扩展启动同一 App 包内的宿主后通过分布式通知送路径；也支持把文件夹或图片拖到主窗口。
- SDR→HDR：Core ML GMNet + gain map + 11 档强度；原生 HDR 图自动隐藏该控件；邻图预取；内存缓存，不跨启动持久化。
- 缓存与稳定性：已解码图像、缩略图、预览、gain map 与动画帧共享「内存缓存上限」预算，按比例分配；系统内存压力下裁剪非当前图缓存；解码失败可直接重试；缩略图固定 2x 生成并有磁盘缓存；目录扫描结果按根目录持久化索引（后台读取、增量写回、可手动清理）；调整参数持久化到 Application Support。
- 工程：GitHub Actions 跑 macOS 15 Debug 测试和 Release 构建；192 个测试。

## 维护约定

- **README** 只写用户可见行为、操作方式、构建发布和已知限制，不展开算法推导。
- **HDR_VIEWER_DESIGN** 是实现事实与设计取舍的权威来源；路线图只放未完成项，已完成项放入“实现状态”。
- **SDR_TO_HDR_PLAN** 只维护 SDR 功能的当前结论和待办；模型实验数据留在 spike，不重复粘贴。
- **SDR_TO_HDR_SPIKE** 视为带日期的实验档案；新结论先写入 plan，再决定是否更新 spike 的归档说明。
- **HDR_IMAGE_TUTORIAL** 不追求与 UI 版本同步，只保证原理与术语一致。
- 文档中的测试数量、默认值和“已/未完成”状态以当前源码和最近一次本地测试为准。

## 代码入口

| 主题 | 入口 |
|---|---|
| App 生命周期 / 菜单 | `HDRViewer/App/` |
| 主窗口与浏览器 | `HDRViewer/UI/MainViewController.swift`、`BrowserViewController.swift` |
| 单张渲染 | `HDRViewer/UI/ImageViewController.swift`、`Rendering/` |
| 网格 / 胶片条 | `HDRViewer/UI/GridViewController.swift`、`ThumbnailBrowserViewController.swift` |
| 解码与缓存 | `HDRViewer/Services/DecodePipeline.swift`、`ImageLoader.swift`、`DecodedImageCache.swift` |
| 调整与保存 | `HDRViewer/Model/ImageAdjustments.swift`、`Services/AdjustmentStore.swift`、`Services/ImageExportService.swift` |
| SDR→HDR | `HDRViewer/Services/SDRToHDRInference.swift`、`SDRToHDRController.swift` |
| 模型转换 | `scripts/gmnet_export.py`、`HDRViewer/Resources/GMNet.mlpackage` |

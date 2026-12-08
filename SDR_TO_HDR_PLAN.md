# SDR → HDR（GMNet）方案

> 状态：**已接入查看、基础调整和保存**（2026-12-01）。
> 当前运行时：Core ML float32；长边 ≤2048 用 1024×1024、其余 2048×2048；强度 11 档；gain map 只做内存缓存。
> 本文只维护 SDR 功能的当前方案；模型转换数据和逐项性能对比见 [SDR_TO_HDR_SPIKE.md](SDR_TO_HDR_SPIKE.md)（历史归档），渲染和格式设计见 [HDR_VIEWER_DESIGN.md](HDR_VIEWER_DESIGN.md)。

## 0. 当前状态

### 已交付

- 对 SDR 单帧静态图运行 GMNet，生成半分辨率单通道 gain map。
- inspector 全局「SDR→HDR」开关：默认关闭，跨启动保持。
- strength 11 档（0–100%，10% 一档，默认 50%）；slider 只更新 shader uniform、headroom 和直方图，不重新推理。
- gain map 在 Metal 中按 `2^(gain · Qmax · strength)` 与线性 SDR 相乘；strength=0 严格回到 SDR。
- 全局开关开启后，已解码/预取的邻图在低优先级队列后台生成 gain map；只写缓存，不切换画面。
- gain map 缓存 32 张，容量为内存总预算的 8%（256MB–1GB）；关闭开关不清缓存，严重内存压力或手动「清理 SDR→HDR 缓存」时释放。
- HUD 调试区显示当前推理耗时、缓存命中、强度与状态。
- 保存：HDR PNG（16-bit BT.2020 PQ）、SDR PNG、SDR JPEG；导出包含当前 gain map、strength 与六项调整。

### 未交付 / 明确不做

- 不写 ISO 21496-1 gain map 容器（AVIF / Ultra HDR 导出）。
- 不对 HDR/RAW/动画启用 GMNet；不自动按屏幕 headroom 选强度。
- 不做 tile 推理或动态形状模型；两档输入都是固定形状的独立模型。
- gain map 不做跨启动持久化；重启后重新推理。

### 代码入口

| 文件 | 职责 |
|---|---|
| `HDRViewer/Services/SDRToHDRInference.swift` | Core ML 预处理、按长边选择 1024/2048 档、pad/crop、推理、gain map 输出 |
| `HDRViewer/Services/SDRToHDRController.swift` | 状态、缓存、取消、当前图/邻图预取 |
| `HDRViewer/UI/SDRToHDRControlView.swift` | inspector 开关、强度滑杆、状态 |
| `HDRViewer/Rendering/ToneMapPipeline.swift` | gain map 采样与 strength 应用 |
| `HDRViewer/Rendering/ImageRenderer.swift` | gain texture 上传、headroom、draw |
| `HDRViewer/Resources/GMNet.mlpackage` | 2048×2048 float32 Core ML 模型 |
| `HDRViewer/Resources/GMNet1024.mlpackage` | 1024×1024 float32 Core ML 模型（长边 ≤2048 的图） |
| `scripts/gmnet_export.py` | 从 PyTorch 权重重新导出模型（`--size` 选择档位） |

---

## 1. 核心决策

| 问题 | 决策 |
|---|---|
| 是否使用 GMNet | 使用 `G_realworld.pth`，只增强亮度，不改变色相/饱和度 |
| 推理 runtime | **Core ML float32**；ONNX 仅用于导出/对拍；MLX 不进入首版 |
| 输入形状 | 两档固定 square：长边 ≤2048 用 1024×1024，其余 2048×2048；内容左上对齐、边缘 padding，输出裁回 |
| gain map | 半分辨率单通道 `R16Float`，线性域乘到 SDR RGB |
| 全局映射 | `L_hdr = L_sdr · 2^(gain · Qmax · strength)` |
| 强度 | 11 档，默认 50%；0 严格回退 SDR，1 约 5× SDR 白 |
| 默认状态 | 全局开关默认关闭，跨启动保持 |
| 缓存 | 内存 NSCache 32 张，容量为总预算的 8%（256MB–1GB）；不落盘 |
| 保存 | HDR PQ PNG / SDR PNG / JPEG；不写 gain map 容器 |

---

## 2. 模型与数值约束

### 2.1 模型事实

- 权重：`G_realworld.pth`，约 7.4MB，MIT 代码许可；随 App 分发需保留 LICENSE/NOTICE。
- 训练基准：203 nit SDR 白、1015 nit 峰值；`Qmax = log2(1015 / 203) ≈ 2.32`。
- 输入：
  - `sdr_half`：SDR 先按长边 1/2 缩小，RGB、gamma 编码、0–1；
  - `cond`：整图 256×256 RGB 缩略图。
- 输出：与 `sdr_half` 同尺寸的单通道 gain map，约 `[0,1]`。
- gain map 是低频信号；最终放大到显示分辨率，不提供全分辨率细节。

### 2.2 色彩与方向

- GMNet 输入是 **gamma sRGB**，不是线性光；Display P3 等 SDR 图先转到 sRGB gamma 域。
- gain 是标量，最终在线性 BT.2020 域乘以 SDR RGB；标量与线性色彩矩阵可交换，不改变色相。
- EXIF orientation 必须在推理前应用，保证 gain map 与源纹理坐标一致。
- `CIContext.render` 写入源纹理时上下翻转；gain map 按 CGImage 顶部行上传，shader 采样使用 `v = 1 - uv.y`。已有 `testGainMapVFlipMatchesCIContextTexture` 回归。

### 2.3 精度闸门

- 必须 float32；float16 的 gain 最大误差约 `0.07–0.13`，会经指数放大到约 `1.2×` 曝光差，不可接受。
- 2026-12 在 M2 Max 复测：float16 模型被拆成 ANE（132 算子）+ GPU（69 算子）两段，2048 档中位 `0.80s`，反而比 float32 GPU（`0.26s`）慢约 3 倍；结论是 **fp16 既不达标也不加速**。
- Core ML 与 PyTorch 对拍 maxdiff 约 `1.4e-6`；ONNX 仅作为导出中间格式。
- 固定形状是运行时约束：Core ML flexible shape（RangeDim）在当前模型转换后运行时失败；`EnumeratedShapes`（1024/2048）同样退化为 CPU（`1.38s` / `5.64s`）。因此两档使用两个独立固定形状模型，不用单模型多形状。
- 小图改用 1024 档：内容分辨率与 2048 档相同（都是长边 1/2），实测内容宽度 ≤640 时输出逐像素完全一致；内容接近 1024 时仅贴边 16–32px 有差异（内部误差 <`1e-4`）。

---

## 3. 推理后端

| 后端 | 结论 | 原因 |
|---|---|---|
| Core ML | **正式运行时** | 原生、无额外 runtime；float32 由 GPU 执行器运行（CPU 兜底），1024/2048 两档固定形状 |
| ONNX Runtime | 仅导出/对拍 | CPU 慢；CoreML EP 输出错误；不作为 App 依赖 |
| MLX | 不采用 | 需要移植网络，不走 ANE，维护两套实现 |

详细数值和转换改写见 [SDR_TO_HDR_SPIKE.md](SDR_TO_HDR_SPIKE.md)：

- adaptive pool 改写成窗口均值 / 全局均值；
- 动态 depthwise 卷积改写成 9 次平移逐通道乘加，**zero padding**；
- ONNX 只保留验证和转换价值。

---

## 4. 运行时设计

### 4.1 数据流

```text
SDR 解码 / 现有 ≤4096 代理
        │
        ├─ 立即显示 SDR（content headroom = 1）
        │
        └─ 后台生成 gamma sRGB 代理
                ├─ 长边 ≤2048 → 1024 档，否则 2048 档
                ├─ sdr_half 内容长边 = min(源长边 / 2, 档位)
                ├─ cond 256×256
                └─ GMNet 推理 → gain map
                        └─ 半分辨率 R16Float 纹理 + strength uniform
                                └─ 下一帧 draw：线性 SDR × 2^(gain · Qmax · strength)
                                        └─ tone mapping / EDR
```

- 当前图使用用户队列；邻图预取只针对已解码图，使用独立低优先级队列，只写缓存。
- SDR 首帧先显示，推理完成后替换效果，不阻塞首次出图。
- 换图、清空、切目录时取消推理；旧结果不能覆盖新图，但成功结果仍可写入缓存供返回时命中。
- 不对网格、胶片条或整个目录批量推理。

### 4.2 输入前处理

- 从已解码 SDR 生成 gamma sRGB 代理；
- 应用 EXIF 方向；
- 按方向应用后的长边选择档位：≤2048 用 1024×1024，否则 2048×2048；
- 内容按长边 1/2 缩放（最小 4px），左上对齐；
- 固定档位 square，多余区域用边缘复制填充（不是对内容做几何拉伸）；
- `cond` 从同一代理缩到 256×256；
- 输出裁回实际内容尺寸，写 `R16Float` 单通道纹理。

### 4.3 strength、headroom 与 tone mapping

```text
sampled_gain = gainMap.sample(uv)
boost = exp2(sampled_gain * Qmax * strength)
rgb *= boost
contentHeadroom = exp2(Qmax * strength)
```

- 必须在 tone mapping 之前乘 gain。
- strength=0：boost=1、headroom=1，关闭 tone mapping，严格回退 SDR。
- strength=1：峰值约 5× SDR 白。
- 修改 strength 只更新 uniform、headroom 和直方图；不上传 SDR 纹理，不推理。
- 内容 headroom 还要叠加基础调整的 exposure/contrast/highlights/shadows/whites/blacks。

### 4.4 缓存与取消

- 缓存键：`fileID/路径 + mtime + modelVersion + Qmax + 输入代理尺寸`；strength 不进入 key。
- gain map 缓存 32 张，容量为总预算的 8%（256MB–1GB）；当前图不会被预取淘汰。
- 缓存只在内存；重启后重算。不做全尺寸 HDR 纹理缓存。
- 关闭 SDR→HDR 不丢缓存；严重内存压力或手动清理才释放。
- 预取可被「设置 → 缓存与预取」关闭；内存警告时取消在途任务。

### 4.5 UI 与状态

- 仅 SDR 单帧静态图可用；HDR/RAW/动画禁用。
- 状态：`生成中 / 已生成 / 失败 / 当前图片不支持`；失败保留原 SDR。
- 全局开关默认关闭、跨启动保持；strength 默认 50%、跨启动保持。
- 网格/胶片条/底图使用 SDR 缩略图，不自动触发推理。
- HUD 调试区显示推理耗时、cache hit、强度与状态。

---

## 5. 测试与验收

### 5.1 数值

- Core ML gain map 与 PyTorch 最大绝对误差 < `1e-3`（spike 约 `1e-6`）。
- 1024 档与 2048 档在相同内容上的差异：内容宽度 ≤640 完全一致；接近 1024 时仅贴边 16–32px 有差异，内部 <`1e-4`。
- strength=0 与原始 SDR 线性域一致。
- strength 增大时亮度单调不减，无 hue shift。
- strength=1 峰值约 1015 nit / 5× 相对范围。
- P3 输入经 sRGB gamma 后无明显色偏；8-bit SDR 不产生明显 banding。

### 5.2 集成

- 推理后台执行，SDR 首帧先出现，主线程不卡顿。
- 换图、清空、关闭开关时取消旧推理，旧 gain map 不会串图。
- strength 不触发重新推理；缓存命中直接显示。
- 只对 SDR 触发；HDR/RAW/动画保持原路径。
- 直方图、HUD、inspector 的 headroom/状态同步。
- 当前 App 实测：4096×2560 源图，Debug 首轮约 1.4s，Release 约 0.55s；推理输入 2048×1280。
- 模型单独计时（M2 Max，computeUnits = .all）：1024 档中位 `0.068s`，2048 档 `0.264s`；1024 档只用于长边 ≤2048 的图，内容分辨率不降。HUD 显示最近一次推理耗时。

### 5.3 视觉

- 老照片、夜景、高光、暗部、皮肤/天空/灯光色相；
- 1:1 查看 gain map 放大后的细节与接缝；
- SDR 屏、HDR/EDR 屏分别比较原 SDR、strength 0/50/100 和 tone mapping 开关。

---

## 6. 风险与待办

| 风险/待办 | 状态 | 对策 |
|---|---|---|
| adaptive pool / 动态 depthwise 转换 | 已解决 | 转换脚本固定窗口均值和 zero-padding 逐通道乘加 |
| float16 精度不足 | 已否决 | 固定 float32；fp16 还会 ANE/GPU 拆分而变慢 |
| flexible shape 不稳定 | 已规避 | 两个固定形状模型 + pad/crop；EnumeratedShapes 会退化为 CPU |
| ONNX Runtime 慢/错误 | 已归档 | 仅做对拍；正式 Core ML |
| 1:1 下 gain map 细节偏软 | 已知限制 | 代理足够；未来再评估 tile |
| 小图 2048 square 算力浪费 | 已解决 | 长边 ≤2048 走 1024 档，中位 0.068s |
| 两档模型体积 | 已知 | 各约 7.4MB；1024 档只覆盖小图，换取约 4× 速度 |
| 导出 gain map 容器 | 未做 | 另立 ISO 21496-1 / AVIF / Ultra HDR 任务 |
| 绝对亮度/参考白 | 未做 | 当前 display-relative；以后加参考模式 |
| 实机色彩/噪声/性能验收 | 进行中 | 4K/8K、SDR/HDR 屏对照，建立 OOD 样本 |

---

## 7. 许可与参考

- GMNet code: MIT License, Copyright (c) 2025 Yinuo Liao.
- 权重：随仓库提供；分发前确认权重授权，并在 `THIRD_PARTY_NOTICES.md` 补充。
- 评测笔记：`sdr2hdr/docs/sdr2hdr_notes.md`。
- GMNet: *Learning Gain Map for Inverse Tone Mapping*, ICLR 2025.
- 现有渲染与 tone mapping：[HDR_VIEWER_DESIGN.md](HDR_VIEWER_DESIGN.md)。

---

## 8. 历史实施记录

1. **模型 spike（已完成，2026-12-01）**：确认 adaptive pool / 动态 depthwise 的等价改写、ONNX 对拍、Core ML float32 对拍和性能；结论见 [SDR_TO_HDR_SPIKE.md](SDR_TO_HDR_SPIKE.md)。
2. **渲染原型（已完成）**：后台推理、`R16Float` gain texture、strength uniform、headroom 和 SDR 回退。
3. **App 集成（已完成初版）**：inspector 开关/滑杆、缓存、取消、状态、邻图预取、保存和 HUD 调试信息。
4. **两档输入（已完成，2026-12-03）**：长边 ≤2048 走 1024×1024、其余 2048×2048；复测否决 fp16 与 EnumeratedShapes，保留两个 float32 固定形状模型。
5. **后续**：gain map 容器导出、4K/8K 实机质量/性能验收、tile 推理评估。

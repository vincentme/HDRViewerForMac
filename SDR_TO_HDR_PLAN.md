# SDR → HDR（GMNet）集成方案

> 状态：模型 spike 已完成，App 查看/编辑/保存已接入（2026-12-01）：Core ML + gain map + 11 档强度滑杆；全局开关默认关闭并跨启动保持，邻图预取后台生成；HDR 保存为 16-bit BT.2020 PQ PNG（gain map 容器导出未做）。
> 目标：在 HDRViewer 内对 SDR 图片做一次 GMNet 推理，生成单通道 gain map，并在 Metal/EDR 管线里用强度滑杆实时调整，不重复推理。
> 相关材料：
> - [SDR_TO_HDR_SPIKE.md](SDR_TO_HDR_SPIKE.md)（本次模型转换/性能结果）
> - `sdr2hdr/docs/sdr2hdr_notes.md`（GMNet / DeCoMix 评测笔记）
> - `GMNet_git`（ICLR 2025, *Learning Gain Map for Inverse Tone Mapping*）
> - HDRViewer 现有渲染与 tone mapping 设计：[HDR_VIEWER_DESIGN.md](HDR_VIEWER_DESIGN.md)
>
> 当前实现入口：
> - `HDRViewer/Services/SDRToHDRInference.swift`：Core ML 预处理/推理
> - `HDRViewer/Services/SDRToHDRController.swift`：状态、缓存、取消
> - `HDRViewer/UI/SDRToHDRControlView.swift`：inspector 开关/滑杆
> - `HDRViewer/Rendering/ToneMapPipeline.swift` / `ImageRenderer.swift`：gain map shader
> - `HDRViewer/Resources/GMNet.mlpackage`：固定 2048×2048 float32 模型
> - `scripts/gmnet_export.py`：从 GMNet 权重重新生成模型

---

## 1. 结论

1. GMNet 适合集成：权重约 7.4MB，MIT 授权，输出单通道 gain map，只改亮度、不改色相；强度控制是模型原生能力，不需要为每一档强度重新推理。
2. 首版建议只做**查看**，不做导出。GMNet 的“SDR + gain map + Qmax”表示天然适合以后的 ISO 21496-1 导出，但导出链路不应阻塞查看器功能。
3. 推理后端：
   - **正式运行时：Core ML**。macOS 原生、无额外运行时、可走 ANE/GPU。
   - **验证/导出：ONNX Runtime**。用于 Python 侧对拍和转换中间格式；spike 实测 CPU 约 5s，ONNX CoreML EP 输出不可信，不作为正式后备 runtime。
   - **MLX 不作为首版方案**。MLX 不是 ONNX 那种模型交换格式，需要把网络本身移植到 MLX Swift，且不走 ANE。
4. **Spike 已确认**：直接 ONNX/Core ML 转换会在 adaptive pool 处失败；把 adaptive pool 和动态 depthwise 卷积改写成静态图后，Core ML float32 可达到 `1e-6` 级对拍误差，2048×2048 square 输入约 **0.28s**（`ComputeUnit.ALL`）。ONNX 只保留作对拍/导出，ONNX Runtime CPU 约 5s，CoreML EP 输出错误；MLX 不进入首版。

---

## 2. GMNet 的事实与硬约束

### 2.1 权重和模型

- 使用 `checkpoints/G_realworld.pth`（真实场景，203 nit SDR 白、1015 nit 峰值）。
- `G_synthetic.pth` 是合成数据（100 nit SDR 白、800 nit 峰值），不要混用。
- 权重约 7.4MB；仓库代码为 MIT License；随 App 分发时附上 LICENSE / NOTICE，商用前再确认权重授权。
- 网络输入：
  - `sdr_half`：SDR 原图先缩小 1/2，RGB、gamma 编码、0–1，BGR→RGB 后送入。
  - `cond`：整图的 256×256 RGB 缩略图。
- 网络输出：
  - `gain`：与 `sdr_half` 同尺寸的单通道 gain map，约在 `[0,1]`。
  - 第二个输出为 `qmax * gain`，查看器路径可以忽略，固定使用数据集标定的 Qmax。
- 输出 gain map 再双线性放大到原图尺寸；模型不负责全分辨率细节。

### 2.2 亮度公式

```text
L_hdr = L_sdr_linear * 2^(gain * Qmax * strength)

Qmax = log2(1015 / 203) = 2.32
strength = 0      → 原 SDR
strength = 1      → 峰值约为 SDR 白的 5 倍
```

- `strength` 缩放的是 gain 的余量，不是简单的 SDR/HDR 图像插值。
- gain 使用前必须 `clamp(0, 1)`。
- 训练用的是近似 `sdr^2.2` 的线性化；HDRViewer 的色彩管理使用真实 sRGB EOTF，最终以视觉和数值对拍为准。

### 2.3 输入色彩

- GMNet 吃的是 **gamma 编码的 RGB**，不是线性光。
- 模型训练使用 sRGB 原色；Display P3 等 SDR 图需要先转到 sRGB gamma 域再推理。
- gain map 本身是标量，最终乘到线性 RGB 上；由于标量乘法与线性色彩矩阵可交换，可以在 HDRViewer 的线性 BT.2020 域应用。
- 方向（EXIF orientation）必须在推理前应用，确保 gain map 与最终纹理使用同一坐标。

---

## 3. 推理后端选择

### 3.1 Core ML（已选正式目标）

**Spike 结论**

- 直接转换失败：ONNX 在 `AdaptiveAvgPool2d(3)` 处报“output size not factor of input size”；Core ML 也不适合动态权重卷积。
- 改写后转换成功：
  - adaptive pool 3×3 用和 PyTorch 相同的窗口切片求均值，1×1 用全局均值；
  - 动态 depthwise 卷积改成 9 个平移后的逐通道乘加（zero padding）。
- float32 对拍误差约 `1.4e-6`；1280×2048 `ComputeUnit.ALL` 约 **0.168s**；固定 2048×2048 square 约 **0.275s**。
- **必须使用 float32**：float16 的 gain 最大误差约 `0.07`，不能接受。
- 固定形状模型可用；flexible shape 转换后运行时失败，因此首版用固定 2048×2048、pad/crop。
- 模型约 7.4MB，Core ML 作为系统框架不需要额外 runtime。

**剩余风险**

- 图改写必须严格保持 adaptive pool 的窗口和 zero padding；否则边界会出现可见误差。
- 小图也跑 2048×2048 会浪费算力，后续可评估 1024×1024 第二模型或 enumerated shapes。

### 3.2 ONNX Runtime（仅对拍/导出，不作为正式 runtime）

**Spike 结论**

- 改写后 `torch.onnx.export` 成功；512×768 CPU 对拍 maxdiff `7.15e-7`。
- 1280×2048 ONNX Runtime CPU 平均约 **4.99s**，明显慢于 Core ML 的 0.168s。
- ONNX Runtime 的 CoreML Execution Provider 在本模型上能运行但输出错误（maxdiff `0.242`），不可用。
- 因此 ONNX 保留作 Python 导出/逐层对拍和 CI 数值参考，不作为 App 的推理 runtime。

**风险/注意**

- 增加 C/C++ runtime 和动态库分发、签名、架构校验成本。
- 固定 batch=1、固定输入尺寸，优先降低导出与 runtime 的变量。
- 不要把 ONNX Runtime 的 CoreML EP 结果当成 Core ML 原生结果；两者是不同路径。

### 3.3 MLX（不作为首版）

MLX 是 Apple Silicon 上的数组/推理框架，不是可交换的模型文件格式：

- 需要把 GMNet 网络和权重移植到 MLX Swift（或使用 MLX Python，但 App 内嵌 Python 不合适）。
- 需要自行实现/验证动态卷积、adaptive pool、PixelShuffle 等算子。
- 使用 Metal GPU，不走 ANE；对 7.4MB 的 CNN 未必比 Core ML 更划算。
- 增加 SPM 依赖、模型实现和两套权重维护成本。

**结论**：除非团队明确要以 MLX 作为长期推理栈，否则首版不选 MLX。

### 3.4 选型闸门（已完成）

Spike 已完成，详细数据见 [SDR_TO_HDR_SPIKE.md](SDR_TO_HDR_SPIKE.md)。

- ✅ 改写 adaptive pool + 动态 depthwise 卷积后，ONNX 导出成功；ONNX CPU 对拍 maxdiff `7.15e-7`。
- ✅ Core ML 直接转换成功（改写后），float32 对拍 maxdiff `1.4e-6`。
- ✅ 1280×2048 Core ML `ALL` 约 `0.168s`；固定 2048×2048 square 约 `0.275s`；MPS 约 `0.245s`。
- ❌ float16 误差过大（maxdiff 约 `0.07`），不用。
- ❌ flexible shape 运行时报错；首版使用固定形状。
- ❌ ONNX Runtime CPU 约 `4.99s`，ONNX CoreML EP 输出错误；不作为正式 runtime。

结论：**正式方案定为 Core ML float32 + 固定 2048×2048 square + pad/crop**。对拍门槛仍保留：

- gain map 最大绝对误差 < `1e-3`（spike 已达 `1e-6`）；
- 最终线性 HDR 的可见差异只在 8-bit 输出量化级别以内；
- `strength=0` 与原始 SDR 完全一致；
- `strength=1` 的峰值落在约 1015 nit / 5× 相对范围内。

---

## 4. 运行时设计

### 4.1 数据流

```text
SDR 解码 / 现有 4096 代理
        │
        ├─ 立即显示原始 SDR（Metal 纹理，content headroom = 1）
        │
        └─ 后台生成 gamma sRGB 代理
                │
                ├─ sdr_half 长边 ≤2048（缩小 1/2）
                ├─ cond 256×256
                └─ GMNet 推理 → gain map
                        │
                        └─ 半分辨率 R16Float 纹理 + strength uniform
                                │
                                └─ 下一次 draw：线性 SDR × 2^(gain·Qmax·strength)
                                        │
                                        └─ tone mapping / EDR
```

- 当前图使用用户队列推理；全局开关开启时，已解码/预取的邻图使用低优先级队列后台生成 gain map，只写缓存、不切换画面，避免选中邻图时闪 SDR。
- 不对网格或整个目录批量推理；只在已知邻图预取完成时跑一张，预取队列串行。
- 原 SDR 先显示；推理完成后切换到增强版本，不阻塞首次出图。
- 换图、清空、切换目录时取消推理；旧结果用 token 丢弃。

### 4.2 输入前处理

- 从已解码的 SDR 图像生成一份 **gamma sRGB** 的代理：
  - 应用 EXIF 方向；
  - 转 sRGB 原色；
  - 输出 8-bit 或 16-bit gamma 图像，保持 0–1 范围；
  - **不要**把线性 BT.2020 纹理直接喂给模型。
- 对 4096 长边代理：
  - 模型输入固定为 `(1,3,2048,2048)`，实际内容区域为长边 ≤2048；
  - `cond` 从同一张代理缩到 256×256；
  - 实际区域用 reflect padding 补齐到 2048×2048，输出裁回实际尺寸；
  - 默认使用 Core ML float32、`ComputeUnit.ALL`；不要用 float16，也不要使用未验证的 flexible shape。
- 大于 4096 的原图仍走现有 P0 代理；首版不需要对全尺寸 8K 推理。

### 4.3 gain map 纹理

- 输出是半分辨率单通道；首版使用 `R16Float` 纹理，容量很小。
- gain map 必须和 SDR 纹理使用相同的方向与 UV 映射：`CIContext.render` 写入源纹理时上下翻转，gain map 直接按 CGImage 顶部行上传，因此 shader 采样 gain map 时使用 `v = 1 - uv.y`。已有 `testGainMapVFlipMatchesCIContextTexture` 回归测试。
- 放大到显示分辨率用线性采样；如出现块状/接缝，再考虑双边上采样或 tile overlap。
- 缓存的是 gain map，不是“某个 strength 的最终 HDR 图”。

### 4.4 strength、headroom 和 tone mapping

渲染时：

```text
sampled_gain = gainMap.sample(uv)
boost = exp2(sampled_gain * qmax * strength)
rgb *= boost
```

同时设置：

```text
contentHeadroom = exp2(qmax * strength)
```

- `strength=0`：boost=1，`contentHeadroom=1`，应关闭 tone mapping 并严格回到 SDR。
- `strength=1`：boost 最大约 5×，`contentHeadroom≈5`。
- 必须在 tone mapping **之前**乘 gain；HDRViewer 现有的 `ToneMapPipeline` 只把 `contentHeadroom` 当作是否启用 tone mapping 的阈值，不能只改 metadata 而忘了 shader。
- strength 改变时只更新 uniform / headroom / histogram，不重新上传 SDR 纹理，也不重新推理。

### 4.5 缓存与线程

- gain map 缓存键建议：
  ```text
  fileID/路径 + mtime + modelVersion + Qmax + 输入代理长边
  ```
  `strength` 不进缓存键。
- 使用低优先级串行队列或与现有解码/上传分开的队列；不要阻塞主线程和纹理上传。
- 推理任务可取消；切图后旧结果不能覆盖新图；即使已切走，成功结果仍写 gain map 缓存，返回时直接命中。
- gain map 缓存当前为 32 张 / 512MB；当前图不会被预取淘汰。
- 内存预算中单列 gain map 成本；不要缓存全尺寸生成纹理。
- 模型加载可懒加载；首次推理前显示“正在生成 HDR”，不要显示假 HDR。
- 「设置 → 预取与内存压力」可分别关闭图片预取、SDR→HDR 邻图预取和自动暂停策略；系统警告时取消在途预取，严重压力时释放 gain map 缓存。
- 关闭 SDR→HDR 开关只停用显示，不清 gain map 缓存；再次打开直接命中。需要释放缓存时使用「清理 SDR→HDR 缓存」。

### 4.6 UI

检查器已有 `SDR→HDR` 区块：

- 开关：全局开关，默认关闭但跨启动保持；仅对 SDR 静态图可用，HDR/RAW/动画禁用。
- 强度 slider：`0–100%`，10% 一档共 11 档，默认 `50%`，持久化；滑杆不重新推理。
- 状态：`生成中 / 已生成 / 失败 / 当前图片不支持`；失败时保留原 SDR。
- 显示 `GMNet` 状态；模型固定 real-world 版本。
- 网格、胶片条、底图继续使用 SDR 缩略图，不自动触发推理。
- 直方图按当前 gain map、strength 与 adjustments 重算；HUD/inspector 的 content headroom 显示生成后的值。

---

## 5. 色彩与显示

- 模型输入是 gamma sRGB；应用内渲染是线性扩展 BT.2020；两者不能混用。
- Display P3 SDR：先转到 sRGB gamma 给模型；gain 仍是标量，再应用到线性纹理。
- 有 alpha 的图只处理 RGB，保留 alpha；模型的 gain map 不处理透明边缘。
- 只对内容 headroom 约为 1 的 SDR 静止图启用；已有 ISO gain map、HDR JXL、RAW、Ultra HDR 不走该路径。
- 应用目前是 display-relative EDR，不保证绝对 203 nit 参考白；首版按相对亮度处理，绝对亮度/参考白模式以后再做。
- 面板上的原始 metadata 不应被生成结果覆盖；应额外显示“生成 HDR / GMNet”状态。

---

## 6. 性能、分辨率与扩展

- 首版直接复用 P0 的 4096 长边代理 → 模型输入 ≤2048，这接近 GMNet 真实数据的训练尺度，也避开 8K 全量推理。
- 固定 2048×2048 square 模型在 4K 样本上 `ComputeUnit.ALL` 约 0.275s；首次 predict 约 0.47s；模型约 7.4MB。小图会有 padding 浪费，后续再评估 1024×1024 第二模型。
- 首版不做 tile：gain map 是低频信号，代理生成后放大到全图通常够用。
- 如果 1:1 下需要更细的局部增益，再做有重叠的 tile：
  - 每个 tile 独立跑模型；
  - 使用重叠区域做线性/高斯融合；
  - `cond` 仍取整图 256×256；
  - 必须检查接缝和 tile 边界高光。
- 当前图与预取邻图可分别使用 user/prefetch 队列；预取只针对已有解码结果的邻图，网格和整个目录不做批量推理。
- 8K 源图先按 P0 的 4096 长边代理进入模型，实际模型输入固定 2048×2048；小图也统一走 2048×2048 square。
- 对 4K/8K 建立基准：首次推理、slider 首帧、内存、取消、连续翻图。
- 若 Core ML 走 ANE 导致首次编译/加载明显，应在窗口打开后预加载模型，而不是在第一次拖动 slider 时加载。

---

## 7. 测试与验收

### 7.1 数值

- PyTorch vs ONNX/Core ML 的 gain map 最大绝对误差。
- `strength=0` 与原始 SDR 在线性域一致。
- `strength` 增大时，亮度/gain 单调不减，不出现色相偏移。
- `strength=1` 的峰值接近 1015 nit / SDR 白的 5 倍（在允许误差内）。
- P3 输入转 sRGB 后不出现明显色偏；平面色块不产生 hue shift。
- 8-bit SDR 输入不产生明显 banding；gain map float 精度足够。

### 7.2 集成

- 推理在后台执行，主线程不卡顿；SDR 首帧先出现。
- 换图、清空、关闭开关时取消旧推理，旧 gain map 不会串图。
- slider 不触发重新推理；只更新 shader 和 headroom。
- 缓存命中时直接显示；修改文件后缓存失效。
- 只对 SDR 触发；HDR/RAW/动画保持原路径。
- SDR 屏和 HDR/EDR 屏都要比较：原 SDR、strength 0/50/100、开启/关闭 tone mapping。
- histogram、inspector、HUD 的 headroom 与生成状态同步。

### 7.3 视觉

- 使用 `sample_photo` 的老照片、夜景、高光、暗部样本。
- 检查噪声：GMNet 理论上不放大噪声，但要用 HDR 原图/1:1 检查，不看压回 SDR 的预览。
- 检查过曝高光、暗部黑位、皮肤/天空/灯光色相。
- 检查 4K/8K 代理放大后的细节和大图内存。

---

## 8. 风险与对策

| 风险 | 影响 | 对策 |
|---|---|---|
| Core ML 直接转换失败 | 无法直接转换 | spike 已验证：adaptive pool 改窗口切片；动态 depthwise conv 改 9 次平移乘加；zero padding，逐项对拍 |
| ONNX Runtime CPU/CoreML EP 不可用 | 不能作为正式 runtime | spike 实测 CPU 约 5s、CoreML EP 输出错误；只保留 ONNX 作对拍，正式用 Core ML |
| float16 精度不足 | gain 误差被放大 | 使用 float32；已实测 float16 maxdiff 约 0.07，禁止用于首版 |
| flexible shape 运行不稳 | 无法处理可变尺寸 | 首版固定 2048×2048 square + pad/crop；小图优化另立 1024 模型 |
| 输入 gamma/色域错误 | 亮度错、偏色 | 只喂 gamma sRGB；用 P3/sRGB 样本对拍；不要喂线性纹理 |
| 代理分辨率导致 1:1 细节不足 | gain 边缘变软 | 首版接受；必要时 tile 或提高代理上限 |
| 训练域外内容 | 老照片/夜景效果不稳定 | 保留原 SDR、slider 0–100%、对比模式；建立 OOD 测试集 |
| 绝对亮度误解 | 203/1015 nit 与屏幕亮度混淆 | 首版明确 display-relative；以后加参考白/绝对 nits |
| 模型授权/分发 | 不能随 App 发布 | 附 MIT LICENSE/NOTICE；确认权重授权 |
| 导出格式复杂 | 阻塞查看功能 | 首版查看 + HDR PQ PNG/SDR 导出；gain map 容器（ISO 21496-1 / AVIF / Ultra HDR）另立任务 |

---

## 9. 实施阶段

1. ~~**模型 spike**~~ **已完成（2026-12-01）**
   - 已确认 adaptive pool / 动态 depthwise conv 的等价改写；
   - ONNX 对拍、Core ML float32 对拍和性能测试均通过；
   - 结论：Core ML float32 + 固定 2048×2048 + pad/crop；详见 [SDR_TO_HDR_SPIKE.md](SDR_TO_HDR_SPIKE.md)。
2. ~~**渲染原型**~~ **已完成**
   - 后台推理 → gain map；
   - `R16Float` gain texture；
   - `ToneMapPipeline` 加 gain/strength uniform；
   - strength=0/1 和 headroom 正确。
3. ~~**App 集成**~~ **初版已完成**
   - inspector 的 `SDR→HDR` 开关和 slider；
   - 取消、缓存、状态、错误提示；
   - 只对 SDR 触发，不碰网格缩略图。
4. **性能与质量**（进行中）
   - 代理/tile 策略；
   - 4K/8K 基准；
   - 色彩/噪声/EDR 实机验收；
   - App 实机：4096×2560 → 2048×1280，Debug 首轮约 1.4s，Release 约 0.55s；滑杆本身不再推理。
5. **可选导出**
   - 使用 GMNet 原生 SDR + gain map + Qmax；
   - 评估 ISO 21496-1 AVIF / Ultra HDR JPEG；
   - 与查看器版本分开验收。

---

## 10. 已确定 / 待产品确认

已确定：

- 查看 + 基础曝光/对比度/高光/阴影/白点/黑点编辑；保存支持 HDR PQ PNG 和 SDR PNG/JPEG，暂不写 gain map 容器。
- 开关是**全局设置**，默认关闭但跨启动保持；不是每张图独立记忆。
- strength 为 10% 一档共 11 档，默认 50%。
- 不做“自动按屏幕 headroom 选强度”，只保留手动 slider。
- 模型固定使用 real-world。
- 8K 图先限制为 4096 长边代理；小图也统一用 2048×2048 square 模型。
- 全局开关开启时，已解码/预取的邻图后台生成 SDR→HDR gain map，结果只进缓存。

待确认：

- 首版之后是否同时导出 HDR。
- 小图是否值得增加 1024×1024 固定模型；首版仍用 2048×2048 square。

---

## 11. 许可与参考

- GMNet code: MIT License, Copyright (c) 2025 Yinuo Liao.
- 权重：随仓库提供；分发前确认权重授权，并在 `THIRD_PARTY_NOTICES.md` 补充。
- 评测笔记：`sdr2hdr/docs/sdr2hdr_notes.md`
- GMNet: *Learning Gain Map for Inverse Tone Mapping*, ICLR 2025.
- 现有 HDRViewer 约束：见 `HDR_VIEWER_DESIGN.md` 的 tone mapping、EDR、P0 大图代理和 gain map 章节。

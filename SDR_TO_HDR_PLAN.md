# SDR → HDR（GMNet）集成方案

> 状态：方案评审中，未实现。  
> 目标：在 HDRViewer 内对 SDR 图片做一次 GMNet 推理，生成单通道 gain map，并在 Metal/EDR 管线里用强度滑杆实时调整，不重复推理。  
> 相关材料：
> - `sdr2hdr/docs/sdr2hdr_notes.md`（GMNet / DeCoMix 评测笔记）
> - `GMNet_git`（ICLR 2025, *Learning Gain Map for Inverse Tone Mapping*）
> - HDRViewer 现有渲染与 tone mapping 设计：[HDR_VIEWER_DESIGN.md](HDR_VIEWER_DESIGN.md)

---

## 1. 结论

1. GMNet 适合集成：权重约 7.4MB，MIT 授权，输出单通道 gain map，只改亮度、不改色相；强度控制是模型原生能力，不需要为每一档强度重新推理。
2. 首版建议只做**查看**，不做导出。GMNet 的“SDR + gain map + Qmax”表示天然适合以后的 ISO 21496-1 导出，但导出链路不应阻塞查看器功能。
3. 推理后端：
   - **正式目标：Core ML**。macOS 原生、无额外运行时、可走 ANE/GPU。
   - **验证与后备：ONNX Runtime**。适合先导出、对拍和测量，也是 Core ML 转换失败时的后备方案。
   - **MLX 不作为首版方案**。MLX 不是 ONNX 那种模型交换格式，需要把网络本身移植到 MLX Swift，且不走 ANE。
4. 在 ONNX 与 MLX 二选一时选 **ONNX Runtime**；但仍建议先做“ONNX 对拍 + Core ML 转换”的 spike，再决定正式运行时。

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

### 3.1 Core ML（正式目标）

**优点**

- 系统框架，不额外分发推理 runtime；模型可以编译为 `.mlmodelc`。
- 可用 CPU / GPU / ANE，适合 macOS 15+、arm64 的 HDRViewer。
- 模型只有约 7.4MB，float16 量化后包体更小。
- 与现有 Swift/AppKit/Metal 工程集成成本低。

**风险**

GMNet 有两个对 Core ML 不友好的结构：

1. `mask_est` 前的动态 depthwise 卷积：卷积核由条件分支在运行时生成，Core ML 的静态卷积通常不接受动态权重。
2. `AdaptiveAvgPool2d(3)` / `(1)`：Core ML 没有直接的 adaptive pool 算子。

**建议处理**

- 先尝试直接转换并记录失败点。
- 若动态卷积是唯一阻塞，可改写成 9 个平移后的逐通道乘加（数学等价）。
- 若 adaptive pool 阻塞，可尝试固定池化/reshape 的等价实现，并逐项对拍 PyTorch。
- 只有在图改写后仍无法稳定转换时，才退回 ONNX Runtime。

### 3.2 ONNX Runtime（验证与后备）

**优点**

- 先用 `torch.onnx.export` 固化模型，Python 侧可以逐层对拍。
- ONNX 的 Conv 支持动态权重输入（batch 固定为 1、group 固定为通道数时较容易验证）。
- 有 CoreML Execution Provider 可尝试把部分子图放到 ANE/GPU，其余回退 CPU。

**风险**

- 增加 C/C++ runtime 和动态库分发、签名、架构校验成本。
- CoreML EP 遇到动态卷积或 adaptive pool 可能回退 CPU；必须实测 2048 输入下的延迟。
- 引入 ONNX 后仍需自己写 Swift/Objective-C++ 桥接和预处理/后处理。

**建议**

- ONNX 作为模型导出、数值对拍和性能基线，不一定是最终交付 runtime。
- 固定 batch=1、固定输入尺寸，优先降低导出与 runtime 的变量。

### 3.3 MLX（不作为首版）

MLX 是 Apple Silicon 上的数组/推理框架，不是可交换的模型文件格式：

- 需要把 GMNet 网络和权重移植到 MLX Swift（或使用 MLX Python，但 App 内嵌 Python 不合适）。
- 需要自行实现/验证动态卷积、adaptive pool、PixelShuffle 等算子。
- 使用 Metal GPU，不走 ANE；对 7.4MB 的 CNN 未必比 Core ML 更划算。
- 增加 SPM 依赖、模型实现和两套权重维护成本。

**结论**：除非团队明确要以 MLX 作为长期推理栈，否则首版不选 MLX。

### 3.4 选型闸门

在把后端写进 App 之前，先完成以下 spike：

1. 导出 ONNX（batch=1，`sdr_half` 长边 ≤2048，`cond` 256×256）。
2. 用同一张 SDR、同一权重对比 PyTorch 与 ONNX 的 gain map；记录最大绝对误差。
3. 尝试 Core ML 转换；若失败，按第 3.1 节改写算子后再试。
4. 在 2048 输入、4K/8K 源图代理上测 Core ML / ONNX Runtime 的延迟、峰值内存和首次加载时间。
5. 通过后再决定正式 runtime；不通过则用 ONNX Runtime 作为后备。

建议的对拍门槛（可按实际精度调整）：

- gain map 最大绝对误差 < `1e-3`；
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

- 推理只使用当前图片的代理，不预取、不批量跑邻图，避免翻目录时持续占 GPU。
- 原 SDR 先显示；推理完成后切换到增强版本，不阻塞首次出图。
- 换图、清空、切换目录时取消推理；旧结果用 token 丢弃。

### 4.2 输入前处理

- 从已解码的 SDR 图像生成一份 **gamma sRGB** 的代理：
  - 应用 EXIF 方向；
  - 转 sRGB 原色；
  - 输出 8-bit 或 16-bit gamma 图像，保持 0–1 范围；
  - **不要**把线性 BT.2020 纹理直接喂给模型。
- 对 4096 长边代理：
  - 模型输入为长边 ≤2048；
  - `cond` 从同一张代理缩到 256×256；
  - 模型输入高宽按 4 对齐，边缘使用 reflect padding，输出裁回。
- 大于 4096 的原图仍走现有 P0 代理；首版不需要对全尺寸 8K 推理。

### 4.3 gain map 纹理

- 输出是半分辨率单通道；首版使用 `R16Float` 纹理，容量很小。
- gain map 必须和 SDR 纹理使用相同的方向与 UV 映射。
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
- 推理任务可取消；切图后旧结果不能覆盖新图。
- 内存预算中单列 gain map 成本；不要缓存全尺寸生成纹理。
- 模型加载可懒加载；首次推理前显示“正在生成 HDR”，不要显示假 HDR。

### 4.6 UI

建议在检查器或图像区加一个 `SDR→HDR` 区块：

- 开关：仅对 SDR 静态图可用；HDR/RAW/动画默认禁用。
- 强度 slider：`0–100%`，默认 `100%`（待产品确认），可持久化。
- 状态：`正在生成 / 已生成 / 失败`；失败时保留原 SDR。
- 显示模型版本或“GMNet · Real-world”；可选显示 `203→1015 nit` 的估计峰值。
- 可选“按住对比原图”；不强制。
- 网格、胶片条、底图继续使用 SDR 缩略图，不自动触发推理。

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
- 首版不做 tile：gain map 是低频信号，代理生成后放大到全图通常够用。
- 如果 1:1 下需要更细的局部增益，再做有重叠的 tile：
  - 每个 tile 独立跑模型；
  - 使用重叠区域做线性/高斯融合；
  - `cond` 仍取整图 256×256；
  - 必须检查接缝和 tile 边界高光。
- 不预取、不对网格批量推理；同一时间只处理一张图。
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
| Core ML 不支持动态卷积/adaptive pool | 无法直接转换 | 先 ONNX 对拍；将动态 depthwise conv 改成 9 次平移乘加；固定池化并验证 |
| ONNX CoreML EP 回退 CPU | 4K 推理慢 | 测 2048 输入；只对当前图推理；必要时改图或使用 Core ML |
| 输入 gamma/色域错误 | 亮度错、偏色 | 只喂 gamma sRGB；用 P3/sRGB 样本对拍；不要喂线性纹理 |
| 代理分辨率导致 1:1 细节不足 | gain 边缘变软 | 首版接受；必要时 tile 或提高代理上限 |
| 训练域外内容 | 老照片/夜景效果不稳定 | 保留原 SDR、slider 0–100%、对比模式；建立 OOD 测试集 |
| 绝对亮度误解 | 203/1015 nit 与屏幕亮度混淆 | 首版明确 display-relative；以后加参考白/绝对 nits |
| 模型授权/分发 | 不能随 App 发布 | 附 MIT LICENSE/NOTICE；确认权重授权 |
| 导出格式复杂 | 阻塞查看功能 | 首版只查看；导出另立 ISO 21496-1 / AVIF / Ultra HDR 任务 |

---

## 9. 实施阶段

1. **模型 spike**
   - 导出 ONNX，固定 batch=1、输入长边 ≤2048、cond 256。
   - 跑通 PyTorch ↔ ONNX 对拍。
   - 尝试 Core ML 转换；记录失败算子和改写成本。
   - 在 4K/8K 代理上测延迟、首次加载、内存。
2. **渲染原型**
   - 后台推理 → gain map；
   - `R16Float` gain texture；
   - `ToneMapPipeline` 加 gain/strength uniform；
   - strength=0/1 和 headroom 正确。
3. **App 集成**
   - `SDR→HDR` 开关和 slider；
   - 取消、缓存、状态、错误提示；
   - 只对 SDR 触发，不碰网格缩略图。
4. **性能与质量**
   - 代理/tile 策略；
   - 4K/8K 基准；
   - 色彩/噪声/EDR 实机验收。
5. **可选导出**
   - 使用 GMNet 原生 SDR + gain map + Qmax；
   - 评估 ISO 21496-1 AVIF / Ultra HDR JPEG；
   - 与查看器版本分开验收。

---

## 10. 待产品确认

- 首版只查看还是同时导出 HDR？
- 开关是全局默认，还是每张图独立记忆？
- strength 默认 100% 还是更保守的 60–80%？
- 是否需要“自动按屏幕 headroom 选强度”，还是只保留手动 slider？
- 是否将模型选择（real-world / synthetic）暴露给用户？建议首版固定使用 real-world。
- 是否允许对 8K 图在后台自动 tile，还是先限制为代理分辨率？

---

## 11. 许可与参考

- GMNet code: MIT License, Copyright (c) 2025 Yinuo Liao.
- 权重：随仓库提供；分发前确认权重授权，并在 `THIRD_PARTY_NOTICES.md` 补充。
- 评测笔记：`sdr2hdr/docs/sdr2hdr_notes.md`
- GMNet: *Learning Gain Map for Inverse Tone Mapping*, ICLR 2025.
- 现有 HDRViewer 约束：见 `HDR_VIEWER_DESIGN.md` 的 tone mapping、EDR、P0 大图代理和 gain map 章节。

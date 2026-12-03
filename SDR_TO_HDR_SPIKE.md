# GMNet 模型 Spike 结果（历史归档）

> 这是 **2026-12-01** 的模型转换/性能实验记录，不是当前功能状态。
> 当前已交付范围、运行时约束和待办以 [SDR_TO_HDR_PLAN.md](SDR_TO_HDR_PLAN.md) 为准；
> 架构与验收以 [HDR_VIEWER_DESIGN.md](HDR_VIEWER_DESIGN.md) 为准。
> 保留本文件是为了复现实验、核对数值和解释转换脚本里的两个关键改写。

---

## 1. 环境与依赖

- 机器：Apple Silicon（M2 Max），macOS。
- Python：3.12.16，`sdr2hdr/.venv`。
- 已有：`torch 2.15.0`（MPS 可用）、`numpy`、`opencv-python`、`pynvml`。
- 已安装到 `sdr2hdr/.venv`（未改 `sdr2hdr/pyproject.toml`）：
  - `onnx 1.23.2`
  - `onnxruntime 1.32.0`
  - `coremltools 9.0`
- 转换脚本：`scripts/gmnet_export.py`；App 模型：`HDRViewer/Resources/GMNet.mlpackage`。
- 没有使用 MLX。
- `coremltools` 提示 Torch 2.15 未在其测试矩阵内；本次转换和推理成功，但正式复现建议固定一组经过验证的版本。

---

## 2. 测试输入

- 源图：`sample_photo/20140704-_1030717.jpg`，4096×2560。
- 模型输入：源图缩小 1/2 → 1280×2048（按 4 对齐）。
- 条件输入：256×256 RGB。
- 固定 batch=1；输出 gain map 1280×2048。
- 另用 512×768 做快速精度对拍，用 2048×2048 square padding 做固定形状性能测试。

---

## 3. 原始模型的两个转换阻塞

直接导出 ONNX 在 `AdaptiveAvgPool2d(3)` 处失败：

```text
Unsupported: ONNX export of operator adaptive_avg_pool2d,
output size that are not factor of input size
```

Core ML 同样不适合动态卷积；测试前先在模型侧做了两个等价改写：

### 3.1 AdaptiveAvgPool2d

条件分支把 64×64 压到 3×3 或 1×1：

- 3×3 用 PyTorch 相同的 `floor(i*H/3)..ceil((i+1)*H/3)` 窗口切片求均值；
- 1×1 用全局均值。

改写后与原始 PyTorch 输出的最大绝对误差约 `1.49e-7`。

### 3.2 动态 depthwise 卷积

原始：

```python
F.conv2d(x.view(1, B*C, H, W),
         kernel.view(B*C, 1, 3, 3),
         groups=B*C, padding=1)
```

改成 9 个平移后的逐通道乘加：

```python
pad = F.pad(x, (1, 1, 1, 1), mode="constant", value=0)
out = sum(pad[..., dy:dy+H, dx:dx+W] * kernel[..., dy, dx].view(B, C, 1, 1)
          for dy in range(3) for dx in range(3))
```

注意必须使用 **zero padding**，不能用 reflect；reflect 会在边界产生可见差异（实测约 `5.7e-3`）。zero padding 改写后与原模型误差约 `1.5e-7`。

---

## 4. 对拍与性能

### ONNX

| 项目 | 结果 |
|---|---|
| 导出 | 成功；7.67MB；322 个节点 |
| ONNX Runtime CPU 对拍（512×768） | maxdiff `7.15e-7` |
| ONNX Runtime CPU（1280×2048） | 平均 **4.99s** |
| ONNX Runtime CoreML EP | 可运行但输出错误：maxdiff `0.242`；**不可用** |

结论：ONNX 适合作为数值对拍/导出中间格式，不适合作为本机的最终推理 runtime。

### PyTorch MPS

- 改写后的模型，1280×2048，M2 Max MPS：平均 **0.245s**。
- 原始模型由于 adaptive pool 的 MPS 限制，需要 CPU 兜底；改写后的模型更适合实际部署。

### Core ML（PyTorch → coremltools → `.mlpackage`）

| 输入 | 精度 | 计算单元 | 延迟 | maxdiff（gain） |
|---|---|---|---:|---:|
| 512×768 | float32 | CPU_ONLY | 0.233s | `8.9e-7` |
| 512×768 | float32 | ALL | **0.028s** | `1.0e-6` |
| 1280×2048 | float32 | CPU_ONLY | 2.343s | `1.4e-6` |
| 1280×2048 | float32 | ALL | **0.168s** | `1.4e-6` |
| 2048×2048（square pad） | float32 | ALL | **0.275s** | `1.4e-6`（裁回后） |
| 1280×2048 | float16 | ALL | 0.255s | `7.1e-2` ✗ |
| 1280×2048 | float16 | CPU_ONLY | 1.055s | `9.7e-3` ✗ |

- **必须用 float32**：float16 的 gain 误差会通过 `2^(gain*Qmax)` 放大，不能接受。
- Core ML float32 模型约 **7.4MB**。
- `ComputeUnit.ALL` 明显快于 CPU_ONLY；2048×2048 首次 predict 约 0.47s，之后约 0.275s。
- 2048×2048 square 模型对 1280×2048 实际输入做 reflect padding 后裁回，数值仍然对齐。

### 固定形状限制

尝试 Core ML flexible shape（`RangeDim`）可以完成转换，但运行时失败：

```text
error: invalid axis ... 'mps.expand_dims' op invalid axis
failed assertion: shape for TensorData is not static
```

因此 **首版应使用固定形状模型**。建议：

- 模型固定输入 `sdr_half: (1,3,2048,2048)`、`cond: (1,3,256,256)`；
- 实际输入按需边缘复制到 2048×2048，输出裁回；
- 如果小图比例很高，再考虑 1024×1024 的第二个固定模型或 enumerated shapes，不要在首版做动态形状。

2026-12 复测补充：`EnumeratedShapes([1024, 2048])` 同样不可用——运行时 176 个算子被分到 CPU，1024 档中位 `1.384s`、2048 档 `5.639s`，约为两个独立固定形状模型的 5–20 倍。最终两档使用两个独立 `.mlpackage`。

### 2026-12-03 复测：fp16 与两档尺寸

环境：Apple M2 Max / macOS 27.2.1 / Core ML `computeUnits = .all`；输入按 App 规则缩放 + 边缘 padding；误差在内容区域统计，参考为 PyTorch float32。

| 模型 | 首选设备（算子数） | 中位延迟 | gain 误差 p99.9 / max | 曝光因子 max |
|---|---|---:|---:|---:|
| 2048 f32 | GPU 198 | 0.264s | ~1e-6 / ~1e-6 | 1.00× |
| 2048 f16 | ANE 132 + GPU 69 | 0.801s | 0.055–0.09 / 0.07–0.13 | 1.24× |
| 1024 f32 | GPU 198 | 0.068s | ~1e-6 / ~1e-6 | 1.00× |
| 1024 f16 | ANE 133 + GPU 68 | 0.114s | 0.057–0.09 / 0.11–0.12 | 1.21× |
| enum f32 (1024/2048) | CPU 176 | 1.384s / 5.639s | — | — |

- **fp16 否决**：既慢（ANE/GPU 分段，2048 档 0.80s vs 0.26s）又超出精度闸门（最大曝光差约 1.2×）。
- **1024 档采用 f32**：小图内容分辨率不变（长边 1/2）。相对 2048 档：内容宽 ≤640 输出逐像素一致；内容接近 1024 时仅贴边 16–32px 有差异（内部 <`1e-4`）。
- **大图不降档**：把 1024 档结果放大到 2048 内容，p99.9 误差 0.18–0.30（曝光因子 1.33–1.62×）、最大 0.7，因此长边 >2048 仍走 2048 档。

---

## 5. 结论

1. **Core ML 是可行且优于 ONNX/MLX 的正式方案**：
   - 改写后可在 0.17–0.28s 内完成 2048 级输入推理；
   - float32 与 PyTorch 对拍约 `1e-6`；
   - 模型约 7.4MB，无额外推理 runtime。
2. **ONNX 只作为导出/对拍工具**；ONNX Runtime CPU 约 5s，CoreML EP 输出错误，不作为 App 的正式 runtime。
3. **MLX 不进入首版**；需要额外移植网络，且不走 ANE，没有收益。
4. 首版集成前必须把两个改写（adaptive pool、dynamic depthwise conv）固化到转换脚本，并固定模型形状、float32、`ComputeUnit.ALL`。

---

## 6. 归档后落地结果

以下只作为 spike 结论与后续实现之间的索引，当前状态请看 [SDR_TO_HDR_PLAN.md](SDR_TO_HDR_PLAN.md)：

- 转换脚本已加入 `scripts/gmnet_export.py`；App 模型在 `HDRViewer/Resources/`（`GMNet.mlpackage` / `GMNet1024.mlpackage`）。
- App 已接入：按方向后长边选档（≤2048 → 1024×1024，否则 2048×2048）；4096 长边 SDR 代理走 2048 档，内容长边 2048；gain map 写 `R16Float` 纹理；shader `2^(gain·Qmax·strength)`；`contentHeadroom = 2^(Qmax·strength)`；strength、缓存、取消、SDR 回退和 HUD 耗时。
- 4096×2560 源图实测：Debug 首轮约 1.4s，Release 约 0.55s（模型输入 2048×1280）。
- 全局开关默认关闭、跨启动保持；强度 10% 一档、默认 50%；邻图在低优先级队列后台生成。
- Metal 侧注意：`CIContext.render` 写入源纹理时上下翻转；gain map 直接按 CGImage 顶部行上传，shader 采样需 `v = 1 - uv.y`。`testGainMapVFlipMatchesCIContextTexture` 覆盖。
- 后续若优化小图延迟，再评估 1024×1024 模型或 enumerated shapes。

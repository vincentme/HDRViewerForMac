# 从像素到光子：图像编码、色彩管理与 HDR 入门

> 以 **HDR Viewer for macOS** 的真实实现为案例
>
> 适合：刚开始接触图像格式、色彩管理、HDR 的读者；也适合想弄清楚“一个像素值到底代表什么”的开发者、摄影师和高级用户。
>
> 本文不要求线性代数或色彩学基础；带公式的段落可以跳过，不影响理解主线。
>
> 本文用项目实现解释概念，不替代标准原文；格式/API 的具体行为以文末参考资料和实际代码为准。

## 怎么读

- **第一次接触**：读 0 → 1 → 2 → 3 → 5 → 7 → 8，再看第 10 节 FAQ。
- **想查概念**：直接看第 13 节术语表，或按 FAQ 的问题找答案。
- **想看本项目怎么实现**：从第 9 节开始，最后看“代码地图”。
- **想自己验证**：第 11 节有 8 个可以动手做的实验。

---

## 0. 先记住三句话

1. **文件里的整数不是光。** `128`、`255`、`0.5` 只是某种编码下的样本值，必须结合位深、传递函数、原色、白点和元数据才有意义。
2. **码值不是线性亮度。** sRGB 的 `128/255` 大约只有白色的 **21.6%** 亮度；PQ 的 `0.5` 则大约对应 **92 nits** 的绝对亮度。
3. **显示器最后发出多少光，取决于“显示参考白 + 当前 headroom + 内容如何被映射”。** 同一张图在 SDR 屏、HDR 屏、不同亮度设置、不同 App 里看起来不同，往往是正常的。

把整条链路画成一张图：

```text
真实场景的光
   │  相机 / 渲染器 / 编码器
   ▼
文件：压缩码流 + 像素样本 + 色彩编码 + 元数据
   │  解码器
   ▼
内存：像素样本 + 色彩空间标签（sRGB / P3 / PQ / HLG / 线性 …）
   │  色彩管理：逆传递函数 → 线性光 → 原色转换
   ▼
线性工作空间：BT.2020 线性，允许 > 1.0
   │  tone mapping：把内容峰值适配到显示 headroom
   ▼
显示值：0 … displayHeadroom（EDR）
   │  系统合成器 + 显示器
   ▼
光子：nits（cd/m²）
```

本文反复使用三个词：

- **码值（code value）**：文件或内存中某个通道的样本值，例如 8-bit 的 `0…255`。
- **线性值（linear value）**：对码值做逆传递函数后得到的光强度比例；在线性空间里，`2.0` 才是 `1.0` 的两倍光。
- **亮度（luminance / nits）**：显示器实际发出的光，单位 `cd/m²`，口语常叫 nits。

---

## 1. “图像编码”到底指什么？

“编码”在图像领域至少可以指四个不同层次。很多争论其实是因为大家在说不同的层。

| 层次 | 回答的问题 | 例子 |
|---|---|---|
| 压缩编码 | 像素怎样变成更小的字节流？ | JPEG 的 DCT、PNG 的 DEFLATE、HEVC、AV1、JPEG XL |
| 样本表示 | 每个像素怎样存？ | 8/10/16-bit、RGB/YCbCr、4:2:0 子采样、Alpha |
| 色彩编码 | 这些数字代表什么颜色/光？ | sRGB、Display P3、BT.2020、PQ、HLG、ICC、CICP |
| 容器与元数据 | 文件怎样组织？ | JPEG/JFIF、PNG、HEIF、AVIF、JXL、EXIF 方向、gain map |

### 1.1 文件不是“一张已经发光的照片”

把图像文件想成一份乐谱：乐谱上的符号不是声音，必须由乐器、演奏法和场地共同变成声音。图像文件里的数字也不是光，必须由解码器、色彩管理、tone mapping 和显示器共同变成光。

同一组 RGB 数字：

- 在 sRGB 里可能是中等红色；
- 在 Display P3 里会是另一种更饱和的红色；
- 在 BT.2020 里又是另一种颜色；
- 如果这组数字其实是 PQ 编码，却被当作 sRGB 解释，画面会变得灰、平、发白。

**数字本身没有颜色，色彩空间才赋予它颜色。**

### 1.2 压缩编码 vs 色彩编码

以 JPEG 为例：

1. 相机/软件把 RGB 转成 YCbCr；
2. 做 8×8 的 DCT 变换；
3. 量化高频系数（这是主要的有损步骤）；
4. 熵编码成字节流；
5. 解码时逆变换，得到近似的像素样本。

这里的“编码值”可能是 DCT 系数、量化表、霍夫曼码，而不是最终的像素亮度。解码完成后，我们才得到一组 RGB/YCbCr 码值。**不要把压缩码流中的数字和像素码值混为一谈。**

### 1.3 有损与无损

- **有损**：JPEG、HEIC、AVIF、JXL 的有损模式。解码结果只是原图的近似；反复保存会累积损失。
- **无损**：PNG、JXL 的无损模式、TIFF 的无压缩/LZW 等。解码后的样本值可以精确还原（但色彩管理仍可能改变显示结果）。
- **RAW**：不是“无损 JPEG”这么简单。它保存传感器原始数据，必须经过去马赛克、白平衡、去噪、色调曲线等处理，才有“照片”的样子。

### 1.4 解码器做了什么？

解码器至少要做这些事：

1. 解析容器（JPEG/PNG/HEIF/AVIF/JXL）；
2. 解压缩，恢复像素样本；
3. 处理位深、通道布局、子采样、Alpha；
4. 读取方向、ICC/CICP、gain map、HDR 元数据；
5. 把结果交给色彩管理/渲染器。

**解码器不负责决定“最终看起来多亮”**；那通常由色彩管理和显示映射决定。

---

## 2. 像素、码值与位深

### 2.1 像素、通道、样本

- **像素（pixel）**：图像上的一个位置。
- **通道（channel）**：这个位置上的一个分量，例如 R/G/B/A，或 Y/Cb/Cr。
- **样本（sample）**：某个通道在某个位置的数值。

一张 8-bit RGB 图像，每个像素有 3 个样本，每个样本通常存成 `0…255`。一张 10-bit HDR 图像，每个样本可能是 `0…1023`，但视频常用“窄范围”（例如 64–940），所以**整数码值必须先结合 range 元数据归一化**，不能直接除以 1023。

### 2.2 归一化

大多数处理会把整数码值归一化到 `0.0…1.0`：

```text
8-bit 全范围：  0…255   → 0.0…1.0
10-bit 全范围： 0…1023  → 0.0…1.0
10-bit 窄范围： 64…940  → 0.0…1.0（视频常见）
```

归一化之后，`1.0` 通常表示“这个编码方式下的参考白”，**不是 1 nit，也不是显示器的最大亮度**。

### 2.3 位深是什么，不是什么

| 位深 | 每通道整数层级 | 典型用途 |
|---|---:|---|
| 8-bit | 256 | SDR JPEG/PNG/网页、普通截图 |
| 10-bit | 1024 | HDR 视频、HEIC/AVIF HDR、减少渐变断层 |
| 12-bit | 4096 | 高端视频/采集 |
| 16-bit | 65536 | 16-bit PNG/TIFF、专业图像处理 |
| 16-bit float | 约 3 位十进制有效数字，但指数范围很大 | GPU 纹理、HDR 中间缓冲 |
| 32-bit float | 约 7 位十进制有效数字 | EXR、线性合成、渲染 |

**关键区分：位深 ≠ 动态范围。**

- 10-bit **不代表**一定是 HDR：它只说明有更多量化层级。
- 8-bit **也可以**编码 PQ，只是暗部和亮部更容易出现 banding（色带）。
- 16-bit 整数 **不代表** HDR：如果传递函数和显示范围仍是 SDR，它只是更精细的 SDR。
- 真正决定 HDR 的是：**传递函数、内容峰值/参考白、显示 headroom，以及显示链路**。

### 2.4 整数、浮点与 `rgba16Float`

GPU 渲染常用的 `rgba16Float` 是 **16 位半精度浮点**：

- 1 位符号、5 位指数、10 位尾数；
- 能表示远大于 1.0 的值，也能表示负值（色域外的颜色）；
- 相对精度高，适合 HDR 高光；
- 但它不是“16-bit 整数”，不能简单理解为 65536 个等距层级。

本项目的纹理格式是 `rgba16Float`，工作空间是 `extendedLinearITUR_2020`。`1.0` 表示内容的 SDR 参考白，`2.0` 表示两倍参考白，`0.5` 表示一半。**不要用 `rgba16Unorm`**：它会把值限制在 0…1，HDR 高光会直接丢失。

### 2.5 量化、banding 与抖动

把连续的光量化成有限层级，就会产生误差。平滑渐变上最明显：天空、暗部、纯色背景出现一圈圈“色带”，叫 **banding**。

- 提高位深可以减少 banding；
- 在输出到较低位深时加轻微 **dithering（抖动）**，用噪声打散量化边界；
- 有损压缩、色域转换、tone mapping 也可能放大 banding。

### 2.6 子采样、Alpha

- **色度子采样**：人眼对亮度细节比色度细节敏感，所以视频常用 4:2:0：亮度全分辨率，两个色度分量各减半。它不是“亮度减半”，也不是 HDR 的必要条件。
- **Alpha**：透明度/覆盖度，不是亮度。Alpha 为 0 表示完全透明；它与 HDR 高光无关。图像浏览器是否显示透明背景，取决于合成方式。

### 2.7 常见格式的“性格”

| 格式 | 压缩 | 典型位深 | 典型 HDR 机制 | 备注 |
|---|---|---|---|---|
| JPEG | 有损 DCT | 8-bit | 普通 JPEG 没有；Ultra HDR 用 gain map | 兼容性最好，渐变/暗部容易有损 |
| PNG | 无损 DEFLATE | 8/16-bit | ICC/CICP、16-bit；不是最常见的 HDR 分发格式 | 支持 Alpha、APNG |
| HEIC/HEIF | HEVC | 8/10-bit | PQ/HLG、CICP、gain map | Apple 生态常用；容器可带辅助图 |
| AVIF | AV1 | 8/10/12-bit | PQ/HLG、CICP、gain map | 开放、压缩效率高；支持 Alpha/动画 |
| JPEG XL | 模块/变 DCT，有损/无损 | 8/16/float | PQ/HLG、ICC | 高压缩、高 bit depth；本项目用 libjxl |
| TIFF | 无/LZW/ZIP 等 | 8/16/32 float | ICC、float 线性 | 专业/扫描/中间格式 |
| OpenEXR | 无损/有损 | 16/32 float | 场景线性 HDR | 电影/合成；通常没有“显示就绪”的 tone curve |
| Radiance HDR | RGBE | 8-bit 尾数 + 共享指数 | 场景线性 HDR | 老式 HDR 格式，动态范围大、色度精度有限 |
| RAW | 厂商/传感器数据 | 12/14/16 等 | 传感器高光余量 | 必须 demosaic/白平衡/色调处理 |

---

## 3. 线性光、传递函数与“亮度”

### 3.1 光可以相加，感知不能

物理光强是线性的：两盏同样的灯叠加，光量翻倍；把一张图的线性值乘 2，才是亮度翻倍。

但人眼对暗部变化更敏感，对亮部变化更迟钝。如果直接把线性光量化成 8-bit，暗部会出现严重 banding。因此图像通常存储 **非线性编码值**：

```text
码值 --逆传递函数(EOTF)--> 线性光 --显示设备/光学--> 人眼感知
```

- **OETF**：光 → 信号（编码端常用）。
- **EOTF**：信号 → 光（显示端常用）。
- 日常说“gamma”，可能指编码 gamma、显示 gamma、系统 gamma，含义不完全一样。

### 3.2 sRGB：最熟悉的非线性曲线

sRGB 的逆 EOTF（把 sRGB 码值转成线性光）是分段函数：

$$
L =
\begin{cases}
\dfrac{V}{12.92}, & 0 \le V \le 0.04045 \\[6pt]
\left(\dfrac{V+0.055}{1.055}\right)^{2.4}, & 0.04045 < V \le 1
\end{cases}
$$

其中 `V` 是归一化 sRGB 信号，`L` 是线性光比例。

这解释了几个反直觉事实：

| sRGB 码值（8-bit） | 归一化 | 线性光 | 相对白 |
|---:|---:|---:|---:|
| 0 | 0.000 | 0.000 | 0% |
| 32 | 0.125 | 0.0144 | 1.44% |
| 64 | 0.251 | 0.0513 | 5.13% |
| 118 | 0.463 | 0.181 | 18.1% |
| 128 | 0.502 | 0.216 | 21.6% |
| 186 | 0.729 | 0.491 | 49.1% |
| 255 | 1.000 | 1.000 | 100% |

所以：

- **sRGB 128 不是“50% 亮度”**，而是约 **21.6%**；
- 摄影里的 18% 灰卡，在 sRGB 里大约是码值 **118** 左右；
- 亮度的“中间”在线性域是 0.5，在 sRGB 码值上大约是 **186**。

### 3.3 为什么要在线性光里处理

以下操作只有在正确的线性空间里才有物理意义：

- 缩放亮度、曝光补偿；
- 模糊/辉光/景深；
- 加法混合、光照累积；
- tone mapping；
- 增益图融合；
- 计算亮度 `Y`、色度、色域矩阵。

如果在 sRGB 编码值上直接做这些，暗部和高光的比例会错，模糊会变脏，色相会漂移。

### 3.4 亮度、明度、照度

- **亮度（luminance）**：单位面积、单位立体角发出的光，单位 `cd/m²`（nits）。显示器的“峰值 1000 nits”说的是它。
- **明度（lightness）**：人眼对亮度的感知，不是线性比例。
- **照度（illuminance）**：环境光落在表面上的光，单位 lux。和环境、房间亮度有关。
- **光通量（luminous flux）**：光源总输出，单位 lumen。投影仪常用 lumen，显示器常用 nits。

同一块屏幕在暗房里看起来更亮，是眼睛适应环境，不是屏幕瞬间变亮了。

### 3.5 线性 RGB 的亮度公式

线性 RGB 转亮度 `Y` 是一个加权和。BT.2020 的权重是：

$$
Y = 0.2627R + 0.6780G + 0.0593B
$$

BT.709/sRGB 的常见权重是：

$$
Y = 0.2126R + 0.7152G + 0.0722B
$$

本项目的 tone mapping 在 **线性 BT.2020** 空间里计算 `Y`，用 BT.2020 权重。绿色对亮度贡献最大，蓝色最小。

### 3.6 从码值到显示器亮度：一个完整例子

假设一张 sRGB 图像，8-bit 码值 `128`，显示器当前 SDR 参考白为 100 nits：

```text
128 / 255 = 0.502
sRGB 逆 EOTF → 0.216
0.216 × 100 nits = 21.6 nits
```

如果显示器参考白是 203 nits：

```text
0.216 × 203 ≈ 43.8 nits
```

**同一个码值，实际 nits 会随显示器参考白/亮度设置变化。** 这就是为什么“255 等于多少 nits”没有唯一答案。

对于 PQ 内容，信号本身就带绝对亮度含义：

| PQ 归一化信号 | 约等于 |
|---:|---:|
| 0.100 | 0.33 nits |
| 0.250 | 5.15 nits |
| 0.500 | 92.2 nits |
| 0.580 | 201.7 nits（接近 203） |
| 0.750 | 983 nits |
| 0.752 | 1002 nits |
| 1.000 | 10000 nits |

所以：

- **sRGB 的 0.5 是相对比例**，必须再乘显示参考白；
- **PQ 的 0.5 是绝对亮度信号**，解码后约 92 nits；
- 但 PQ 内容在具体显示器上仍会被 tone mapping/headroom 适配，不能保证屏幕上正好 92 nits。

---

## 4. 色彩空间、色域与 ICC

### 4.1 一个色彩空间由什么组成？

至少四个要素：

1. **原色（primaries）**：R/G/B 在 CIE 色度图上的坐标；
2. **白点（white point）**：例如 D65；
3. **传递函数（transfer function）**：sRGB 曲线、PQ、HLG、线性；
4. **范围（range）**：全范围/窄范围、是否允许扩展值。

“色域（gamut）”只是原色围成的三角形，不能单独描述一个色彩空间。一个色彩空间还可能是“同样原色、不同传递函数”，例如 Display P3 使用 P3 原色 + sRGB 曲线。

### 4.2 sRGB、Display P3、BT.2020

| 空间 | 原色 | 白点 | 传递函数 | 典型用途 |
|---|---|---|---|---|
| sRGB | Rec.709 原色 | D65 | sRGB 分段曲线 | Web、普通 SDR 图片、UI |
| Display P3 | P3 原色 | D65 | sRGB 曲线 | Apple 设备广色域 SDR、HDR 容器常见基底 |
| BT.2020 | 更宽的原色 | D65 | PQ / HLG / 线性等 | UHD/HDR 视频、HDR 工作空间 |

色域大小关系：**BT.2020 ⊃ Display P3 ⊃ sRGB**（大致包含关系，具体覆盖比例取决于色度图上的度量方式）。但“更大”不等于“更好”：内容超出显示器色域时仍要做 gamut mapping 或裁切。

> **HDR 与广色域是两件事。**
> - HDR 主要扩展**亮度范围**；
> - 广色域扩展**颜色范围**；
> - 两者经常一起出现（例如 BT.2020 + PQ），但不是同一个概念。
> - 一个 sRGB 原色 + PQ 的 HDR 内容，色彩并不比 sRGB 更广；一个 BT.2020 原色 + SDR 曲线的内容，颜色更广但没有高动态范围。

### 4.3 ICC 与 CICP/NCLX

图像文件告诉软件“这些数字是什么颜色”，常见两种方式：

**ICC Profile**

- 一个二进制描述文件，可以把设备 RGB/CMYK 值映射到与设备无关的 **PCS**（通常是 XYZ 或 Lab）；
- 可以包含矩阵、曲线、LUT、渲染意图；
- 适合复杂输入/输出设备、印刷、专业色彩；
- 不能简单假设所有 ICC 都是“矩阵 + gamma”。

**CICP / NCLX**

- 用几个枚举值描述：原色、传递函数、矩阵系数、范围；
- 常见于 HEIF/AVIF/视频；
- 更紧凑，表达能力不如 ICC LUT，但足够描述标准 HDR 空间；
- `CICP` 是 Coding-Independent Code Points；`NCLX` 是 ISO/IEC 14496-12 中的颜色信息盒。

如果文件既没有 ICC 也没有 CICP，软件通常**假设 sRGB**。这在普通图片上通常没问题，但在专业/HDR 图片上可能导致颜色错误。

### 4.4 色彩管理在做什么？

```text
输入码值 + 输入色彩空间
        │ 逆传递函数
        ▼
输入线性 RGB
        │ 原色矩阵 / LUT / 色适应
        ▼
工作空间线性 RGB（本项目：BT.2020 线性）
        │ tone mapping / 合成
        ▼
显示空间线性 RGB
        │ 显示 EOTF / EDR 映射
        ▼
显示器光子
```

核心目标：**在不同设备上尽量保持颜色外观一致**，同时受设备色域、亮度、观看环境限制。

色彩管理不是“把颜色变好看”的滤镜；它是在解释数字的含义。

### 4.5 色域外与负值

把 sRGB/P3 的线性 RGB 转到 BT.2020 时，可能出现：

- 分量 `< 0`（超出目标色域）；
- 分量 `> 1`（高光/扩展范围）。

`extendedLinearITUR_2020` 允许这两种情况，`rgba16Float` 也能存。过早 clamp 到 `[0,1]` 会永久丢失色域/高光信息。最终显示时再由显示色域和 tone mapping 决定如何压缩/裁切。

### 4.6 双重转换：最常见的颜色 bug

典型错误：

1. ImageIO 已经把图像标记为 BT.2020，又手动乘了一次 BT.2020 矩阵；
2. 把 PQ 码值当线性值，再做矩阵；
3. 在 sRGB 编码值上做线性混合；
4. 把 Display P3 的数值当 sRGB 显示（颜色变淡/变艳）；
5. 先 clamp 到 `[0,1]`，再做 HDR tone mapping。

规则：**每一层只做一次转换，并明确记录当前数据处于哪个色彩空间。**

### 4.7 本项目的选择

- `DecodePipeline` 返回的 `CIImage` **仍处于文件声明的色彩空间**（sRGB/P3/PQ/HLG/线性等）；
- `ToneMapPipeline` 的 `CIContext` 使用 `extendedLinearITUR_2020` 作为工作/输出空间；
- 渲染到 `rgba16Float` 纹理时，Core Image 负责把输入色彩空间转到线性 BT.2020；
- 不在 Swift 代码里对未知 ICC 手写 3×3 矩阵；
- shader 最终写出线性 BT.2020，`CAMetalLayer.colorspace` 也设为 `extendedLinearITUR_2020`。

对应代码：

- `HDRViewer/Services/DecodePipeline.swift`
- `HDRViewer/Rendering/ToneMapPipeline.swift`
- `HDRViewer/Rendering/ImageRenderer.swift`
- `HDRViewer/UI/ImageViewController.swift`

---

## 5. HDR：动态范围、headroom 与 EDR

### 5.1 动态范围与 stops

动态范围是“最亮 / 最暗”的比值：

- 1000:1 = 约 10 stops；
- 10000:1 = 约 13.3 stops；
- 1 stop = 2 倍光；4 倍 = 2 stops；16 倍 = 4 stops。

摄影里的“过曝 1 档”就是光量 ×2。HDR 内容的 headroom 常用“几倍 SDR 白”或“几个 stops”表示。

注意：**动态范围**同时取决于峰值和黑位。只提高峰值、黑位也变亮，对比度不一定增加。

### 5.2 SDR、HDR、场景参考与显示参考

- **SDR（Standard Dynamic Range）**：传统 0…1 显示范围，1.0 是 SDR 白。
- **HDR（High Dynamic Range）**：更宽的亮度范围；具体定义取决于标准。
- **场景参考（scene-referred）**：数值描述场景中的光，例如线性 EXR；显示前必须 tone map。
- **显示参考（display-referred）**：数值描述希望显示设备发出的光；SDR/EDR 通常是显示参考。
- **PQ**：绝对亮度编码，信号直接对应参考显示器的 nits（0…10000）。
- **HLG**：相对/场景参考的广播 HDR，结合 OOTF 适配显示峰值。

同一张 HDR 图，在不同显示设备上通常需要不同的显示映射；不存在“一个 HDR 文件在所有屏幕上绝对一致”的简单保证。

### 5.3 nits、参考白与峰值

- `1 nit = 1 cd/m²`。
- SDR 参考白通常设为 1.0；绝对 nits 由显示器的亮度设置决定。
- HDR 内容除了参考白，还有“峰值”或“headroom”。

**headroom 是一个比例，不是 nits。**

```text
contentHeadroom = 内容峰值 / 内容参考白
displayHeadroom = 显示当前峰值 / 显示参考白
```

例如：

- 内容峰值是参考白的 4 倍 → `contentHeadroom = 4.0`（2 stops）；
- 显示器参考白 100 nits，峰值 400 nits → `displayHeadroom = 4.0`；
- 同一块屏参考白 200 nits，峰值仍 400 nits → `displayHeadroom = 2.0`。

所以“headroom 4×”不等于“屏幕一定发出 4 倍 nits 的绝对光”，它总是相对当前参考白。

### 5.4 Apple EDR：把 HDR 当作“扩展的 SDR”

macOS 的 EDR（Extended Dynamic Range）是 Apple 的 HDR 表示/渲染模型：

- `1.0` = 当前显示参考白（SDR white / UI white）；
- `0.0…1.0` = 传统 SDR 范围；
- `> 1.0` = 比参考白更亮的高光/自发光；
- 显示器能显示多高，由当前 EDR headroom 决定；
- 参考白会随亮度滑块/自动亮度变化，headroom 也随之变化。

Apple 的官方例子：

- 100 nits UI 亮度、400 nits 面板峰值 → 可用 EDR 值到 `4.0`，`4.0` 显示为 400 nits；
- 同一面板把 UI 亮度调到 200 nits → 1.0 是 200 nits，2.0 是 400 nits；
- Pro Display XDR 在 500 nits 参考白、1600 nits 峰值时 → `3.2×` headroom；
- 同一台显示器把参考白降到 4 nits → 峰值仍是 1600 nits，headroom 可达 `400×`。

这解释了为什么“显示器峰值 1600 nits”不等于“任何 HDR 内容都会亮到 1600 nits”：还要看参考白、当前 headroom、内容峰值和 tone mapping。

### 5.5 当前 headroom 与潜在 headroom

`NSScreen` 提供几个相关 API：

| API | 含义 |
|---|---|
| `maximumExtendedDynamicRangeColorComponentValue` | **当前**可用的最大 EDR 值；可能随亮度/环境变化 |
| `maximumPotentialExtendedDynamicRangeColorComponentValue` | 显示器在理想条件下的**潜在**最大 EDR 值 |
| `maximumReferenceExtendedDynamicRangeColorComponentValue` | 参考显示模式下可保证不裁切/不 tone map 的最大值（专业用途） |

本项目的 `ImageViewController.updateHeadroom()`：

- 取当前屏幕的 `maximumExtendedDynamicRangeColorComponentValue` 作为 `displayHeadroom`；
- 取 `maximumPotential...` 作为 UI 的潜在值；
- 监听 `NSWindow.didChangeScreenNotification` 和 `NSApplication.didChangeScreenParametersNotification`；
- 屏幕/亮度/配置变化时重新计算 headroom 并重绘。

注意：当前 headroom 可能远低于潜在 headroom。例如一块支持 16× 的屏幕，在最高亮度或省电模式下当前可能只有 1.0–1.2×。

### 5.6 内容 headroom 从哪里来？

| 来源 | 方式 |
|---|---|
| ImageIO HDR 解码 | `CGImage.contentHeadroom`（macOS 15+） |
| ISO 21496-1 gain map | `2^{AlternateHeadroom}`（本项目用 `alternateHeadroomLinear`） |
| Ultra HDR | gain map 的 `max_content_boost`（libultrahdr 输出） |
| JXL | `intensity_target / 203`（HDR 传递函数时；SDR 为 1） |
| RAW | 本项目按 4.0 的经验值估计 |
| EXR/Radiance/float TIFF | 没有元数据时，用 `HeadroomEstimator` 统计线性 BT.2020 峰值（上限 64） |

这些数值都是**比例**。不同来源的精度和定义不完全一样，所以 HUD 上显示的是“内容 headroom”，不是“母版绝对 nits”。

### 5.7 100 nits 还是 203 nits？先把参考白说清楚

你会在资料里同时看到 100 和 203，容易混乱。它们回答的是不同问题：

- **100 nits**：常见的 SDR 参考白示例；Apple 在解释 PQ → EDR 时也用 100 nits 做过“除以参考白”的例子。它不是所有显示器的固定值。
- **203 nits**：BT.2408 推荐的 HDR 图形/视频参考白（HDR reference white）。PQ 约 58% 信号、HLG 在 1000-nit 显示上约 75% 信号，对应 203 nits。
- **本项目的 1.0**：内容侧按 BT.2408 的 203 nits 归一化（见设计文档）；显示侧 1.0 是系统当前 SDR 白，具体 nits 由系统/显示器决定。

因此：

- “contentHeadroom = 4.93”可能来自 1000 nits 峰值 / 203 nits 参考白；
- “displayHeadroom = 4.0”可能来自 100 nits 参考白 / 400 nits 峰值；
- 两者都是比例，不能直接相加或当成绝对 nits。

> **重要：本项目的显示映射是相对映射。**
> 内容 1.0 和显示 1.0 各自代表自己的参考白；headroom 比例被保留，但绝对 nits 不保证逐 nits 还原。若需要严格匹配母版 nits，需要参考显示模式、绝对亮度元数据和更严格的映射策略。作为一个通用图片浏览器，本项目的目标是“在可用显示能力下保留相对明暗关系”，不是做 HDR 母版监看。

---

## 6. PQ 与 HLG：两种 HDR 传递函数

### 6.1 PQ（Perceptual Quantizer，SMPTE ST 2084 / BT.2100）

PQ 是**绝对亮度**编码。归一化信号 `E' ∈ [0,1]` 映射到 `0…10000 nits`。

EOTF：

$$
L = 10000 \left(
\frac{\max\left(E'^{1/m_2} - c_1,\ 0\right)}
     {c_2 - c_3 E'^{1/m_2}}
\right)^{1/m_1}
$$

常数：

$$
m_1 = \frac{2610}{16384},\quad
m_2 = \frac{2523}{32},\quad
c_1 = \frac{3424}{4096},\quad
c_2 = \frac{2413}{128},\quad
c_3 = \frac{2392}{128}
$$

直觉：

- 暗部占用更多码值，亮部压缩；
- 10-bit 就足以覆盖很宽的亮度范围；
- `1.0` 是 10000 nits 的参考上限，不代表内容真的用到 10000 nits；
- 内容的实际峰值由 mastering display / MaxCLL / 图像内容决定。

10-bit 整数码值还要看范围：

- 全范围 `0…1023` → 归一化除以 1023；
- 视频窄范围常见 `64…940`，必须先按 range 元数据归一化；
- 因此“PQ 0.5 对应 512”只在特定范围约定下成立。

常见 PQ 信号与 nits：

| 归一化 PQ | nits |
|---:|---:|
| 0.150 | 1 |
| 0.508 | 100 |
| 0.581 | 203 |
| 0.652 | 400 |
| 0.752 | 1000 |
| 0.803 | 1600 |
| 1.000 | 10000 |

PQ 常用于 HDR10、HDR10+、Dolby Vision、部分 AVIF/HEIC/JXL 静态图。

### 6.2 HLG（Hybrid Log-Gamma，BT.2100）

HLG 是广播 HDR 系统，设计目标之一是**与 SDR 显示更兼容**。它由 OETF + OOTF 组成。

OETF（场景光 → 信号）：

$$
E' =
\begin{cases}
\sqrt{3E}, & 0 \le E \le \frac{1}{12} \\[6pt]
a \ln(12E - b) + c, & \frac{1}{12} < E \le 1
\end{cases}
$$

常数：

$$
a = 0.17883277,\quad
b = 0.28466892,\quad
c = 0.55991073
$$

HLG 还需要 OOTF（场景线性 → 显示光）：

$$
F_D = \alpha \, Y_S^{\gamma-1} E_S
$$

系统 gamma 与显示峰值有关：

$$
\gamma = 1.2 + 0.42 \log_{10}\left(\frac{L_W}{1000}\right)
$$

直觉：

- HLG 的 `1.0` 对应**显示峰值**，不是固定 10000 nits；
- 显示峰值不同，HLG 的绝对输出会不同；
- 系统 gamma 让不同峰值显示器看起来主观一致；
- 正确实现的 HLG 通常不需要额外 tone mapping，因为它本身是相对显示系统的；
- 在 1000-nit 显示上，75% 信号约为 **203 nits** 参考白；
- 在 400-nit 显示上，同样的 75% 信号约为 100 nits。

Apple 的 ImageIO 会把 HLG 解码到一组 EDR 值（Apple 的示例是 0.0–12.0，1.0 为参考白）。**具体范围由系统实现决定，不要假设所有 HLG 都固定 12×。**

### 6.3 PQ vs HLG

| | PQ | HLG |
|---|---|---|
| 亮度含义 | 绝对（0–10000 nits） | 相对（适配显示峰值） |
| 典型场景 | HDR10、流媒体、电影 | 广播、直播、兼容 SDR |
| 参考白 | 通常按 203 nits（BT.2408） | 随显示峰值变化 |
| 显示适配 | 常需 tone mapping/headroom | 系统 gamma 适配 |
| 元数据 | mastering display、MaxCLL/MaxFALL | 较少依赖静态元数据 |

### 6.4 HDR 元数据

视频 HDR 常见：

- **Mastering display metadata**：母版显示器的原色/白点/峰值；
- **MaxCLL / MaxFALL**：内容最大/平均亮度；
- **CICP**：原色、传递函数、矩阵、范围；
- **Dolby Vision**：动态逐场景元数据（专有）。

静态图片的元数据更碎片化：

- ImageIO/CGImage 提供 `contentHeadroom`；
- gain map 提供 base/alternate headroom；
- JXL 提供 `intensity_target`；
- EXR/Radiance 往往没有元数据，只能从像素统计推断。

**HDR10、Dolby Vision 是视频标准；HLG 是 BT.2100 的传递函数，也可用于静态图。它们都不是“所有 HDR 图片”的统称。** 静态图的 HDR 可能是 gain map、PQ/HLG、float EXR、RAW 等不同机制。

---

## 7. HDR 静态图、gain map 与格式

### 7.1 直接 HDR

有些格式直接保存 HDR 像素：

- **JXL**：PQ/HLG/线性/float，保留色彩空间；
- **AVIF/HEIC**：10/12-bit + CICP（PQ/HLG）+ 可选 gain map；
- **EXR/Radiance**：线性场景光，峰值可以远高于 1；
- **32-bit float TIFF**：线性/浮点数据，取决于写入方式；
- **RAW**：传感器高光余量，需要 RAW 管线。

直接 HDR 的好处是像素本身有高光；缺点是旧软件/旧设备可能不认识，显示成灰暗或裁切。

### 7.2 gain map：SDR 基础图 + 局部增益

为了兼容旧软件，很多手机 HDR 照片采用 **gain map**：

```text
基础图（通常是 SDR JPEG/HEIC）
        +
增益图（低分辨率，单通道或三通道）
        +
元数据（base/alternate headroom、gain min/max、gamma、offset）
        ↓
HDR 观看器：基础图 × 增益 → HDR
旧观看器：只显示基础图（SDR）
```

这就是“同一张 JPEG 既能在旧软件里正常显示，又能在 HDR 屏上恢复高光”的原因。

#### ISO 21496-1 的核心思想

ISO 21496-1（2025）标准化了 gain map 元数据与重建方法。概念公式（单通道，省略/合并部分 offset）：

$$
g = 2^{\,g_{\min} + (g_{\max}-g_{\min}) \cdot v^{1/\gamma}}
$$

$$
L_{\text{out}} = \max\left(0,\ (L_{\text{base}} + o_{\text{base}}) \cdot g - o_{\text{alt}}\right)
$$

其中：

- `v`：增益图像素归一化值 `0…1`；
- `g_min` / `g_max`：log2 增益范围；
- `gamma`：增益图编码 gamma；
- `o_base` / `o_alt`：基础/目标图的 offset，避免除零和保护暗部；
- `baseHeadroom` / `alternateHeadroom`：基础图与目标 HDR 图的 headroom（log2）。

显示能力不足时，规范还允许用权重把基础图和完整 HDR 混合。规范里用 `HDRCapacityMin` / `HDRCapacityMax` 等字段描述“增益从何时开始、到何时完全应用”；下面用 base/alternate headroom 写的是便于理解的简化形式：

$$
w = \operatorname{clamp}\left(
\frac{\log_2 H_{\text{display}} - \log_2 H_{\text{base}}}
     {\log_2 H_{\text{alternate}} - \log_2 H_{\text{base}}},
0, 1
\right)
$$

然后按权重应用增益。这样显示器 headroom 从 1× 增长到内容峰值时，过渡是连续的。**具体字段名和边界条件以 ISO 21496-1 / Ultra HDR 规范为准。**

#### 本项目怎么处理 gain map

`HDRViewer/Rendering/GainMapFusion.swift`：

- 从 ImageIO 的 `kCGImageAuxiliaryDataTypeISOGainMap`（或旧 `HDRGainMap`）读取 `HDRToneMap` 元数据；
- 解析 `BaseHeadroom` / `AlternateHeadroom` 和 `ChannelMetadata` 的 `GainMapMin` / `GainMapMax` / `Gamma` / offset；
- 用 `CIImage(contentsOf:options:[.auxiliaryHDRGainMap: true])` 取增益图；
- 用 `CIColorKernel` 在 GPU 上融合；增益图先缩放到基础图尺寸；
- 融合公式与本节的 `recovery` 一致；
- 融合后的内容 headroom 取 `2^{AlternateHeadroom}`；
- **本项目选择先重建完整 alternate（等价于 weight = 1），再在显示端 tone map**，而不是在 gain map 阶段按 display headroom 做混合；这样 gain map 只负责“还原目标 HDR”，显示适配统一交给后面的 shoulder；
- 默认开启自融合；失败时回退 ImageIO HDR 解码（`kCGImageSourceDecodeToHDR`）。

当前实现的一个细节：自融合 kernel 使用增益图的 `.r` 通道，并按单通道处理；三通道 gain map 的完整逐通道元数据尚未完全展开。这对常见单通道 gain map 足够，但遇到多通道元数据时应以 ImageIO 回退结果为准。

#### Ultra HDR（JPEG）

Ultra HDR 是“在普通 JPEG 里塞入 gain map + 元数据”的向后兼容格式：

- 基础图是普通 8-bit JPEG；
- 增益图是另一张 JPEG（通常低分辨率、8-bit）；
- 用 XMP/MPF/GContainer 组织；
- 旧软件只显示基础图；
- HDR 软件用基础图 + 增益图恢复 HDR；
- ISO 21496-1 是它的标准化元数据体系之一。

本项目对 JPEG 会先尝试 `libultrahdr`：

- 输出 `64bppRGBAHalfFloat` 线性 HDR；
- 设置 `max_display_boost = 16.0`；
- 从 `max_content_boost` 取 headroom；
- 根据 `cg` 标记映射到线性 sRGB / Display P3 / BT.2020；
- 失败则回退 ImageIO。

#### Apple HDR / HEIC

Apple 的 HDR 照片也用 gain map 思路（旧版是专用 `HDRGainMap`，新版 HEIC 走 ISO 21496-1）。旧版公式可以简化为：

```text
HDR = SDR × (1 + (headroom - 1) × gainMap)
```

它和 ISO 21496-1 的 log2 增益/offset 形式不同，不能混用字段。**按文件实际标记的格式选择解析器，不要在两套元数据之间猜字段。**

### 7.3 RAW：不是“HDR 文件”，而是传感器数据

RAW 文件保存的是传感器 CFA 数据（Bayer 等），不是最终 RGB：

1. 去马赛克（demosaic）；
2. 白平衡；
3. 去噪/锐化；
4. 色彩矩阵/相机 profile；
5. 色调曲线；
6. 输出到工作空间。

同一个 RAW 在不同软件里看起来不同，是因为上述步骤和相机 profile 不同。

本项目使用 `CIRAWFilter`：

- `extendedDynamicRangeAmount = 1.0`；
- `scaleFactor = 1.0`；
- `orientation = .up`，方向统一交给渲染器；
- 输出 16-bit 工作数据；
- **contentHeadroom 固定按 4.0 估计**，没有按实际高光统计。

4.0 是一个保守的经验值，不是 RAW 文件的“真实峰值”。如果某张 RAW 的高光余量更大/更小，HUD 的 headroom 只是近似。

### 7.4 格式与 HDR 机制总表

| 格式 | HDR 机制 | 优势 | 注意 |
|---|---|---|---|
| JPEG + Ultra HDR | SDR base + gain map | 兼容性极好，旧软件能看 | 依赖元数据/增益图；不是普通 8-bit HDR |
| HEIC/HEIF | 10-bit PQ/HLG、gain map、CICP | Apple 生态、文件小 | 解码器支持差异 |
| AVIF | 10/12-bit PQ/HLG、CICP、gain map | 开放、压缩好 | 旧软件/浏览器支持不一 |
| JPEG XL | PQ/HLG/float/ICC | 高压缩、高 bit depth、无损选项 | 解码器较少；本项目 libjxl |
| EXR | 线性 float | 真正场景线性、高动态范围 | 需要 tone mapping；文件大 |
| Radiance HDR | RGBE 线性 | 兼容老 HDR 工具 | 色度精度有限 |
| 32-bit float TIFF | 线性 float | 通用 TIFF 容器 | 元数据/色彩空间常不完整 |
| RAW | 传感器数据 | 最大后期空间 | 需要完整 RAW 管线；headroom 难精确 |
| PNG | 8/16-bit、ICC/CICP | 无损、Alpha | HDR 分发不常见；依赖 profile |

### 7.5 为什么缩略图通常不是 HDR？

本项目 `ThumbnailProvider` 用 ImageIO/Quick Look 生成 `CGImage`/`NSImage`：

- 胶片条和网格一次要显示很多张；
- HDR/EDR 纹理需要 `rgba16Float`、更多显存/带宽；
- 缩略图是导航，不是颜色关键内容；
- 旧缩略图缓存/Quick Look 也可能是 SDR。

因此：

- 网格/胶片条是 **SDR 缩略图**；
- 主预览才是 HDR/EDR；
- 缩略图和主图看起来不完全一致是预期行为，不是 bug。

---

## 8. Tone mapping 与显示映射

### 8.1 为什么需要 tone mapping？

内容峰值可能高于显示器当前 headroom：

- 内容 headroom 4.93×；
- 显示器 headroom 3.2×；
- 或者显示器只有 1.0×（SDR）。

直接裁切（clamp）会把高光变成一片死白，丢失细节；tone mapping 用一条曲线把高光压缩到可用范围，同时尽量保持中间调。

**tone mapping 不是色彩管理。** 色彩管理回答“这些数字是什么颜色”，tone mapping 回答“在有限亮度下怎样安排明暗”。

### 8.2 本项目的 shoulder

`ToneMapPipeline` 的 shader 用亮度域 shoulder：

```text
knee = 0.75 × displayHeadroom

if Y <= knee:
    Y' = Y
else:
    Y' = knee + (displayHeadroom - knee)
              × tanh((Y - knee) / (displayHeadroom - knee))

RGB' = RGB × (Y' / Y)
```

特点：

- `knee` 以下完全不变，保护中间调；
- 高光平滑滚降，不会硬裁切；
- 只对亮度做曲线，再按比例缩放 RGB，尽量保持色相；
- 如果对 R/G/B 分别做 shoulder，三个通道压缩比例不同，高光会偏色；
- `contentHeadroom <= 1.01` 时整个 tone mapping 跳过，SDR 内容原样输出；
- SDR 屏上 `displayHeadroom = 1.0`，HDR 高光被压到接近 1.0。

用一个例子感受：

- 内容 headroom `4.93`，显示 headroom `3.2`：knee = 2.4；4.93 的高光压到约 3.2；1.0 的参考白不变；
- 内容 headroom `4.93`，显示 headroom `1.0`（SDR）：knee = 0.75；1.0 会压到约 0.94，2.0 以上接近 1.0。也就是 HDR 图的“白”在 SDR 上略暗，换取高光层次；这是简化 shoulder 的取舍，不是严格的 BT.2390 参考映射。

### 8.3 为什么只做亮度，不做 RGB 分别压缩？

假设一个暖色高光 `(4.0, 2.0, 1.0)`：

- 按亮度压缩后整体乘同一个比例，色相/色度比例保持；
- 分别压缩 R/G/B，可能把 `(4,2,1)` 变成 `(2.5,2.0,1.0)`，颜色变黄/变白。

保持色相是 HDR tone mapping 的基本要求之一。

### 8.4 EDR 输出

本项目 `ImageViewController` 的 Metal layer：

```swift
layer.wantsExtendedDynamicRangeContent = true
layer.pixelFormat = .rgba16Float
layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
layer.maximumDrawableCount = 3
layer.displaySyncEnabled = true
```

约定：

- shader 写出的就是**线性 BT.2020**，允许 >1.0；
- `CAMetalLayer` **不会**自动帮你 tone map；tone mapping 必须在 shader 里完成；
- 系统会把线性 BT.2020 映射到实际面板；超出面板色域的颜色由 ColorSync 处理；
- 值超过当前 `displayHeadroom` 会被系统裁切，所以 tone mapping 要尽量把峰值压进范围；
- `CAMetalLayer` 与普通 `CALayer` 的 EDR 行为不同：后者可能由系统做自动 tone mapping，本项目需要自己控制，所以用 Metal。

### 8.5 显示器亮度变化时会发生什么？

- 参考白变化 → 1.0 的绝对 nits 变化；
- 面板峰值/功耗/环境适应 → 当前 headroom 变化；
- 项目重新取 `maximumExtendedDynamicRangeColorComponentValue`，更新 tone mapping，不需要重新解码；
- 同一张 HDR 图在亮度滑块变化时，高光压缩程度可能变化，这是 EDR 的正常行为。

### 8.6 为什么不把 SDR 内容“拉伸成 HDR”？

把 SDR 的 0…1 强行乘一个大系数，会让普通白纸、皮肤、UI 都超过参考白，出现 Apple 所说的“glowing bunny syndrome”：画面到处发光，高光反而不突出，观看者眼睛适应后整体显得更平。

正确做法：

- SDR 内容保持 0…1；
- 只有真正的高光/自发光/镜面反射进入 >1；
- HDR 的“亮”来自相对参考白的高光，而不是整体增益。

---

## 9. 本项目的完整管线

### 9.1 从文件夹到 `ImageItem`

```text
文件夹
  → FolderScanner（递归、跳过隐藏/package/符号链接）
  → FormatRegistry（ImageIO 支持的 UTI + JXL + RAW）
  → [ImageItem]
  → 目录树 / 胶片条 / 网格
```

`FormatRegistry` 不维护一份容易过期的扩展名白名单，而是从 `CGImageSourceCopyTypeIdentifiers()` 反推扩展名，再补充 JXL 和 RAW 扩展；SVG/PDF 被排除。

### 9.2 解码分支

`DecodePipeline.decode` 的顺序：

```text
.jxl ───────────────→ JXLImageDecoder（libjxl）
RAW 扩展名 ─────────→ RawImageDecoder（CIRAWFilter），失败回退 ImageIO
.jpg/.jpeg ─────────→ UltraHDRImageDecoder（libultrahdr），失败回退 ImageIO
其他 / 回退 ────────→ ImageIO HDR 解码
```

`DecodeCoordinator` 负责“用户实际怎么等图”：

- 连按方向键时只解码最后选中的一张（80ms 去抖）；
- 150ms 后才显示加载态，避免小图切换时闪一下；
- JXL 解码较慢，先请求 1600px 的 Quick Look 预览；
- 预读移动方向的 3 张，再带 1 张反方向；预取最多 2 路并发；
- 用户请求与预取共享在途去重，切换目录/清空时 generation 取消旧任务。

这解释了为什么快速翻图时不会同时解码整个目录，也解释了为什么大图/慢格式偶尔会先看到预览。

### 9.3 ImageIO HDR 路径

- 请求 `kCGImageSourceDecodeToHDR`，让 ImageIO 输出 HDR 像素；
- macOS 26+ 可附加 HDR 统计；
- 失败则退回不带 HDR 请求的普通解码；
- 读取 `CGImage.contentHeadroom`；
- float 容器（EXR/Radiance/float TIFF）如果 headroom 未知，用 `HeadroomEstimator` 统计峰值；
- 解析 gain map 元数据、EXIF、帧数、方向、位深、色彩空间；
- 返回 `LoadedImage`（`CIImage` 仍在文件色彩空间）。

### 9.4 JXL 路径

`JXLImageDecoder`：

- libjxl，最多 4 个 worker；
- 输出 `RGBAh`（half float）；
- 保留原文件 PQ/HLG/线性/sRGB 编码和 ICC；
- 根据 `intensity_target` 计算 HDR headroom：`target / 203`（上限 100）；
- 超过 8192 长边时按整数倍代理解码，避免 77MP 全尺寸缓冲；
- 动画帧有 1GB 预算，超出截断；
- 输出首帧 + `StaticFrameProvider`。

### 9.5 RAW / Ultra HDR

- RAW：`CIRAWFilter`，`extendedDynamicRangeAmount = 1.0`，方向设为 `.up`，headroom 4.0 经验值；
- Ultra HDR：`libultrahdr`，输出线性 half float，`max_display_boost = 16`，headroom 来自 `max_content_boost`；
- 失败/不识别时都回退 ImageIO，保证至少能显示。

### 9.6 gain map 自融合

- ImageIO 提供 ISO 21496-1 元数据；
- `CIImage(contentsOf:options:[.auxiliaryHDRGainMap:])` 提供增益图像素；
- `GainMapFusion.apply` 用 `CIColorKernel` 在 GPU 上融合；
- 结果 headroom 取 `2^{alternateHeadroom}`；
- 融合失败回退 ImageIO HDR 解码；
- 可在「调试 → Gain map 自融合」切换，用于对比。

### 9.7 色彩转换与纹理上传

`ImageRenderer.setImage`：

```text
文件色彩空间 CIImage
  → 方向处理（orientation）
  → 按最长边 8192 缩放
  → CIContext 转换到 extendedLinearITUR_2020
  → 写入 rgba16Float MTLTexture
  → 主线程替换 texture / imageSize / headroom
```

关键点：

- `CIContext` 的 working/output 都是 `extendedLinearITUR_2020`；
- 纹理值 1.0 = 内容 SDR 参考白，>1 = HDR 高光；
- 纹理创建和 `CIContext.render` 在串行后台队列，主线程不等待 GPU；
- 可取消 token 只允许最新一次上传落地；
- 上传和绘制使用独立 `MTLCommandQueue`，旧帧重绘不被上传阻塞；
- `onTextureReady` 回调触发重绘。

### 9.8 绘制与 tone mapping

`ImageRenderer.draw`：

- 根据 zoomMode 计算 fit/fill/actual 的缩放/偏移；
- 读取当前 `displayHeadroom` 和图像 `imageHeadroom`；
- 调用 `ToneMapPipeline.encode`；
- shader 采样纹理、做亮度域 shoulder、按比例缩放 RGB；
- 写入 `CAMetalLayer` 的 drawable；
- 系统合成到 EDR 显示。

### 9.9 缩略图与直方图

- `ThumbnailProvider`：ImageIO/Quick Look，SDR，NSCache 256MB + 磁盘缓存，4 路并发，同 key 合并；
- 网格/胶片条共享同一个 provider；
- 直方图在 192px 小图上异步计算，256 bins，线性 BT.2020，单位 EV（相对 SDR 白）；
- 直方图范围 `-8 … max(4, log2(contentHeadroom)+0.5)`；
- 1× 和内容 headroom 有标记；
- 直方图是相对亮度分布，不是绝对 nits。

### 9.10 HUD 与 inspector

HUD 显示：

- 内容 headroom；
- 当前显示 headroom / 潜在 headroom；
- 色彩空间、位深、帧数、Alpha、方向；
- 调试模式下显示 gain map 参数。

inspector 显示：

- 尺寸、位深、色彩空间、headroom；
- EXIF（仅 ImageIO 路径）；
- 文件信息；
- 直方图与 headroom 仪表。

这些数字是理解“为什么这张图看起来这样”的第一手线索。

### 9.11 日志怎么读

常见日志：

```text
[HDRViewer] decoded photo.jpg 4000x3000 depth=8 headroom=1.0 space=sRGB
[HDRViewer] texture 4000x3000 headroom=1.0
[HDRViewer] jxl image.jxl 8000x8000 depth=16 transfer=... intensity=1000 headroom=4.926
[HDRViewer] gain map fusion photo.heic base=0 alt=2 ... headroom=4.0
[HDRViewer] raw photo.dng 6000x4000 orientation=1
```

- `decoded ... headroom`：解码/估算出的内容峰值；
- `texture ... headroom`：实际进入渲染器的 headroom；
- `jxl ... intensity`：JXL 的目标显示亮度（nits）；
- `gain map fusion ... base/alt`：ISO 21496-1 的 log2 headroom；
- `raw ...`：RAW 路径和方向。

### 9.12 代码地图

| 概念 | 文件 |
|---|---|
| 格式发现 | `HDRViewer/Services/FormatRegistry.swift` |
| 解码分支 | `HDRViewer/Services/DecodePipeline.swift` |
| JXL | `HDRViewer/Services/JXLImageDecoder.swift` |
| RAW | `HDRViewer/Services/RawImageDecoder.swift` |
| Ultra HDR | `HDRViewer/Services/UltraHDRImageDecoder.swift` |
| float headroom | `HDRViewer/Services/HeadroomEstimator.swift` |
| gain map | `HDRViewer/Rendering/GainMapFusion.swift` |
| tone mapping | `HDRViewer/Rendering/ToneMapPipeline.swift` |
| 纹理/EDR | `HDRViewer/Rendering/ImageRenderer.swift` |
| 显示 headroom | `HDRViewer/UI/ImageViewController.swift` |
| 缩略图 | `HDRViewer/Services/ThumbnailProvider.swift` |
| 直方图 | `HDRViewer/UI/ImageViewController.swift`、`HistogramView.swift` |
| 元数据 | `HDRViewer/Model/ImageMetadata.swift` |
| 设计细节 | `HDR_VIEWER_DESIGN.md` |

### 9.13 本项目的边界

- RAW 的 content headroom 固定按 4.0 估计，不做逐张高光统计；
- 超过 8192 长边的 JXL 默认代理解码，1:1 查看会略软，可在设置切全尺寸；
- ImageIO 容器（JPEG/HEIC/WebP 等）仍按全尺寸解码；
- 网格和胶片条使用 SDR 缩略图，不是 HDR/EDR 缩略图；
- gain map 自融合当前主要按单通道处理，多通道元数据以 ImageIO 回退为准；
- 项目保留相对 headroom 关系，不做参考级绝对 nits 映射；
- 动画 JXL 有 1GB 帧预算，超出会截断；
- 格式支持由 ImageIO + libjxl + libultrahdr + CIRAWFilter 决定，不是“所有格式都支持”。

---

## 10. 新手常见问题（FAQ）

### Q1. “图像编码”到底是什么？

它至少包含压缩编码、样本表示、色彩编码、容器/元数据四层。日常说“这张图是什么编码”，可能是在问 JPEG/PNG/HEIC，也可能是在问 sRGB/PQ。先确认对方在说哪一层。

### Q2. 像素值 `255` 代表 255 nits 吗？

不是。`255` 只是 8-bit 码值的最大值。它先被归一化为 1.0，再经过传递函数、色彩空间、显示参考白/EDR 才变成 nits。sRGB 255 在 100-nit 参考白下约 100 nits；在 203-nit 参考白下约 203 nits；HDR 内容还要看 headroom。

### Q3. 为什么 sRGB 128 不是 50% 亮度？

因为 sRGB 是非线性编码。`128/255 ≈ 0.502` 经过逆 EOTF 后约 `0.216`，也就是 21.6% 线性光。人眼对暗部更敏感，非线性编码把更多码值分配给暗部，减少 banding。

### Q4. 10-bit 就是 HDR 吗？

不是。10-bit 只是量化精度更高。HDR 还需要 HDR 传递函数（PQ/HLG）、内容峰值/参考白和显示 headroom。10-bit SDR 也存在；8-bit PQ 也可能存在，只是容易 banding。

### Q5. 什么是 HDR？是“更亮”吗？

HDR 是更宽的亮度范围，核心是**高光可以比参考白更亮**，同时保留暗部。不是把整张图整体调亮。把 SDR 内容整体拉伸成 HDR 会产生不自然的“到处发光”。

### Q6. nits、headroom、EV 有什么区别？

- nits：绝对亮度单位 `cd/m²`；
- headroom：峰值相对参考白的倍数；
- EV/stop：以 2 为底的光量比，1 stop = 2×。
4× headroom = 2 stops；16× = 4 stops。

### Q7. 为什么 HDR 图在 SDR 屏上看起来和普通图差不多？

SDR 屏的 `displayHeadroom = 1.0`，HDR 高光会被 tone map 到 1.0 附近，所以不会有“亮到刺眼”的高光；但直方图、HUD 仍会显示内容 headroom >1。SDR 屏不是不能显示 HDR 图，只是显示不出高光余量。

### Q8. 为什么 HDR 截图/录屏看起来变平了？

屏幕截图/录屏通常输出 SDR，或者由系统做 tone mapping/clipping；EDR 值 >1 不一定会被原样保存。不同截图工具、macOS 版本、HDR 设置行为不同。

### Q9. 为什么 Finder、Preview、浏览器、这个 App 看起来不一样？

它们可能：

- 使用不同的色彩管理/ICC 处理；
- 对 HDR 的支持不同（gain map/PQ/HLG）；
- 使用不同的 tone mapping；
- 把无标签图假设成 sRGB；
- 在 SDR 窗口中裁切 HDR。

**没有“一个文件在所有 App 里逐像素完全一样”的保证。** 正确色彩管理只能尽量一致。

### Q10. 为什么图片发灰、发白或过饱和？

常见原因：

- PQ/HLG 被当成 sRGB（发灰、低对比）；
- 广色域图被当成 sRGB（过饱和/偏色）；
- 缺少 ICC/CICP，软件假设 sRGB；
- 双重转换或重复 gamma；
- HDR 高光被裁切/压缩；
- 显示器的色彩配置/参考模式不同。

### Q11. 什么是色域？BT.2020 一定比 sRGB 好吗？

色域是色彩空间能表示的颜色范围。BT.2020 比 P3/sRGB 大，但：

- 内容超出显示器色域时仍要 gamut mapping/裁切；
- 更大的色域不等于更好的显示；
- HDR（亮度）和广色域（颜色）是两件事。

### Q12. 为什么 JPEG 也能是 HDR？

普通 JPEG 是 8-bit SDR；Ultra HDR 在 JPEG 里额外放一张 gain map 和元数据：

- 旧软件只显示 SDR 基础图；
- HDR 软件用基础图 + 增益图恢复高光。

它不是“8-bit 像素直接表示 HDR”，而是“基础图 + 附加信息”。

### Q13. gain map 是“假 HDR”吗？

它恢复的是真实的额外高光信息，但精度/分辨率受基础图和增益图限制。它不是把 SDR 整体拉伸，而是局部乘性恢复；可以理解为一种向后兼容的 HDR 表达方式。

### Q14. PQ 和 HLG 有什么区别？

- PQ：绝对亮度，0–10000 nits，HDR10/流媒体常见；
- HLG：相对亮度，适配显示峰值，广播/兼容 SDR 常见；
- PQ 内容到不同显示器通常要 tone mapping；HLG 用系统 gamma/显示峰值适配。

### Q15. 为什么有的资料说 100 nits，有的说 203 nits？

100 nits 是常见的 SDR 参考白/Apple PQ→EDR 示例；203 nits 是 BT.2408 的 HDR 参考白（PQ 约 58%、HLG 1000-nit 时约 75%）。**本项目的 1.0 内容参考白按 203 归一化，显示侧 1.0 是系统 SDR 白。** 两者都是比例约定，不是所有设备的固定亮度。

### Q16. 为什么显示 headroom 会随亮度变化？

EDR headroom 是“峰值 / 当前参考白”。参考白降低，峰值相对更高，headroom 变大；参考白升高/接近峰值，headroom 变小。系统还可能因功耗、环境光、HDR 开关改变当前可用 headroom。

### Q17. 直方图里的 0 EV 是什么？

0 EV = 相对 SDR 参考白的 1.0 倍。+1 EV = 2×，+2 EV = 4×，+4 EV = 16×。它不是 nits；同样 +2 EV 在 100-nit 和 203-nit 参考白下对应的绝对 nits 不同。

### Q18. 为什么缩略图和主图颜色/亮度不同？

缩略图通常是 SDR（ImageIO/Quick Look），主预览是 HDR/EDR；缩略图也可能来自缓存、没有应用 gain map。导航用缩略图不需要逐像素匹配主图。

### Q19. 为什么 RAW 的 headroom 显示 4.0？

本项目对 RAW 没有做逐张高光统计，4.0 是保守的经验值。实际 RAW 高光余量因相机、曝光、ISO、后期设置而异。RAW 也不是“直接可显示”的格式，需要 demosaic/白平衡/色调处理。

### Q20. 为什么 JXL 大图放大到 1:1 有点软？

超过 8192 长边的 JXL 默认用整数倍代理解码（避免 77MP 全尺寸缓冲），100% 查看时相当于把代理图放大。可在设置里切「全尺寸」，代价是解码时间和内存。

### Q21. 为什么图片方向不对？

相机可能把方向写在 EXIF 里，而不是旋转像素。解码器/渲染器要应用 orientation。本项目在渲染前统一处理方向，RAW 也先设 `.up`，避免二次旋转。

### Q22. Alpha 会影响 HDR 亮度吗？

不会。Alpha 是覆盖度/透明度，不是亮度。HDR 高光看 RGB/线性值；Alpha 决定合成时背景透出多少。

### Q23. 为什么 tone mapping 会让高光“变灰”？

任何把高动态范围压进低 headroom 的曲线都会降低高光对比度。好的 tone mapping 尽量保护中间调、保持色相、只压高光；但 SDR 屏上的 HDR 图不可能同时保留全部高光层次和原始对比度。

### Q24. EDR 和 HDR 是一回事吗？

不完全。HDR 是内容/标准的宽泛概念；EDR 是 Apple 的 HDR 表示与渲染模型（相对参考白的扩展范围）。EDR 可以显示 HDR 内容，SDR 内容也可以放进 EDR 层（0…1 部分）。

### Q25. 为什么这个 App 用线性 BT.2020，而不是 P3 或 PQ？

- BT.2020 色域比 P3 大，适合作为统一工作空间；
- 线性空间适合融合/gain map/tone mapping；
- 输出用 `rgba16Float` + extended linear + EDR，是 Apple 推荐的静态 HDR 路径；
- 写 PQ 码值会把 tone mapping/合成复杂度提高，且不适合所有图层。

### Q26. 为什么在明亮房间里 HDR 反而不刺眼/显得更平？

HDR 的观感不只由文件决定，还取决于：

- 环境光和你眼睛的适应状态；
- 显示器当前参考白和 EDR headroom；
- 系统根据环境光做的自适应；
- 内容本身高光区域的大小。

在明亮环境里，眼睛适应了更亮的环境，屏幕的相对对比会下降；系统也可能降低参考白/headroom。这不是文件“失效”，而是观看条件和 EDR 自适应在起作用。

### Q27. 为什么同一张 HDR 图在另一块屏上更暗或更亮？

因为显示链路在变：

- 参考白不同（1.0 对应多少 nits）；
- 当前 headroom 不同；
- 面板峰值、黑位、局部调光不同；
- 系统的 tone mapping/EDR 策略不同；
- 屏幕色彩配置/参考模式不同。

HDR 文件保存的是“相对/绝对亮度意图”，不是“每个显示器都相同的最终光子数”。

---

## 11. 可以自己做的实验

1. **看 sRGB 曲线**：用图像工具生成 0…255 灰阶，观察 128 看起来并不是“中间亮度”；用取色器看线性值。
2. **看 headroom**：打开 HUD，换 SDR/HDR 屏、调亮度、开关 HDR/省电模式，观察 display headroom 变化，图像高光压缩程度变化。
3. **比较 gain map**：打开 iPhone HEIC/Ultra HDR，切换「调试 → Gain map 自融合」，对比 HDR 高光和 SDR 基础图。
4. **看 EXR**：打开一个线性 EXR，观察直方图 >0 EV 的高光；切到 SDR 屏/低 headroom，观察 tone mapping。
5. **改色彩配置**：把同一张图分别保存为 sRGB、Display P3、无标签，比较颜色；注意不要用不支持色彩管理的工具下结论。
6. **看大图代理**：打开超大 JXL，切换「大图解码」代理/全尺寸，比较 1:1 细节和内存。
7. **截图测试**：对 HDR 图截图/录屏，比较截图和屏幕；理解 EDR 捕获限制。
8. **渐变 banding**：生成 8-bit 与 10-bit 渐变，观察天空/暗部色带；理解位深与 dithering。

---

## 12. 常见误解速查

| 误解 | 更准确的说法 |
|---|---|
| 255 就是 255 nits | 255 是码值；nits 由传递函数、参考白、显示 headroom 决定 |
| sRGB 128 是 50% 亮度 | 约 21.6% 线性光 |
| 10-bit 就是 HDR | 位深只是精度；HDR 还看传递函数/峰值/显示 headroom |
| 16-bit 一定比 8-bit HDR | 位深≠动态范围；16-bit SDR 仍是 SDR |
| HDR 就是把画面整体调亮 | HDR 是扩展高光范围；SDR 内容不应被整体拉伸 |
| 广色域就是 HDR | 色域和亮度范围是两件事 |
| PQ 1.0 在屏幕上一定 10000 nits | 1.0 是信号上限；实际显示由设备/tone mapping 决定 |
| HLG 一定需要 tone mapping | 正确实现的 HLG 通常用系统 gamma 适配；不一定额外 tone map |
| gain map 是假 HDR | 它恢复局部高光，是向后兼容的真实 HDR 表达 |
| JPEG 不可能 HDR | Ultra HDR 用基础 JPEG + gain map |
| ICC 就是 gamma | ICC 可以包含矩阵/LUT/曲线/渲染意图 |
| 截图应该和屏幕完全一样 | EDR 截图/录屏常被 tone map 或裁切 |
| 缩略图应该和主图一样 | 缩略图通常是 SDR 导航图 |
| RAW 是“未压缩的 RGB” | RAW 是传感器 CFA 数据，需要完整处理 |
| tone mapping 只是裁切 | 好的 tone mapping 是平滑压缩，不是硬 clamp |

---

## 13. 术语表

| 术语 | 含义 |
|---|---|
| **SDR** | 标准动态范围；传统 0…1 显示范围 |
| **HDR** | 高动态范围；比 SDR 更宽的亮度范围 |
| **EDR** | Apple 的 Extended Dynamic Range；1.0 = 当前 SDR 参考白，允许 >1 |
| **nits / cd/m²** | 亮度单位 |
| **headroom** | 峰值相对参考白的倍数 |
| **contentHeadroom** | 内容峰值 / 内容参考白 |
| **displayHeadroom** | 显示当前峰值 / 显示参考白 |
| **reference white** | 参考白；SDR 内容 1.0 对应的白 |
| **transfer function** | 码值与线性光之间的映射 |
| **EOTF / OETF** | 电光/光电传递函数 |
| **PQ** | SMPTE ST 2084 感知量化，绝对亮度 0–10000 nits |
| **HLG** | Hybrid Log-Gamma，相对/广播 HDR |
| **OOTF** | 光光传递函数，HLG 用于场景光→显示光 |
| **gamma** | 幂次曲线；可能指编码/显示/系统 gamma |
| **linear light** | 线性光；可相加、可乘比例 |
| **luminance (Y)** | 亮度，线性 RGB 的加权和 |
| **primaries** | 原色坐标 |
| **white point** | 白点，例如 D65 |
| **gamut** | 色域，原色围成的颜色范围 |
| **ICC** | 国际色彩联盟标准 profile，映射设备值到 PCS |
| **CICP / NCLX** | 紧凑的色彩编码元数据（原色/传递/矩阵/范围） |
| **PCS** | ICC 的 Profile Connection Space（XYZ/Lab） |
| **gamut mapping** | 把超出目标色域的颜色映射进目标色域 |
| **tone mapping** | 把内容亮度范围映射到显示 headroom |
| **gain map** | 基础图之外的局部增益图，用于恢复 HDR |
| **base / alternate** | gain map 的基础图（通常 SDR）和目标 HDR 图 |
| **ISO 21496-1** | gain map 元数据与转换的国际标准 |
| **Ultra HDR** | JPEG + gain map 的向后兼容 HDR 格式 |
| **bit depth** | 每个样本的量化位数 |
| **quantization** | 量化；有限层级带来的误差 |
| **banding** | 渐变上的色带/断层 |
| **dithering** | 用噪声打散量化边界 |
| **chroma subsampling** | 色度子采样，例如 4:2:0 |
| **alpha** | 透明度/覆盖度 |
| **scene-referred** | 场景参考，数值描述场景光 |
| **display-referred** | 显示参考，数值描述显示光 |
| **mastering display** | 母版监看显示器 |
| **MaxCLL / MaxFALL** | 内容最大/平均亮度元数据 |
| **texture** | GPU 纹理；本项目是 `rgba16Float` |
| **tone mapping shoulder** | 高光滚降曲线 |

---

## 14. 参考资料

以下资料用于核对标准/API 行为；本文中的项目细节以当前代码为准。

### Apple

- [Explore HDR rendering with EDR (WWDC21)](https://developer.apple.com/videos/play/wwdc2021/10161/) — EDR 参考白、headroom、PQ/HLG/EDR 的直观解释。
- [Performing your own tone mapping](https://developer.apple.com/documentation/metal/performing-your-own-tone-mapping) — EDR 像素值、参考白、headroom 和 tone mapping 责任。
- [Displaying HDR content in a Metal layer](https://developer.apple.com/documentation/metal/displaying-hdr-content-in-a-metal-layer) — EDR、display-referred、显示技术选择。
- [Using color spaces to display HDR content](https://developer.apple.com/documentation/metal/using-color-spaces-to-display-hdr-content) — PQ/BT.2020 色彩空间与 Metal layer。
- [maximumExtendedDynamicRangeColorComponentValue](https://developer.apple.com/documentation/appkit/nsscreen/maximumextendeddynamicrangecolorcomponentvalue) — 当前 EDR 上限。
- [CGImage.contentHeadroom](https://developer.apple.com/documentation/coregraphics/cgimage/contentheadroom) / [CIImage.contentHeadroom](https://developer.apple.com/documentation/coreimage/ciimage/contentheadroom) — 内容 headroom。
- [kCGImageSourceDecodeToHDR](https://developer.apple.com/documentation/imageio/kcgimagesourcedecodetohdr) — ImageIO HDR 解码请求。
- [Applying Apple HDR effect to your photos](https://developer.apple.com/documentation/appkit/applying-apple-hdr-effect-to-your-photos) — Apple gain map 的旧版公式与 headroom。

### 标准与规范

- [ITU-R BT.2100](https://www.itu.int/rec/R-REC-BT.2100) — PQ/HLG HDR 电视参数。
- [ITU-R BT.2408](https://www.itu.int/rec/R-REC-BT.2408) — HDR 制作实践；203 nits HDR reference white 的背景。
- [ITU-R BT.2020](https://www.itu.int/rec/R-REC-BT.2020) — UHD/BT.2020 参数。
- [SMPTE ST 2084](https://pub.smpte.org/latest/st2084/st2084-2014.pdf) — PQ EOTF。
- [BBC R&D: Hybrid Log-Gamma and Displayed Light](https://downloads.bbc.co.uk/rd/pubs/papers/HDR/BBC_HDRTV_HLG_and_Displayed_Light.pdf) — HLG、203 nits 参考白、显示适配。
- [ISO 21496-1:2025](https://www.iso.org/standard/86775.html) — gain map 元数据与动态范围转换。
- [Android Ultra HDR Image Format v1.1](https://developer.android.com/media/platform/hdr-image-format) — Ultra HDR 的 gain map 公式、兼容性、ISO 21496-1。
- [libultrahdr](https://github.com/google/libultrahdr) — Ultra HDR 参考编解码库。
- [AV1 Image File Format (AVIF)](https://aomediacodec.github.io/av1-avif/v1.1.0.html) — AVIF/HEIF 结构。
- [JPEG XL](https://jpeg.org/jpegxl/) — JPEG XL 标准与特性。
- [PNG Specification (Third Edition)](https://www.w3.org/TR/png-3/) — PNG 容器、ICC/cICP/16-bit。
- [ICC specifications](https://www.color.org/icc_specs2/) — ICC profile。
- [Nayuki: sRGB transform library](https://www.nayuki.io/page/srgb-transform-library) — sRGB 分段公式与 0.5≈21.4% 的例子。
- [Emby: Perceptual Quantizer (PQ)](https://emby.media/learn/articles/video/color-standards/transfer-functions/Transfer-Function-PQ.html) — PQ 常数、10-bit 码值与 nits 示例。

### 项目文档

- [`HDR_VIEWER_DESIGN.md`](HDR_VIEWER_DESIGN.md) — 本项目的色彩管线、EDR、格式矩阵、tone mapping 与实现进展。
- `HDRViewer/Services/DecodePipeline.swift`、`JXLImageDecoder.swift`、`RawImageDecoder.swift`、`UltraHDRImageDecoder.swift`、`HeadroomEstimator.swift`
- `HDRViewer/Rendering/GainMapFusion.swift`、`ToneMapPipeline.swift`、`ImageRenderer.swift`
- `HDRViewer/UI/ImageViewController.swift`、`HistogramView.swift`
- `HDRViewer/Services/ThumbnailProvider.swift`

---

## 附录 A：公式速查

### sRGB 逆 EOTF

```text
V <= 0.04045:  L = V / 12.92
V >  0.04045:  L = ((V + 0.055) / 1.055)^2.4
```

### sRGB EOTF

```text
L <= 0.0031308:  V = 12.92 L
L >  0.0031308:  V = 1.055 L^(1/2.4) - 0.055
```

### PQ EOTF

```text
m1 = 2610/16384
m2 = 2523/32
c1 = 3424/4096
c2 = 2413/128
c3 = 2392/128

p = E'^(1/m2)
L = 10000 * (max(p - c1, 0) / (c2 - c3 p))^(1/m1)
```

### HLG OETF

```text
E' = sqrt(3E)                         0 <= E <= 1/12
E' = a ln(12E - b) + c                1/12 < E <= 1

a = 0.17883277
b = 0.28466892
c = 0.55991073
```

### 本项目 tone mapping

```text
knee = 0.75 * displayHeadroom

Y' = Y                                       Y <= knee
Y' = knee + (H - knee) * tanh((Y-knee)/(H-knee))  Y > knee
RGB' = RGB * (Y'/Y)
```

### gain map（ISO 21496-1 风格）

```text
recovery = 2^(gainMin + (gainMax - gainMin) * clamp(gain,0,1)^(1/gamma))
out = max(0, (base + baseOffset) * recovery - alternateOffset)
```

### headroom

```text
stops = log2(headroom)
4x = 2 stops
16x = 4 stops
contentHeadroom = contentPeak / contentReferenceWhite
displayHeadroom = displayPeak / displayReferenceWhite
```

---

## 附录 B：一句话版本

- **码值是语言，色彩空间是语法，传递函数是发音规则，显示器是最终说话的人。**
- **sRGB 0.5 不是 50% 光；PQ 0.5 不是 50% 亮度；255 不是 nits。**
- **HDR 不是整体变亮，而是高光相对参考白有更多余量。**
- **headroom 是比例，不是 nits；绝对亮度还取决于参考白和显示设置。**
- **gain map 让一张图同时拥有 SDR 兼容性和 HDR 高光。**
- **tone mapping 不是色彩管理，它只决定有限亮度下如何安排明暗。**
- **截图/其他 App 看起来不同，不一定是图坏了，可能只是色彩管理/HDR 能力不同。**

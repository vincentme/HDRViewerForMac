# 从像素到光子：图像编码、色彩管理与 HDR 入门

> 以 **HDRViewer for Mac** 的实现为案例，解释文件里的数字如何变成屏幕上的光。
>
> 不要求数学基础，带公式的段落可以跳过。标准与 API 行为以文末参考资料为准，项目细节以代码为准。

| 部分 | 章节 |
|---|---|
| **概念** | 0 一条链路 · 1 编码的四个层次 · 2 位深 · 3 传递函数 · 4 色彩管理 |
| **HDR** | 5 动态范围与 EDR · 6 PQ 与 HLG · 7 gain map 与格式 · 8 tone mapping |
| **实践** | 9 管线 · 10 排错 · 11 FAQ · 12 实验 · 13 速查 · 14 参考 |

---

## 0. 一条链路，四个问题

### 三句话

1. **文件里的整数不是光。** `128`、`255` 只是某种编码下的样本值，必须结合位深、传递函数、原色、白点和元数据才有意义。
2. **码值不是线性亮度。** sRGB 的 `128/255` 只有白色的 **21.6%** 亮度；PQ 的 `0.5` 则约 **92 nits** 绝对亮度。
3. **显示器发出多少光，取决于“参考白 × 当前 headroom × 内容如何被映射”。** 同一张图在 SDR 屏、HDR 屏、不同亮度和不同 App 里看起来不同，往往是正常的。

```text
真实场景的光
   │ 相机 / 渲染器 / 编码器
   ▼
文件：压缩码流 + 像素样本 + 色彩编码 + 元数据
   │ 解码器
   ▼
内存：像素样本 + 色彩空间标签（sRGB / P3 / PQ / HLG / 线性 …）
   │ 色彩管理：逆传递函数 → 线性光 → 原色转换
   ▼
线性工作空间：BT.2020 线性，允许 > 1.0
   │ tone mapping：把内容峰值适配到显示 headroom
   ▼
显示值：0 … displayHeadroom（EDR）
   │ 系统合成器 + 显示器
   ▼
光子：nits（cd/m²）
```

### 三个词

- **码值（code value）**：某个通道的样本值，例如 8-bit 的 `0…255`。
- **线性值（linear value）**：码值经逆传递函数后的光强比例；线性空间里 `2.0` 才是 `1.0` 的两倍光。
- **亮度（luminance）**：显示器实际发出的光，单位 `cd/m²`，口语叫 nits。

### 四个问题

拿到任何一张图，先问：**码值是什么范围？传递函数是哪一个？原色与白点是什么？显示端有多少 headroom？** 这四个答案基本决定了它该看起来是什么样，也决定了排查问题时该怀疑哪一层。

---

## 1. 编码的四个层次

“编码”在图像领域至少有四层，很多争论其实是在说不同的层。

| 层次 | 回答的问题 | 例子 |
|---|---|---|
| 压缩编码 | 像素怎样变成更小的字节流？ | JPEG 的 DCT、PNG 的 DEFLATE、HEVC、AV1、JPEG XL |
| 样本表示 | 每个像素怎样存？ | 8/10/16-bit、RGB/YCbCr、4:2:0、Alpha |
| 色彩编码 | 这些数字代表什么颜色/光？ | sRGB、Display P3、BT.2020、PQ、HLG、ICC、CICP |
| 容器与元数据 | 文件怎样组织？ | JPEG/JFIF、PNG、HEIF、AVIF、JXL、EXIF 方向、gain map |

### 1.1 数字本身没有颜色

图像文件像乐谱：符号不是声音，要由乐器、演奏法和场地才变成声音；文件里的数字也要经解码器、色彩管理、tone mapping 和显示器才变成光。

同一组 RGB 数字，在 sRGB 里是中红色，在 Display P3 里更饱和，在 BT.2020 里又是另一种颜色；如果这组数字其实是 PQ 编码却被当作 sRGB 解释，画面会变灰、变平。**数字本身没有颜色，色彩空间才赋予它颜色。**

### 1.2 压缩码流 ≠ 像素码值

JPEG 的流程是 RGB → YCbCr → 8×8 DCT → 量化高频系数（主要的有损步骤）→ 熵编码。压缩码流里的数字是 DCT 系数、量化表、霍夫曼码，不是像素亮度；解码之后才得到 RGB/YCbCr 码值。

- **有损**：JPEG、HEIC、AVIF、JXL 有损模式。解码结果只是近似，反复保存会累积损失。
- **无损**：PNG、JXL 无损模式、TIFF 无压缩/LZW。样本值可精确还原，但色彩管理仍会改变显示结果。
- **RAW**：不是“无损 JPEG”，而是传感器原始数据，必须经 demosaic、白平衡、去噪、色调曲线才有照片的样子。

### 1.3 解码器不决定亮度

解码器负责：解析容器 → 解压缩 → 处理位深/通道/子采样/Alpha → 读取方向、ICC/CICP、gain map、HDR 元数据 → 交给色彩管理与渲染器。**“最终看起来多亮”不由解码器决定**，而由色彩管理与显示映射决定。

---

## 2. 像素、码值与位深

**像素**是图像上的一个位置，**通道**是该位置上的一个分量（R/G/B/A 或 Y/Cb/Cr），**样本**是某通道在该位置的数值。

### 2.1 范围与归一化

8-bit 全范围 RGB 每通道 `0…255`，10-bit 全范围 `0…1023`。但位深只说明量化层级，实际范围还取决于 **range**：视频常用的窄范围里，$Y'$ 名义为 `64…940`，$C_b/C_r$ 为 `64…960`。

```text
8-bit 全范围：       0…255   → 0.0…1.0    （value / 255）
10-bit 全范围：      0…1023  → 0.0…1.0    （value / 1023）
10-bit 窄范围 Y'：   64…940  → 0.0…1.0    （(value - 64) / 876）
10-bit 窄范围色度：  64…960  → -0.5…+0.5  （(value - 512) / 896）
```

差别来自信号的含义，不是随意约定：

- **亮度是无符号的**，`64…940` 按等间隔映射到 `0…1`，分母是名义跨度 `876`，不是位深上限 `1023`。
- **色度是有符号的偏差量**，中性点是 `512`，所以先减 `512` 再除以跨度 `896`，得到 `-0.5…+0.5`。中性灰的色度偏差为 0（码值 `512`），但亮度 $Y'$ 仍随灰度变化——三者不是三个相同的绝对值。
- `0…3`、`1020…1023` 等保留码与超出 `64…940` 的超黑/超白值是合法信号（滤波过冲、legal 扩展），是否裁剪取决于规范与处理目的。
- 静态图片（HEIC/AVIF/JXL）通常用全范围 RGB/YCbCr，但仍以文件元数据为准。

归一化后 `1.0` 表示“该编码方式下的参考白”，**既不是 1 nit，也不是显示器最大亮度**。

### 2.2 位深与精度

| 位深 | 每通道整数层级 | 典型用途 |
|---|---:|---|
| 8-bit | 256 | SDR JPEG/PNG/网页、普通截图 |
| 10-bit | 1024 | HDR 视频、HEIC/AVIF HDR、减少渐变断层 |
| 12-bit | 4096 | 高端视频/采集 |
| 16-bit | 65536 | 16-bit PNG/TIFF、专业图像处理 |
| 16-bit float | 约 3 位十进制有效数字，指数范围很大 | GPU 纹理、HDR 中间缓冲 |
| 32-bit float | 约 7 位十进制有效数字 | EXR、线性合成、渲染 |

**位深 ≠ 动态范围。**

- 10-bit **不代表** HDR：它只说明量化更细，10-bit SDR 也存在。
- 8-bit **也可以**编码 PQ，只是暗部与亮部更容易 banding。
- 16-bit 整数 **不代表** HDR：传递函数和显示范围仍是 SDR 时，它只是更精细的 SDR。
- 决定 HDR 的是：**传递函数、内容峰值/参考白、显示 headroom 与显示链路**。

**为什么 10-bit 对 PQ 够用？** PQ 不是按物理光均分码值，而是按人眼对比敏感度分配：暗部每个码值对应的 nits 变化很小、亮部很大。所以 10-bit PQ 能覆盖 `0…10000 nits` 的常用范围而不在暗部碎掉；同样 10-bit 若改存线性光，暗部早就断层了。

**`rgba16Float` 是浮点，不是“更细的整数”。** 16 位半精度 = 1 位符号 + 5 位指数 + 10 位尾数，相对精度 $2^{-11}\approx0.05\%$：`1.0` 附近绝对步长约 `0.001`，`0.0001` 附近约 `1e-7`，暗部相对精度反而更好。代价是动态上限只有 `65504`，做曝光放大或累加时要小心溢出成 `inf`。本项目纹理用 `rgba16Float`，工作空间 `extendedLinearITUR_2020`：`1.0` = 内容 SDR 参考白；**不能用 `rgba16Unorm`**，它把值锁在 0…1，HDR 高光直接丢失。

### 2.3 量化、banding 与抖动

把连续的光量化成有限层级必然产生误差，在平滑渐变上表现为一圈圈色带，即 **banding**。提高位深可以减少；输出到较低位深时加轻微 **dithering**，用噪声打散量化边界，把“硬台阶”换成不易察觉的颗粒；有损压缩、色域转换、tone mapping 都可能放大 banding——它们都在重排码值。

### 2.4 子采样与 Alpha

- **色度子采样**（如 4:2:0）：人眼对色度细节不如亮度敏感，所以亮度全分辨率、两个色度分量各减半。它不是“亮度减半”，也不是 HDR 的必要条件。
- **Alpha**：透明度/覆盖度，不是亮度。Alpha 为 0 表示完全透明，与 HDR 高光无关。

---

## 3. 传递函数与线性光

### 3.1 光可以相加，感知不能

两盏同样的灯叠加，光量翻倍；把线性值乘 2，才是亮度翻倍。但人眼对暗部变化更敏感，直接把线性光量化成 8-bit 会让暗部严重 banding，所以图像通常存储**非线性编码值**：

```text
码值 --EOTF / 解码传递函数--> 线性光 --显示设备/光学--> 人眼感知
```

- **OETF**（光电传递函数）：光 → 信号，编码端常用。
- **EOTF**（电光传递函数）：信号 → 光，显示端常用。
- 日常说的“gamma”可能指编码 gamma、显示 gamma 或系统 gamma，含义并不相同。

### 3.2 sRGB：最熟悉的非线性曲线

sRGB 的 EOTF（码值 → 线性光）：

$$
L =
\begin{cases}
\dfrac{V}{12.92}, & 0 \le V \le 0.04045 \\[6pt]
\left(\dfrac{V+0.055}{1.055}\right)^{2.4}, & 0.04045 < V \le 1
\end{cases}
$$

其中 `V` 是归一化 sRGB 信号，`L` 是线性光比例。

**为什么暗部是一段直线？** 幂函数在 0 附近斜率趋于无穷，会把近黑噪声和量化误差放大得极不均匀；线性段把最大斜率限制在 `12.92`，同时保证编解码严格互逆（`0.04045 / 12.92 = 0.0031308` 正是逆变换的阈值）。

| sRGB 码值（8-bit） | 归一化 | 线性光 | 相对白 |
|---:|---:|---:|---:|
| 0 | 0.000 | 0.000 | 0% |
| 32 | 0.125 | 0.0144 | 1.44% |
| 64 | 0.251 | 0.0513 | 5.13% |
| 118 | 0.463 | 0.181 | 18.1% |
| 128 | 0.502 | 0.216 | 21.6% |
| 186 | 0.729 | 0.491 | 49.1% |
| 255 | 1.000 | 1.000 | 100% |

由此得到几个反直觉结论：**sRGB 128 不是“50% 亮度”而是 21.6%**；18% 灰卡约在码值 **118**；线性域的中点 0.5 对应码值约 **186**。

### 3.3 为什么必须在线性光里处理

缩放亮度/曝光、模糊与辉光、加法混合与光照累积、tone mapping、gain map 融合、计算亮度与色域矩阵——这些操作只在正确的线性空间里才有物理意义。在 sRGB 编码值上做，暗部与高光的比例会错，模糊会变脏，色相会漂移。

### 3.4 亮度相关的四个词

- **亮度（luminance）**：单位面积、单位立体角的光，单位 `cd/m²`（nits）。“峰值 1000 nits”说的是它。
- **明度（lightness）**：人眼对亮度的感知，不是线性比例。
- **照度（illuminance）**：环境光落在表面上的光，单位 lux。
- **光通量（flux）**：光源总输出，单位 lumen。

同一块屏在暗房里显得更亮，是眼睛适应环境，不是屏幕变亮了。

### 3.5 线性 RGB 的亮度

BT.2020 权重（本项目 tone mapping 使用）：

$$
Y = 0.2627R + 0.6780G + 0.0593B
$$

BT.709/sRGB 常见权重：

$$
Y = 0.2126R + 0.7152G + 0.0722B
$$

绿色贡献最大，蓝色最小。注意 `Y` 只是亮度这一维，色度信息仍由 RGB 之间的差异承载——所以 tone mapping 只压 `Y`、再按比例缩放 RGB，就能在压缩动态范围的同时保住色相。

### 3.6 从码值到 nits：一个完整例子

8-bit sRGB 码值 `128`，显示器 SDR 参考白 100 nits：

```text
128 / 255 = 0.502
sRGB EOTF → 0.216
0.216 × 100 nits = 21.6 nits
```

参考白为 203 nits 时：`0.216 × 203 ≈ 43.8 nits`。**同一个码值，实际 nits 随参考白/亮度设置变化**，所以“255 等于多少 nits”没有唯一答案。

PQ 内容则自带绝对亮度含义：PQ `0.5` ≈ 92 nits，`0.508` ≈ 100 nits，`0.581` ≈ 203 nits（详见 6.1）。但它在具体显示器上仍会被 tone mapping 与 headroom 适配，不保证屏幕上正好是那个 nits。

---

## 4. 色彩空间与色彩管理

### 4.1 一个色彩空间由什么组成

1. **原色（primaries）**：R/G/B 在 CIE 色度图上的坐标；
2. **白点（white point）**：例如 D65；
3. **传递函数**：sRGB 曲线、PQ、HLG、线性；
4. **范围（range）**：全/窄范围、是否允许扩展值。

**色域（gamut）**只是原色围成的三角形，不能单独描述一个色彩空间。同一个色彩空间还可以是“相同原色、不同传递函数”——Display P3 就是 P3 原色 + sRGB 曲线。

### 4.2 sRGB、Display P3、BT.2020

| 空间 | 原色 | 白点 | 传递函数 | 典型用途 |
|---|---|---|---|---|
| sRGB | Rec.709 原色 | D65 | sRGB 分段曲线 | Web、普通 SDR 图片、UI |
| Display P3 | P3 原色 | D65 | sRGB 曲线 | Apple 设备广色域 SDR、HDR 容器基底 |
| BT.2020 | 更宽的原色 | D65 | PQ / HLG / 线性等 | UHD/HDR 视频、HDR 工作空间 |

大致包含关系：**BT.2020 ⊃ Display P3 ⊃ sRGB**。但“更大”不等于“更好”，而且覆盖率数字很容易被误读：

- 按 CIE 1931 xy 的三角形面积算，BT.2020 约为 sRGB 的 1.9 倍、P3 约为 1.35 倍；
- 换成更均匀的 u′v′ 色度图或按“覆盖可见色域的比例”统计，数值就完全不同；
- 更关键的是内容与显示器的交集：内容超出显示器色域时仍要做 gamut mapping 或裁切。

> **HDR 与广色域是两件事。** HDR 扩展**亮度范围**，广色域扩展**颜色范围**，两者常同时出现（BT.2020 + PQ）但概念不同。sRGB 原色 + PQ 的 HDR 内容色彩并不比 sRGB 广；BT.2020 原色 + SDR 曲线的内容颜色更广但没有高动态范围。

### 4.3 ICC 与 CICP/NCLX

| 方式 | 内容 | 场景 |
|---|---|---|
| ICC Profile | 二进制描述文件，可含矩阵、曲线、LUT、渲染意图，把设备值映射到与设备无关的 **PCS**（通常 XYZ/Lab） | 复杂输入/输出设备、印刷、专业色彩 |
| CICP / NCLX | 几个枚举值：原色、传递函数、矩阵系数、范围 | HEIF/AVIF/视频，紧凑但表达力弱于 ICC LUT |

- **ICC 不只是一种曲线。** 它可以是矩阵+曲线，也可以是三维 LUT，还带 **rendering intent**：相对色度保持白点、把超色域颜色裁掉；感知意图整体压缩以保留颜色之间的关系。选错意图，广色域图会显得平或艳。
- **PCS 固定为 D50。** D65 的内容进出 PCS 时要做色适应（如 Bradford 变换），这就是流程里“色适应”这一步的来源；手写矩阵时漏掉它，白色会偏冷或偏黄。
- **CICP** = Coding-Independent Code Points；`NCLX` 是 ISO/IEC 14496-12 的颜色信息盒。
- 文件既无 ICC 也无 CICP 时，软件通常**假设 sRGB**——普通图没问题，专业/HDR 图会出错。

### 4.4 色彩管理在做什么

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

目标是**在不同设备上尽量保持颜色外观一致**，同时受设备色域、亮度和观看环境限制。它不是“把颜色调好看”的滤镜，而是在解释数字的含义。

### 4.5 色域外与负值

sRGB/P3 线性值转到 BT.2020 时，分量可能 `< 0`（超出目标色域）或 `> 1`（高光/扩展范围）。`extendedLinearITUR_2020` 允许这两种情况，`rgba16Float` 也存得下。**过早 clamp 到 `[0,1]` 会永久丢失色域与高光信息**，最终如何压缩/裁切应交给显示色域与 tone mapping 决定。

### 4.6 双重转换：最常见的颜色 bug

1. ImageIO 已按 BT.2020 标记，又手动乘了一次 BT.2020 矩阵；
2. 把 PQ 码值当线性值，再做矩阵；
3. 在 sRGB 编码值上做线性混合；
4. 把 Display P3 数值当 sRGB 显示（颜色变淡或变艳）；
5. 先 clamp 到 `[0,1]`，再做 HDR tone mapping。

规则：**每层只做一次转换，并明确记录当前数据处于哪个色彩空间。**

### 4.7 本项目的选择

- `DecodePipeline` 返回的 `CIImage` **仍处于文件声明的色彩空间**（sRGB/P3/PQ/HLG/线性等）；
- `ToneMapPipeline` 的 `CIContext` 以 `extendedLinearITUR_2020` 作为工作/输出空间，由 Core Image 完成输入空间到线性 BT.2020 的转换；
- 不在 Swift 里对未知 ICC 手写 3×3 矩阵，也不猜 rendering intent；
- shader 写出线性 BT.2020，`CAMetalLayer.colorspace` 同样设为 `extendedLinearITUR_2020`。

**为什么工作空间选线性 BT.2020 而不是 P3 或 PQ？** BT.2020 色域最大，能装下 P3/sRGB 的所有颜色且保留负值；线性空间让融合、gain map、tone mapping 都有物理意义；输出用 `rgba16Float` + 扩展线性 + EDR 是 Apple 推荐的静态 HDR 路径。若改用 PQ 码值作工作空间，会不断在“编码值”和“光”之间来回转换，合成与 tone mapping 都会变复杂。

---

## 5. 动态范围、headroom 与 EDR

### 5.1 动态范围与 stops

动态范围是“最亮 / 最暗”的比值：1000:1 ≈ 10 stops，10000:1 ≈ 13.3 stops；1 stop = 2 倍光，4 倍 = 2 stops，16 倍 = 4 stops。摄影里“过曝 1 档”就是光量 ×2。

注意：**动态范围同时取决于峰值和黑位**。只提高峰值而黑位也变亮，对比度并不一定增加。

### 5.2 场景参考与显示参考

区别只需问一句：**这里的 1.0 是“场景里的某个光强”，还是“显示器该发出的白”？**

- **场景参考（scene-referred）**：数值描述场景中的光（如线性 EXR、RAW 早期数据），1.0 是场景白或某个参考反射率，显示前必须 tone map。
- **显示参考（display-referred）**：数值描述希望显示设备发出的光。sRGB 图片、EDR 值、PQ 信号都属于这一类。
- **SDR**：传统 0…1 显示范围，1.0 是 SDR 白。
- **PQ**：绝对亮度编码，信号直接对应参考显示器的 nits（0…10000）。
- **HLG**：场景相对的信号 + OOTF，按显示峰值定标。

同一张 HDR 图在不同设备上通常需要不同的显示映射，**不存在“一个文件在所有屏幕上绝对一致”的保证**。

### 5.3 参考白与 headroom

`1 nit = 1 cd/m²`。SDR 参考白通常设为 1.0，绝对 nits 由显示器亮度设置决定；HDR 内容除参考白外还有峰值/headroom。

**headroom 是一个比例，不是 nits。**

```text
contentHeadroom = 内容峰值 / 内容参考白
displayHeadroom = 显示当前峰值 / 显示参考白
```

- 内容峰值是参考白的 4 倍 → `contentHeadroom = 4.0`（2 stops）；
- 参考白 100 nits、峰值 400 nits → `displayHeadroom = 4.0`；
- 参考白改为 200 nits、峰值仍 400 nits → `displayHeadroom = 2.0`。

所以“headroom 4×”不等于“屏幕一定发出 4 倍绝对 nits”，它总是相对当前参考白。

### 5.4 Apple EDR：把 HDR 当作“扩展的 SDR”

macOS 的 EDR（Extended Dynamic Range）是 Apple 的 HDR 表示/渲染模型：

- `1.0` = 当前显示参考白（SDR white / UI white）；
- `0.0…1.0` = 传统 SDR 范围；
- `> 1.0` = 比参考白更亮的高光/自发光；
- 能显示多高由当前 EDR headroom 决定，而参考白随亮度滑块/自动亮度变化，headroom 随之变化。

| 场景 | 参考白 | 面板峰值 | 可用 EDR 值 |
|---|---:|---:|---:|
| 低亮度 | 100 nits | 400 nits | 4.0 |
| 同面板调高亮度 | 200 nits | 400 nits | 2.0 |
| Pro Display XDR | 500 nits | 1600 nits | 3.2 |
| 同一台，参考白极低 | 4 nits | 1600 nits | 400 |

这就是“显示器峰值 1600 nits”不等于“HDR 内容一定亮到 1600 nits”的原因：**峰值固定，参考白可变，headroom 是两者的商。**

### 5.5 当前 headroom 与潜在 headroom

| `NSScreen` API | 含义 |
|---|---|
| `maximumExtendedDynamicRangeColorComponentValue` | **当前**可用的最大 EDR 值，随亮度/环境变化 |
| `maximumPotentialExtendedDynamicRangeColorComponentValue` | 理想条件下的**潜在**最大 EDR 值 |
| `maximumReferenceExtendedDynamicRangeColorComponentValue` | 参考显示模式下可保证不裁切/不 tone map 的最大值 |

`ImageViewController.updateHeadroom()` 取当前值作为 `displayHeadroom`、潜在值用于 UI 展示，并监听 `NSWindow.didChangeScreenNotification` 与 `NSApplication.didChangeScreenParametersNotification`，屏幕/亮度/配置变化时重新计算并重绘。

当前 headroom 可能远低于潜在值：一块支持 16× 的屏幕，在最高亮度或省电模式下当前可能只有 1.0–1.2×。

### 5.6 内容 headroom 从哪里来

| 来源 | 方式 |
|---|---|
| ImageIO HDR 解码 | `CGImage.contentHeadroom`（macOS 15+） |
| ISO 21496-1 gain map | `2^{AlternateHeadroom}`（本项目 `alternateHeadroomLinear`） |
| Ultra HDR | gain map 的 `max_content_boost` |
| JXL | `intensity_target / 203`（HDR 传递函数时；SDR 为 1） |
| RAW | 解码后 `HeadroomEstimator` 统计峰值；上限由 `extendedDynamicRangeAmount` 标定（EDR 0/1/2 → 1.0×/2.96×/6.40×） |
| EXR/Radiance/float TIFF | 无元数据时统计线性 BT.2020 峰值（上限 64） |

这些值都是**比例**，不同来源的精度与定义不完全一样，所以 HUD 显示的是“内容 headroom”而非“母版绝对 nits”。

一个实用的速判：`contentHeadroom > 1`、传递函数是 PQ/HLG、或文件带 gain map——满足任意一条，这张图就有超过参考白的高光。

### 5.7 100 nits 还是 203 nits？

- **100 nits**：常见的 SDR 参考白示例，Apple 解释 PQ → EDR 时也用过；不是所有显示器的固定值。
- **203 nits**：BT.2408 推荐的 HDR 参考白（HDR reference white），对应 PQ 约 58% 信号、HLG 在 1000-nit 显示上约 75% 信号。
- **本项目的 1.0**：内容侧按 203 nits 归一化；显示侧 1.0 是系统当前 SDR 白，具体 nits 由系统/显示器决定。

所以 `contentHeadroom = 4.93` 可能来自 1000 nits / 203 nits，`displayHeadroom = 4.0` 可能来自 100 nits / 400 nits。两者都是比例，不能相加，也不能当绝对 nits。

> **本项目的显示映射是相对映射。** 内容 1.0 与显示 1.0 各自代表自己的参考白；headroom 比例被保留，绝对 nits 不保证逐 nit 还原。严格匹配母版需要参考显示模式、绝对亮度元数据和更严格的映射策略。作为一个通用图片浏览器，目标是“在可用显示能力下保留相对明暗关系”，不是 HDR 母版监看。

---

## 6. PQ 与 HLG

### 6.1 PQ（SMPTE ST 2084 / BT.2100）

PQ 是**绝对亮度**编码：归一化信号 $E' \in [0,1]$ 映射到 `0…10000 nits`。

$$
L = 10000 \left(
\frac{\max\left(E'^{1/m_2} - c_1,\ 0\right)}
     {c_2 - c_3 E'^{1/m_2}}
\right)^{1/m_1}
$$

$$
m_1 = \frac{2610}{16384},\quad
m_2 = \frac{2523}{32},\quad
c_1 = \frac{3424}{4096},\quad
c_2 = \frac{2413}{128},\quad
c_3 = \frac{2392}{128}
$$

直觉：这条曲线按人眼对比敏感度设计，暗部占用大量码值、亮部被压缩。于是 `E'=0.5` 并不对应 5000 nits，而是约 **92 nits**——码值的“中间”落在人眼最敏感的亮度区间，而不是物理光的中点。`1.0` 只是 10000 nits 的信号上限，不代表内容真用到；实际峰值由 mastering display / MaxCLL / 图像内容决定。

10-bit 整数码值还要看 range：全范围 $E' = \mathrm{code}/1023$；窄范围 $Y'$ 名义 `64…940` 时 $E' = (\mathrm{code}-64)/876$，并允许超黑/超白扩展。“PQ 0.5 对应 512”只在全范围取整时近似成立，窄范围下 $E'=0.5$ 对应 `502`；而 100 nits 的 $E'\approx 0.508$，全范围码值约 `520`。

| 归一化 PQ | nits |
|---:|---:|
| 0.150 | 1 |
| 0.508 | 100 |
| 0.581 | 203 |
| 0.652 | 400 |
| 0.752 | 1000 |
| 0.803 | 1600 |
| 1.000 | 10000 |

PQ 常用于 HDR10、HDR10+、Dolby Vision 和部分 AVIF/HEIC/JXL 静态图。

### 6.2 HLG（BT.2100）

HLG 是广播 HDR 系统，设计目标之一是**与 SDR 显示更兼容**，由 OETF + OOTF 组成。

OETF（场景光 → 信号）：

$$
E' =
\begin{cases}
\sqrt{3E}, & 0 \le E \le \frac{1}{12} \\[6pt]
a \ln(12E - b) + c, & \frac{1}{12} < E \le 1
\end{cases}
$$

$$
a = 0.17883277,\quad
b = 0.28466892,\quad
c = 0.55991073
$$

OOTF（场景线性 → 显示光），系统 gamma 随显示峰值变化：

$$
F_D = \alpha \, Y_S^{\gamma-1} E_S,\qquad
\gamma = 1.2 + 0.42 \log_{10}\left(\frac{L_W}{1000}\right)
$$

**HLG 相对的是什么？** 信号是场景相对的（`1.0` 是场景白），由 OOTF 按显示峰值转成显示光。因此同一个 HLG 信号在 1000-nit 与 400-nit 屏上绝对亮度不同，但相对层次基本保持——这也是它“不用额外 tone mapping”的原因。在 1000-nit 显示上 75% 信号约为 **203 nits** 参考白，在 400-nit 显示上同样 75% 信号约为 100 nits。

Apple 的 ImageIO 会把 HLG 解码成一组 EDR 值（官方示例为 0.0–12.0，1.0 为参考白），**具体范围由系统实现决定，不要假设所有 HLG 都固定 12×**。

### 6.3 PQ 与 HLG 对比

| | PQ | HLG |
|---|---|---|
| 亮度含义 | 绝对（0–10000 nits） | 相对（适配显示峰值） |
| 典型场景 | HDR10、流媒体、电影 | 广播、直播、兼容 SDR |
| 参考白 | 通常按 203 nits（BT.2408） | 随显示峰值变化 |
| 显示适配 | 常需 tone mapping/headroom | 系统 gamma 适配 |
| 元数据 | mastering display、MaxCLL/MaxFALL | 较少依赖静态元数据 |

### 6.4 HDR 元数据

视频侧常见 mastering display metadata（母版显示器原色/白点/峰值）、MaxCLL/MaxFALL（内容最大/平均亮度）、CICP，以及 Dolby Vision 的动态逐场景元数据。静态图片更碎片化：ImageIO 的 `contentHeadroom`、gain map 的 base/alternate headroom、JXL 的 `intensity_target`，而 EXR/Radiance 往往没有元数据，只能从像素统计推断。

**HDR10、Dolby Vision 是视频标准，HLG 是 BT.2100 的传递函数；它们都不是“所有 HDR 图片”的统称。** 静态图的 HDR 可能是 gain map、PQ/HLG、float EXR、RAW 等不同机制。

---

## 7. 静态 HDR 的三种载体

静态 HDR 只有三条路：**像素本身就是 HDR**、**基础图 + 增益图**、**传感器数据**。

### 7.1 直接 HDR

- **JXL**：PQ/HLG/线性/float，保留色彩空间；
- **AVIF/HEIC**：10/12-bit + CICP（PQ/HLG）+ 可选 gain map；
- **EXR/Radiance**：线性场景光，峰值可远高于 1；
- **32-bit float TIFF**：线性/浮点数据，取决于写入方式。

好处是像素本身有高光；缺点是旧软件/旧设备可能不认识，显示成灰暗或裁切。

### 7.2 gain map：SDR 基础图 + 局部增益

为了让旧软件也能正常显示，很多手机 HDR 照片采用 **gain map**：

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

ISO 21496-1（2025）标准化了 gain map 的元数据与重建方法。概念公式（单通道，省略/合并部分 offset）：

$$
g = 2^{\,g_{\min} + (g_{\max}-g_{\min}) \cdot v^{1/\gamma}}
$$

$$
L_{\text{out}} = \max\left(0,\ (L_{\text{base}} + o_{\text{base}}) \cdot g - o_{\text{alt}}\right)
$$

`v` 是增益图归一化值，`g_min`/`g_max` 是 log2 增益范围，`gamma` 是增益图编码 gamma，`o_base`/`o_alt` 是避免除零、保护暗部的 offset。增益用 log2 表示，是因为它本质是“曝光差”，范围跨越几个 stop。

显示能力不足时，规范允许按权重在基础图与完整 HDR 之间混合（规范用 `HDRCapacityMin`/`HDRCapacityMax` 描述增益何时开始、何时完全应用，这里是便于理解的简化形式）：

$$
w = \operatorname{clamp}\left(
\frac{\log_2 H_{\text{display}} - \log_2 H_{\text{base}}}
     {\log_2 H_{\text{alternate}} - \log_2 H_{\text{base}}},
0, 1
\right)
$$

这样 headroom 从 1× 增长到内容峰值时过渡是连续的。**具体字段名与边界条件以 ISO 21496-1 / Ultra HDR 规范为准。**

#### 本项目的实现

`HDRViewer/Rendering/GainMapFusion.swift`：

- 从 ImageIO 的 `kCGImageAuxiliaryDataTypeISOGainMap`（或旧 `HDRGainMap`）读 `HDRToneMap` 元数据，解析 `BaseHeadroom`/`AlternateHeadroom` 与 `ChannelMetadata` 的 `GainMapMin`/`GainMapMax`/`Gamma`/offset；
- 用 `CIImage(contentsOf:options:[.auxiliaryHDRGainMap: true])` 取增益图，缩放到基础图尺寸后用 `CIColorKernel` 在 GPU 上融合；
- **先重建完整 alternate（等价 weight = 1），再在显示端 tone map**：gain map 只负责“还原目标 HDR”，显示适配统一交给后面的 shoulder，避免两处同时压缩；
- 内容 headroom 取 `2^{AlternateHeadroom}`；失败时回退 ImageIO HDR 解码（`kCGImageSourceDecodeToHDR`）；
- 自融合 kernel 只使用增益图的 `.r` 通道按单通道处理，三通道的逐通道元数据尚未完全展开，遇到多通道元数据应以 ImageIO 回退结果为准。

#### Ultra HDR（JPEG）

在普通 JPEG 里塞入 gain map + 元数据：基础图是 8-bit JPEG，增益图是另一张（通常低分辨率）JPEG，用 XMP/MPF/GContainer 组织。旧软件只显示基础图，HDR 软件恢复高光；ISO 21496-1 是它的标准化元数据体系之一。

本项目对 JPEG 先尝试 `libultrahdr`：输出 `64bppRGBAHalfFloat` 线性 HDR，`max_display_boost = 16.0`，headroom 取自 `max_content_boost`，并按 `cg` 标记映射到线性 sRGB / Display P3 / BT.2020；失败回退 ImageIO。

#### Apple HDR / HEIC

Apple 的 HDR 照片同样是 gain map 思路（旧版专用 `HDRGainMap`，新版 HEIC 走 ISO 21496-1）。旧版公式可简化为：

```text
HDR = SDR × (1 + (headroom - 1) × gainMap)
```

它与 ISO 21496-1 的 log2 增益/offset 形式不同，**不能混用字段**：按文件实际标记的格式选解析器。

### 7.3 RAW：传感器数据，不是“HDR 文件”

RAW 保存的是传感器 CFA 数据（Bayer 等），需要 demosaic → 白平衡 → 去噪/锐化 → 色彩矩阵/相机 profile → 色调曲线 → 输出到工作空间。同一个 RAW 在不同软件里看起来不同，正是因为这些步骤和相机 profile 不同。

本项目用 `CIRAWFilter`：`scaleFactor = 1.0`、`orientation = .up`（方向统一交给渲染器），输出 16-bit 工作数据。**contentHeadroom 按实际峰值统计**：解码后用 `CIAreaMaximum` 做一次全图峰值计算，不采用固定经验值。

Inspector 的「RAW 高光余量」滑杆直接控制 `extendedDynamicRangeAmount`（SDK 限定 0…2）：0 关闭 EDR、1 为系统默认、2 为最大。它**真正改变解码输出的高光范围**，所以改动后会重新解码；只改 `contentHeadroom` 数值而不改解码参数，画面不会有任何变化——shader 只用它判断是否启用 tone mapping（`> 1.01`）。

#### 为什么 RAW 的高光上限只有 6.4×

RAW 是 14-bit 线性数据，理论动态范围约 14 stops，远高于任何显示设备。但 `CIRAWFilter` 会把「传感器饱和点」映射到一组**固定常数**，与照片内容和相机型号都无关：

| EDR | 解码上限 |
|---:|---:|
| 0 | ≈1.0×（SDR 范围） |
| 1 | 2.96× |
| 2 | **6.40×** |

实测 A7R IV、A7III、GFX、X-T4 共 6 张，三种机型上限完全一致。

**6.40× 是渲染器的标定映射，不是传感器的物理上限。** 默认渲染为了保持中间调正常，不会把全部余量推到 1.0 以上；这也是为什么某些照片在 EDR=2 下峰值只有 3.4–4.7×。

验证方法叫「曝光探针」：固定 EDR 后叠加曝光，看峰值是否还能上涨。

```text
EDR=2 exposure=+0.0EV → 4.66   // 默认输出
EDR=2 exposure=+1.0EV → 6.39   // 这 1.7× 高光其实在文件里
EDR=2 exposure=+4.0EV → 6.40   // 封顶
```

判断某张图是否被压住，可以看亮度分位：如果 p99.9 与 max 相等、且有成比例的像素精确停在该值，说明高光被默认渲染削平，而非照片本身的极限。

对比其他格式的容器上限：Ultra HDR 是 16×（`max_display_boost`），JXL 的 PQ 可达数千倍。RAW 的 6.40× 是三者中最保守的。

#### 6.40× 真的「太低」吗？

直觉上 RAW 应该比 HDR 图更有余量。但实测下来，这个缺口没想象的那么大：

- 6.40× = 2.68 stops。14-bit 传感器总范围约 14 stops，对应参考白位于饱和点下方约 11.3 stops——是个合理的中间调位置。
- 用「加曝光还能涨」来证明「压了很多」并不成立：那 1.7× 的缺口需要整体提亮 42% 才能换取，属于影调取舍。
- 更重要的是，很多照片的高光**在传感器阶段就已经饱和了**。目标样本 `7R400803.ARW` 有 7.51% 的像素在 CFA 阶段就是满量程，没有任何解码器能恢复。

我们也实测评估过换用 LibRaw 自行做线性解码（vcpkg `libraw` 0.22.3）：

| 项目 | CIRAWFilter | LibRaw |
|---|---|---|
| 61MP 解码 | **260 ms** | 679 ms（linear）/ 1528 ms（AHD） |
| 峰值基准 | 6.40× 标定 | 同样归一化到 1.0，需自建缩放 |
| 相机 profile / 镜头校正 / 降噪 | 内置 | 需自建 |

结论是**不引入**：收益不匹配成本。LibRaw 的输出同样会被归一化，要拿到 >1.0 得自己实现一套色调映射；同时失去 Apple 的 profile 与降噪，解码还慢 2.6–6×。许可证不是障碍（LGPL-2.1 / CDDL-1.0 双许可，选 CDDL 动态链接即可），真正的代价在质量与性能。

### 7.4 格式与 HDR 机制总表

| 格式 | 压缩 / 位深 | HDR 机制 | 注意 |
|---|---|---|---|
| JPEG | 有损 DCT，8-bit | 普通 JPEG 没有；Ultra HDR 用 gain map | 兼容性最好，渐变/暗部易有损 |
| PNG | 无损 DEFLATE，8/16-bit | ICC/CICP、16-bit | 支持 Alpha/APNG；不是常见 HDR 分发格式 |
| HEIC/HEIF | HEVC，8/10-bit | PQ/HLG、CICP、gain map | Apple 生态常用，容器可带辅助图 |
| AVIF | AV1，8/10/12-bit | PQ/HLG、CICP、gain map | 开放、压缩好；旧软件支持不一 |
| JPEG XL | 模块/变 DCT，有损/无损，8/16/float | PQ/HLG、float、ICC | 解码器较少；本项目用 libjxl |
| TIFF | 无/LZW/ZIP，8/16/32 float | ICC、float 线性 | 专业/扫描/中间格式；元数据常不完整 |
| OpenEXR | 无损/有损，16/32 float | 场景线性 HDR | 需 tone mapping；文件大 |
| Radiance HDR | RGBE，8-bit 尾数 + 共享指数 | 场景线性 HDR | 动态范围大、色度精度有限 |
| RAW | 厂商/传感器数据，12/14/16 等 | 传感器高光余量 | 需完整 RAW 管线；headroom 难精确 |

### 7.5 为什么缩略图通常不是 HDR

`ThumbnailProvider` 用 ImageIO/Quick Look 生成 `CGImage`/`NSImage`：胶片条和网格一次要显示很多张，HDR/EDR 纹理需要 `rgba16Float` 和更多显存/带宽，而缩略图只是导航、不是颜色关键内容，旧缓存/Quick Look 也可能是 SDR。因此**网格/胶片条是 SDR 缩略图，主预览才是 HDR/EDR**——两者不完全一致是预期行为，不是 bug。

---

## 8. tone mapping 与显示映射

### 8.1 为什么需要 tone mapping

内容峰值可能高于显示器当前 headroom（内容 4.93× vs 显示 3.2×，或显示器只有 1.0×）。直接 clamp 会把高光变成一片死白、丢失细节；tone mapping 用一条曲线把高光压缩到可用范围，同时尽量保持中间调。

**tone mapping 不是色彩管理**：色彩管理回答“这些数字是什么颜色”，tone mapping 回答“在有限亮度下怎样安排明暗”。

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

- `knee` 以下完全不变，保护中间调；高光平滑滚降，不会硬裁切；
- 只对亮度做曲线，再按比例缩放 RGB，尽量保持色相；
- `contentHeadroom <= 1.01` 时整体跳过，SDR 内容原样输出；
- SDR 屏上 `displayHeadroom = 1.0`，HDR 高光被压到接近 1.0。

三个设计取舍值得记住：

- **knee 取 0.75H**，意味着只有最高的 25% 进入压缩区。knee 越低，越多内容被提前压缩、过渡越平缓；knee 越高，中间调保留越多，但滚降段变窄、离硬裁切越近。
- **tanh 在 knee 处斜率为 1**，所以曲线在这里 $C^1$ 连续，不会出现折角造成的色带；而且有上界，`Y'` 永远不超过 `displayHeadroom`。
- 它**不是 BT.2390 参考映射**：BT.2390 用分段 Hermite 插值并单独处理黑位，这里只是单参数滚降。简化换来可预测性，代价是 SDR 下白点会略微下压。

实例：内容 4.93、显示 3.2 → knee = 2.4，4.93 的高光压到约 3.2，参考白 1.0 不变；内容 4.93、显示 1.0（SDR）→ knee = 0.75，1.0 压到约 0.94，2.0 以上接近 1.0。也就是 HDR 图的“白”在 SDR 上略暗，换取高光层次。

### 8.3 为什么只在亮度域压缩

暖色高光 `(4.0, 2.0, 1.0)` 整体乘同一比例，色相与色度比例保持；若 R/G/B 分别压缩，可能变成 `(2.5, 2.0, 1.0)`，颜色发黄发白。保持色相是 HDR tone mapping 的基本要求之一。

### 8.4 EDR 输出

```swift
layer.wantsExtendedDynamicRangeContent = true
layer.pixelFormat = .rgba16Float
layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
layer.maximumDrawableCount = 3
layer.displaySyncEnabled = true
```

约定：

- shader 写出的就是**线性 BT.2020**，允许 >1.0；
- `CAMetalLayer` **不会**自动 tone map，映射必须在 shader 里完成；
- 系统把线性 BT.2020 映射到实际面板，超出色域的颜色由 ColorSync 处理；
- 超过当前 `displayHeadroom` 的值会被系统裁切，所以要把峰值压进范围；
- `CALayer` 的 EDR 可能由系统自动 tone map，本项目需要自己控制，所以用 Metal。

### 8.5 显示器亮度变化时

参考白变化 → 1.0 的绝对 nits 变化；面板峰值/功耗/环境适应 → 当前 headroom 变化。项目重新读取 `maximumExtendedDynamicRangeColorComponentValue` 并更新 tone mapping，**不需要重新解码**。

### 8.6 不把 SDR 内容“拉伸成 HDR”

给 SDR 的 0…1 乘一个大系数，会让白纸、皮肤、UI 都超过参考白，出现 Apple 所说的 “glowing bunny syndrome”：画面到处发光，高光反而不突出，眼睛适应后整体更平。正确做法是 SDR 保持 0…1，只有真正的高光/自发光/镜面反射进入 >1——HDR 的“亮”来自相对参考白的高光，而不是整体增益。

---

## 9. 本项目的完整管线

### 9.1 从文件夹到 `ImageItem`

```text
文件夹
  → FolderScanner（递归、跳过隐藏/package/符号链接）
  → FormatRegistry（ImageIO 支持的 UTI + JXL + RAW）
  → [ImageItem] → 目录树 / 胶片条 / 网格
```

`FormatRegistry` 不维护易过期的扩展名白名单，而是从 `CGImageSourceCopyTypeIdentifiers()` 反推扩展名，再补 JXL 与 RAW 扩展；SVG/PDF 被排除。

### 9.2 解码分支与调度

```text
.jxl ───────────→ JXLImageDecoder（libjxl）
RAW 扩展名 ─────→ RawImageDecoder（CIRAWFilter），失败回退 ImageIO
.jpg/.jpeg ─────→ UltraHDRImageDecoder（libultrahdr），失败回退 ImageIO
其他 / 回退 ────→ ImageIO HDR 解码
```

`DecodeCoordinator` 决定“用户实际怎么等图”：

- 连按方向键时只解码最后选中的一张（80ms 去抖），150ms 后才显示加载态，避免小图切换时闪一下；
- JXL/RAW 较慢，先给 1600px 的 Quick Look 预览；预读移动方向 3 张 + 反方向 1 张，最多 2 路并发；
- 请求与预取共享在途去重，切换目录/清空时用 generation 取消旧任务。

所以快速翻图不会同时解码整个目录，大图/慢格式偶尔会先看到预览。

### 9.3 各解码路径要点

| 路径 | 实现 | headroom 来源 |
|---|---|---|
| ImageIO | 请求 `kCGImageSourceDecodeToHDR`（macOS 26+ 可附 HDR 统计），失败退回普通解码；解析 gain map、EXIF、帧数、方向、位深、色彩空间 | `CGImage.contentHeadroom`；float 容器未知时用 `HeadroomEstimator` 统计峰值 |
| JXL | libjxl，最多 4 worker，输出 `RGBAh`，保留原文件的 PQ/HLG/线性编码与 ICC | `intensity_target / 203`，上限 100 |
| RAW | `CIRAWFilter`，输出 16-bit 工作数据 | 解码后 `CIAreaMaximum` 实测 |
| Ultra HDR | libultrahdr，输出线性 half float | `max_content_boost` |
| gain map | ImageIO 元数据 + `CIColorKernel` 自融合 | `2^{alternateHeadroom}` |

JXL 长边超过 8192 时按整数倍代理解码，避免 77MP 全尺寸缓冲；动画帧有 1GB 预算，超出截断，输出首帧 + `StaticFrameProvider`。所有结果都返回 `LoadedImage`，其 `CIImage` 仍在文件色彩空间。

### 9.4 色彩转换与纹理上传

```text
文件色彩空间 CIImage
  → 方向处理（orientation）
  → 按最长边 8192 缩放
  → CIContext 转换到 extendedLinearITUR_2020
  → 写入 rgba16Float MTLTexture
  → 主线程替换 texture / imageSize / headroom
```

- 纹理值 1.0 = 内容 SDR 参考白，>1 = HDR 高光；
- 纹理创建与 `CIContext.render` 在串行后台队列，主线程不等待 GPU；
- 可取消 token 只允许最新一次上传落地；上传与绘制使用独立 `MTLCommandQueue`，旧帧重绘不被上传阻塞；`onTextureReady` 触发重绘。

### 9.5 绘制

`ImageRenderer.draw`：按 zoomMode 计算 fit/fill/actual 的缩放与偏移 → 读当前 `displayHeadroom` 与 `imageHeadroom` → `ToneMapPipeline.encode` → shader 采样、亮度域 shoulder、按比例缩放 RGB → 写入 `CAMetalLayer` drawable → 系统合成到 EDR 显示。

### 9.6 缩略图与直方图

- `ThumbnailProvider`：ImageIO/Quick Look，SDR，固定 2x 生成，NSCache 容量为内存总预算的 5%（128–512MB）+ 磁盘缓存，4 路并发，同 key 合并，网格与胶片条共用；
- 直方图在 192px 小图上异步计算，256 bins，线性 BT.2020，单位 EV（相对 SDR 白）；
- 范围 `-8 … max(4, log2(contentHeadroom)+0.5)`，标出 1× 与内容 headroom。

**怎么读这个直方图**：0 EV 是内容参考白，往右每 +1 EV 亮度翻倍；右端大致对应内容峰值。把它与 1× 标记、headroom 标记对照，就能判断 tone mapping 要压掉多少高光——能量堆在 +2…+4 EV 的，是典型的高光主导 HDR 内容；紧贴右侧的，说明内容峰值接近统计上限。它是相对亮度分布，不是绝对 nits。

### 9.7 HUD 与 Inspector

HUD 显示内容 headroom、当前/潜在显示 headroom、色彩空间、位深、帧数、Alpha、方向，调试模式下还显示 gain map 参数。Inspector 显示尺寸、位深、色彩空间、headroom、EXIF（仅 ImageIO 路径）、文件信息，以及直方图与 headroom 仪表。这些数字是理解“为什么这张图看起来这样”的第一手线索。

### 9.8 代码地图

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

### 9.9 本项目的边界

- RAW 的 content headroom 按解码峰值实测；高光范围由 `extendedDynamicRangeAmount` 控制（Inspector 可调），解码上限固定在 1.0×/2.96×/6.40×（对应 EDR 0/1/2）；
- 超过 8192 长边的 JXL 默认代理解码，1:1 查看会略软，可在设置切全尺寸；ImageIO 容器仍按全尺寸解码；
- 网格/胶片条使用 SDR 缩略图，不是 HDR/EDR 缩略图；
- gain map 自融合主要按单通道处理，多通道元数据以 ImageIO 回退为准；
- 保留相对 headroom 关系，不做参考级绝对 nits 映射；动画 JXL 有 1GB 帧预算，超出截断；
- 格式支持由 ImageIO + libjxl + libultrahdr + CIRAWFilter 决定，不是“所有格式都支持”。

---

## 10. 排错清单

图看起来不对时，按“现象 → 可疑层 → 怎么确认”走，一次只改一处。

| 现象 | 可疑层 | 怎么确认 |
|---|---|---|
| 整张图发灰、低对比 | 传递函数被忽略：PQ/HLG 当 sRGB 解释 | HUD 看传递函数与色彩空间；用系统预览对照 |
| 颜色过饱和或偏色 | 广色域被当 sRGB，或重复转换 | 另存为无标签 sRGB 对比；检查是否手动乘过矩阵 |
| 高光一片死白 | 缺少 tone mapping，或过早 clamp | 看直方图右端与 `displayHeadroom` |
| HDR 图在 HDR 屏上不亮 | `displayHeadroom ≈ 1`：亮度低、省电模式、HDR 未开 | HUD 对比当前 headroom 与潜在 headroom |
| 缩略图与主图不一致 | 预期行为（SDR 导航图） | 打开主预览对照，不要以缩略图判断颜色 |
| 截图与屏幕不同 | EDR 捕获被 tone map 或裁切 | 用支持 EDR 的截图工具；不要用截图验证 HDR |
| 方向错误 | EXIF orientation 未应用，或应用了两次 | 看 EXIF 方向值；RAW 路径已设 `.up` |
| 1:1 细节偏软 | JXL 代理图被放大 | 切「全尺寸」后重看 |

排查顺序应固定为**解码元数据 → 工作空间 → 显示映射**：先确认色彩空间/传递函数读对了，再确认线性化与矩阵只做了一次，最后才怀疑 tone mapping 与屏幕。反过来先调显示端，往往只是把错误藏起来。

---

## 11. 新手常见问题（FAQ）

### Q1. 像素值 `255` 代表 255 nits 吗？

不是。`255` 只是 8-bit 码值上限，归一化为 1.0 后还要经传递函数、色彩空间、参考白/EDR 才变成 nits。sRGB 255 在 100-nit 参考白下约 100 nits，在 203-nit 下约 203 nits；HDR 内容还要看 headroom。

### Q2. 为什么 sRGB 128 不是 50% 亮度？

sRGB 是非线性编码：`128/255 ≈ 0.502` 经 EOTF 解码约 `0.216`，即 21.6% 线性光。非线性编码把更多码值分配给暗部，正是为了减少 banding。

### Q3. 10-bit 就是 HDR 吗？

不是。10-bit 只说明量化精度。HDR 还需要 HDR 传递函数（PQ/HLG）、内容峰值/参考白和显示 headroom；10-bit SDR 和 8-bit PQ 都存在，后者容易 banding。

### Q4. 什么是 HDR？是“更亮”吗？

HDR 是更宽的亮度范围，核心是**高光可以比参考白更亮**，同时保留暗部，而不是把整张图调亮。整体拉伸会产生不自然的“到处发光”。

### Q5. nits、headroom、EV 有什么区别？

- nits：绝对亮度单位 `cd/m²`；
- headroom：峰值相对参考白的倍数；
- EV/stop：以 2 为底的光量比，1 stop = 2×，所以 4× = 2 stops、16× = 4 stops。

### Q6. 为什么 HDR 图在 SDR 屏上看起来和普通图差不多？

SDR 屏 `displayHeadroom = 1.0`，高光被 tone map 到 1.0 附近，不会有刺眼高光，但 HUD 和直方图仍会显示内容 headroom >1。SDR 屏不是不能显示 HDR 图，只是显示不出高光余量。

### Q7. 为什么 JPEG 也能是 HDR？gain map 是“假 HDR”吗？

普通 JPEG 是 8-bit SDR；Ultra HDR 额外塞入 gain map 和元数据，旧软件只显示基础图，HDR 软件恢复高光——不是“8-bit 直接表示 HDR”，而是“基础图 + 附加信息”。gain map 恢复的是真实的额外高光，只是精度/分辨率受基础图和增益图限制，它是向后兼容的 HDR 表达，不是把 SDR 整体拉伸。

### Q8. 为什么有的资料说 100 nits，有的说 203 nits？

100 nits 是常见的 SDR 参考白示例（Apple 解释 PQ→EDR 时也用）；203 nits 是 BT.2408 的 HDR 参考白（PQ 约 58%、HLG 1000-nit 时约 75%）。**本项目的 1.0 内容参考白按 203 归一化，显示侧 1.0 是系统 SDR 白。** 两者都是比例约定，不是固定设备亮度。

### Q9. 为什么 Finder、Preview、浏览器和这个 App 看起来不一样？

它们可能使用不同的色彩管理/ICC 处理、不同的 HDR 支持和 tone mapping，把无标签图假设成 sRGB，或在 SDR 窗口里裁切 HDR。**没有“一个文件在所有 App 里逐像素完全一样”的保证**，正确色彩管理只能尽量一致。

### Q10. 为什么这个 App 用线性 BT.2020，而不是 P3 或 PQ？

BT.2020 能装下 P3/sRGB 的全部颜色并保留负值，适合做统一工作空间；线性空间让融合、gain map 和 tone mapping 都有物理意义；`rgba16Float` + 扩展线性 + EDR 是 Apple 推荐的静态 HDR 路径。直接写 PQ 码值会把 tone mapping 与合成复杂度推高，也不适合所有图层。

---

## 12. 可以自己做的实验

1. **sRGB 曲线**：生成 0…255 灰阶，用取色器看线性值，确认 128 并非“中间亮度”。
2. **headroom**：打开 HUD，换 SDR/HDR 屏、调亮度、开关 HDR/省电模式，观察 display headroom 与高光压缩的变化。
3. **gain map**：打开 iPhone HEIC/Ultra HDR，切换「调试 → Gain map 自融合」，对比 HDR 高光与 SDR 基础图。
4. **EXR**：打开线性 EXR，看直方图 >0 EV 的高光；换到 SDR 屏/低 headroom，观察 tone mapping。
5. **色彩配置**：同一张图分别存为 sRGB、Display P3、无标签，比较颜色（不要用不支持色彩管理的工具下结论）。
6. **大图代理**：打开超大 JXL，切换代理/全尺寸，比较 1:1 细节与内存。
7. **截图测试**：对 HDR 图截图/录屏，比较截图与屏幕，理解 EDR 捕获限制。
8. **渐变 banding**：生成 8-bit 与 10-bit 渐变，观察天空/暗部色带。

---

## 13. 速查

### 13.1 常见误解

| 误解 | 更准确的说法 |
|---|---|
| 255 就是 255 nits | 255 是码值；nits 由传递函数、参考白、headroom 决定 |
| sRGB 128 是 50% 亮度 | 约 21.6% 线性光 |
| 10-bit / 16-bit 就是 HDR | 位深只是精度；HDR 看传递函数、峰值与显示 headroom |
| 广色域就是 HDR | 色域与亮度范围是两件事 |
| PQ 1.0 在屏幕上就是 10000 nits | 1.0 是信号上限，实际由设备与 tone mapping 决定 |
| HLG 一定需要 tone mapping | 正确实现的 HLG 用系统 gamma 适配显示峰值 |
| ICC 就是 gamma | ICC 可含矩阵、LUT、曲线与渲染意图 |
| 截图/缩略图应该和屏幕一致 | EDR 截图常被 tone map 或裁切；缩略图是 SDR 导航图 |
| tone mapping 只是裁切 | 好的 tone mapping 是平滑压缩，不是硬 clamp |
| RAW 是“未压缩的 RGB” | RAW 是传感器 CFA 数据，需要完整处理 |

### 13.2 术语表

**编码与色彩**

| 术语 | 含义 |
|---|---|
| 码值 / 样本 | 某通道的数值；位深决定其整数范围 |
| bit depth / quantization | 每样本量化位数；有限层级带来的误差 |
| banding / dithering | 渐变上的色带；用噪声打散量化边界 |
| chroma subsampling / alpha | 色度子采样（如 4:2:0）；透明度/覆盖度 |
| transfer function | 码值与线性光之间的映射 |
| EOTF / OETF / OOTF | 电光/光电/光光传递函数；OOTF 用于 HLG 场景光→显示光 |
| gamma | 幂次曲线，可能指编码/显示/系统 gamma |
| linear light / luminance (Y) | 线性光，可相加；亮度，线性 RGB 的加权和 |
| primaries / white point / gamut | 原色坐标；白点（如 D65）；原色围成的颜色范围 |
| gamut mapping | 把超出目标色域的颜色映射进目标色域 |
| ICC / PCS / rendering intent | 色彩 profile 标准；其连接空间（D50 XYZ/Lab）；超色域映射策略 |
| CICP / NCLX | 紧凑的色彩编码元数据（原色/传递/矩阵/范围） |
| scene-referred / display-referred | 数值描述场景光 / 描述显示光 |

**HDR 与显示**

| 术语 | 含义 |
|---|---|
| SDR / HDR | 标准/高动态范围；HDR 指比 SDR 更宽的亮度范围 |
| EDR | Apple 的 Extended Dynamic Range；1.0 = 当前 SDR 参考白，允许 >1 |
| nits / cd/m² | 亮度单位 |
| headroom | 峰值相对参考白的倍数 |
| contentHeadroom / displayHeadroom | 内容峰值/内容参考白；显示当前峰值/显示参考白 |
| reference white | 参考白，内容 1.0 对应的白 |
| PQ | SMPTE ST 2084 感知量化，绝对亮度 0–10000 nits |
| HLG | Hybrid Log-Gamma，相对/广播 HDR |
| mastering display / MaxCLL / MaxFALL | 母版监看显示器；内容最大/平均亮度元数据 |
| tone mapping / shoulder | 把内容亮度范围映射到显示 headroom；高光滚降曲线 |
| gain map / base / alternate | 基础图之外的局部增益图；其 SDR 基础图与目标 HDR 图 |
| ISO 21496-1 / Ultra HDR | gain map 元数据标准；JPEG + gain map 的兼容格式 |

**项目**

| 术语 | 含义 |
|---|---|
| texture | GPU 纹理，本项目为 `rgba16Float` |
| extendedLinearITUR_2020 | 线性 BT.2020 工作空间，1.0 = 内容参考白 |
| 代理（proxy）解码 | 大图按整数倍降采样解码，换来内存与速度 |

---

## 14. 参考资料

**Apple**

- [Explore HDR rendering with EDR (WWDC21)](https://developer.apple.com/videos/play/wwdc2021/10161/) — EDR 参考白、headroom、PQ/HLG/EDR 的直观解释。
- [Performing your own tone mapping](https://developer.apple.com/documentation/metal/performing-your-own-tone-mapping) — EDR 像素值、参考白与 tone mapping 责任。
- [Displaying HDR content in a Metal layer](https://developer.apple.com/documentation/metal/displaying-hdr-content-in-a-metal-layer) / [Using color spaces to display HDR content](https://developer.apple.com/documentation/metal/using-color-spaces-to-display-hdr-content) — 显示技术与 PQ/BT.2020 色彩空间。
- [maximumExtendedDynamicRangeColorComponentValue](https://developer.apple.com/documentation/appkit/nsscreen/maximumextendeddynamicrangecolorcomponentvalue)、[CGImage.contentHeadroom](https://developer.apple.com/documentation/coregraphics/cgimage/contentheadroom)、[kCGImageSourceDecodeToHDR](https://developer.apple.com/documentation/imageio/kcgimagesourcedecodetohdr) — 关键 API。
- [Applying Apple HDR effect to your photos](https://developer.apple.com/documentation/appkit/applying-apple-hdr-effect-to-your-photos) — Apple gain map 的旧版公式与 headroom。

**标准与规范**

- [ITU-R BT.2100](https://www.itu.int/rec/R-REC-BT.2100)、[BT.2408](https://www.itu.int/rec/R-REC-BT.2408)、[BT.2020](https://www.itu.int/rec/R-REC-BT.2020) — PQ/HLG 参数、203 nits 参考白、UHD 参数。
- [SMPTE ST 2084](https://pub.smpte.org/latest/st2084/st2084-2014.pdf) — PQ EOTF。
- [BBC R&D: Hybrid Log-Gamma and Displayed Light](https://downloads.bbc.co.uk/rd/pubs/papers/HDR/BBC_HDRTV_HLG_and_Displayed_Light.pdf) — HLG 与显示适配。
- [ISO 21496-1:2025](https://www.iso.org/standard/86775.html)、[Android Ultra HDR v1.1](https://developer.android.com/media/platform/hdr-image-format)、[libultrahdr](https://github.com/google/libultrahdr) — gain map 元数据与实现。
- [AVIF](https://aomediacodec.github.io/av1-avif/v1.1.0.html)、[JPEG XL](https://jpeg.org/jpegxl/)、[PNG 3rd Edition](https://www.w3.org/TR/png-3/)、[ICC specs](https://www.color.org/icc_specs2/) — 容器与色彩 profile。
- [Nayuki: sRGB transform library](https://www.nayuki.io/page/srgb-transform-library)、[Emby: PQ](https://emby.media/learn/articles/video/color-standards/transfer-functions/Transfer-Function-PQ.html) — 公式与码值示例。

**项目文档**

- [`HDR_VIEWER_DESIGN.md`](HDR_VIEWER_DESIGN.md) — 色彩管线、EDR、格式矩阵与实现进展。
- `HDRViewer/Services/`（`DecodePipeline`、`JXLImageDecoder`、`RawImageDecoder`、`UltraHDRImageDecoder`、`HeadroomEstimator`、`ThumbnailProvider`）、`HDRViewer/Rendering/`（`GainMapFusion`、`ToneMapPipeline`、`ImageRenderer`）、`HDRViewer/UI/`（`ImageViewController`、`HistogramView`）。

---

**一句话收尾**：码值是语言，色彩空间是语法，传递函数是发音规则，显示器是最终说话的人。

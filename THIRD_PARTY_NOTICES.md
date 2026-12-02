# 第三方组件许可

本应用在 `HDRViewer for Mac.app/Contents/Frameworks` 与 `Contents/Resources` 中分发下列第三方组件。
完整许可文本随包附在 `Licenses/` 目录（由 `scripts/package-release.sh` 收集）。

| 组件 | 版本 | 许可 | 用途 |
|---|---|---|---|
| [libjxl](https://github.com/libjxl/libjxl) | 0.13.0 | BSD-3-Clause | JPEG XL 解码 |
| [libjxl_cms](https://github.com/libjxl/libjxl) | 0.13.0 | BSD-3-Clause | libjxl 的 CMS 支持 |
| [Highway](https://github.com/google/highway) | 1.4.0 | Apache-2.0 | libjxl 的 SIMD 抽象 |
| [Brotli](https://github.com/google/brotli) | 1.2.1 | MIT | JPEG XL 熵编码 |
| [Little CMS](https://github.com/mm2/Little-CMS) | 2.16 | MIT | 色彩配置 |
| [libjpeg-turbo](https://github.com/libjpeg-turbo/libjpeg-turbo) | 3.x | BSD-3-Clause / IJG / Zlib | Ultra HDR 的 JPEG 编解码 |
| [libultrahdr](https://github.com/google/libultrahdr) | 2.0.2 | Apache-2.0 | Ultra HDR JPEG 解码与测试素材生成 |
| [GMNet](https://github.com/qtlark/GMNet) | ICLR 2025 | MIT | SDR→HDR gain map 推理模型（`G_realworld`）；模型由 `scripts/gmnet_export.py` 转为 Core ML |

GMNet 的 MIT 许可见仓库根目录 `GMNet-LICENSE.txt`，发布包会随 `Licenses/GMNet-LICENSE.txt` 分发。
本项目的其余代码通过系统框架完成：ImageIO / Core Image / Core ML / Metal / AppKit（Apple 系统组件，不随包分发）。

> 若要把本应用放进 Mac App Store，需要重新核对 LGPL/GPL 组件的使用方式；当前发布形态是
> GitHub 直发，上述组件均为宽松许可，动态链接分发即可满足要求。

# HDRViewer for Mac promo production

The 44.87-second, 1920×1080 promo has a branded intro, seven product/feature cards, and a branded close. It uses fixed screenshots, a simple format card, and short crossfades only—no zoom, pan, or handheld footage. The MP4 is silent. `voiceover_en.srt` and `voiceover_zh.srt` contain English and Simplified Chinese narration with matching timecodes for separate voice generation. `voiceover.txt` contains both scripts as plain text. `Storyboard.swift` lays out the cards, and `render.sh` encodes the silent H.264 video and extracts the poster.

Run on macOS with Swift and FFmpeg/ffprobe installed:

```sh
bash docs/video/production/render.sh "$COMMANDCODE_SCRATCHPAD/promo-zh" zh
bash docs/video/production/render.sh "$COMMANDCODE_SCRATCHPAD/promo-en" en
```

The second argument selects `en` or `zh` (defaults to `en`). The script writes a language-suffixed silent MP4, matching `poster_en.jpg` or `poster_zh.jpg`, and the matching `voiceover_en.srt` or `voiceover_zh.srt`. The English and Chinese renders use separate paths, so rendering one will not overwrite the other. Use the SRT in your preferred speech synthesis or editing software.

## Storyboard and voiceover text

| Time | English on-screen text | English narration |
|---|---|---|
| 0–5 s | HDRViewer for Mac · See more in every image | HDRViewer for Mac. Explore every image. |
| 5–11 s | Browse your folders · Filmstrip · full-size preview | Browse folders with a filmstrip and full-size previews. |
| 11–17 s | Understand every highlight · Histogram · content headroom | See HDR highlights with clear headroom and histogram insights. |
| 17–23 s | Optional SDR-to-HDR enhancement | Optionally enhance SDR stills with local SDR-to-HDR processing. |
| 23–28 s | Find the image you want · Visual grid · filters · sorting | Find images fast with a visual grid, filters, and sorting. |
| 28–33 s | More ways to see HDR · HEIF · AVIF · Ultra HDR · RAW | Open HEIF, AVIF, Ultra HDR, RAW, and more. |
| 33–41 s | Choose your appearance · Light mode · Dark mode | Choose the look that feels right. Light or dark. |
| 41–45 s | HDRViewer for Mac · See more in every image | Fine-tune your image. Save HDR or SDR. HDRViewer for Mac. See more in every image. |

| 时间 | 中文画面文字 | 中文旁白稿 |
|---|---|---|
| 0–5 秒 | HDRViewer for Mac · 浏览图像，也看懂图像 | HDRViewer for Mac，探索每一张影像。 |
| 5–11 秒 | 浏览你的图像库 · 胶片栏 · 大图预览 | 浏览文件夹，胶片栏与大图预览自然衔接。 |
| 11–17 秒 | 看清每一处高光 · 直方图 · 内容 Headroom | 通过 Headroom 与直方图，读懂 HDR 高光与显示范围。 |
| 17–23 秒 | 可选 SDR 转 HDR 增强 · 仅适用于 SDR 静态图像 | 可选 SDR 转 HDR 增强，仅适用于 SDR 静态图像。 |
| 23–28 秒 | 快速找到想看的照片 · 网格 · 筛选 · 排序 | 用网格、筛选和排序，快速找到想看的照片。 |
| 28–33 秒 | 多种格式，尽览 HDR · HEIF · AVIF · Ultra HDR · RAW | 支持 HEIF、AVIF、Ultra HDR、RAW 等多种格式。 |
| 33–41 秒 | 选择适合你的外观 · 浅色模式 · 深色模式 | 选择你喜欢的外观：浅色或深色；在设置中切换浅色与深色外观。 |
| 41–45 秒 | HDRViewer for Mac · 让每一张影像都呈现更多细节 | 微调画面，保存为 HDR 或 SDR。HDRViewer for Mac，让每一张影像都呈现更多细节。 |

The SDR→HDR card shows the real control in the app; narration describes it as optional and limited to SDR still images. The format card names supported formats and does not claim that every format supports every HDR feature. The appearance shots come from the running Debug app with a sample photo from `Tests/Fixtures/Sample` (Vincentme, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)); the closing card credits the sample photography and notes cropping. No third-party music is used.

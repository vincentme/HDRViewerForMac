import AppKit
import CoreGraphics
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let language = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "en"
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

let englishScenes: [(String?, String, String, String, String)] = [
    (nil, "HDRViewer for Mac", "See more in every image", "A native HDR image viewer for macOS", "HDRViewer for Mac. Explore every image."),
    ("docs/images/loupe.png", "Browse your folders", "Filmstrip · full-size preview", "Move naturally through your image library", "Browse folders with a filmstrip and full-size previews."),
    ("docs/images/loupe.png", "Understand every highlight", "Histogram · content headroom", "See the image and its display range", "See HDR highlights with clear headroom and histogram insights."),
    ("docs/video/production/assets/app-light-sdr2hdr.png", "Optional SDR-to-HDR enhancement", "Local processing for SDR still images", "An adjustable effect, not recovered HDR data", "Optionally enhance SDR stills with local SDR-to-HDR processing."),
    ("docs/video/production/assets/app-grid-dark.png", "Find the image you want", "Visual grid · filters · sorting", "Browse a folder at a glance", "Find images fast with a visual grid, filters, and sorting."),
    (nil, "More ways to see HDR", "HEIF · AVIF · Ultra HDR · RAW", "Also supports HDR stills, animations, and more", "Open HEIF, AVIF, Ultra HDR, RAW, and more."),
    ("docs/video/production/assets/app-light-sdr2hdr.png", "Choose your appearance", "Light mode", "Follow system, light, or dark", "Choose the look that feels right. Light or dark."),
    ("docs/video/production/assets/app-dark-sdr2hdr.png", "Choose your appearance", "Dark mode", "Switch appearances in Settings", "Choose the look that feels right. Light or dark."),
    ("docs/images/loupe.png", "HDRViewer for Mac", "See more in every image", "Photo samples: Vincentme · CC BY 4.0", "Fine-tune your image. Save HDR or SDR. HDRViewer for Mac. See more in every image.")
]
let chineseScenes: [(String?, String, String, String, String)] = [
    (nil, "HDRViewer for Mac", "浏览图像，也看懂图像", "原生 macOS HDR 图像浏览器", "HDRViewer for Mac，探索每一张影像。"),
    ("docs/images/loupe.png", "浏览你的图像库", "胶片栏 · 大图预览", "在文件夹中顺畅浏览", "浏览文件夹，胶片栏与大图预览自然衔接。"),
    ("docs/images/loupe.png", "看清每一处高光", "直方图 · 内容 Headroom", "了解图像范围与显示能力", "通过 Headroom 与直方图，读懂 HDR 高光与显示范围。"),
    ("docs/video/production/assets/app-light-sdr2hdr.png", "可选 SDR 转 HDR 增强", "本地处理 SDR 静态图像", "可调节效果，并非恢复原始 HDR", "可选 SDR 转 HDR 增强，仅适用于 SDR 静态图像。"),
    ("docs/video/production/assets/app-grid-dark.png", "快速找到想看的照片", "网格 · 筛选 · 排序", "一眼浏览整个文件夹", "用网格、筛选和排序，快速找到想看的照片。"),
    (nil, "多种格式，尽览 HDR", "HEIF · AVIF · Ultra HDR · RAW", "支持 HDR 静态图、动画等内容", "支持 HEIF、AVIF、Ultra HDR、RAW 等多种格式。"),
    ("docs/video/production/assets/app-light-sdr2hdr.png", "选择适合你的外观", "浅色模式", "跟随系统，或选择浅色与深色", "选择你喜欢的外观：浅色或深色。"),
    ("docs/video/production/assets/app-dark-sdr2hdr.png", "选择适合你的外观", "深色模式", "在设置中切换外观", "在设置中切换浅色与深色外观。"),
    ("docs/images/loupe.png", "HDRViewer for Mac", "让每一张影像都呈现更多细节", "照片样片：Vincentme · CC BY 4.0", "微调画面，保存为 HDR 或 SDR。HDRViewer for Mac，让每一张影像都呈现更多细节。照片样片：Vincentme，CC BY 4.0。")
]
let scenes = language == "zh" ? chineseScenes : englishScenes

func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(calibratedRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func text(_ value: String, x: CGFloat, y: CGFloat, width: CGFloat, size: CGFloat, weight: NSFont.Weight, tint: NSColor, tracking: CGFloat = 0) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byWordWrapping
    (value as NSString).draw(in: NSRect(x: x, y: y, width: width, height: 160), withAttributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: tint,
        .paragraphStyle: paragraph,
        .kern: tracking
    ])
}

func draw(_ image: CGImage, in rect: CGRect, context: CGContext) {
    context.saveGState()
    context.interpolationQuality = .high
    context.draw(image, in: rect)
    context.restoreGState()
}

for (index, scene) in scenes.enumerated() {
    let frame = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1920, pixelsHigh: 1080, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: frame)
    guard let context = NSGraphicsContext.current?.cgContext else { fatalError("Could not create graphics context") }
    let background = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [color(0x18202D).cgColor, color(0x080B11).cgColor] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(background, start: CGPoint(x: 1920, y: 1080), end: CGPoint(x: 0, y: 0), options: [])

    if let imageName = scene.0 {
        let imageURL = root.appendingPathComponent(imageName)
        guard let image = NSImage(contentsOf: imageURL), let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { fatalError("Missing image: \(imageURL.path)") }
        let imageBox = CGRect(x: 60, y: 120, width: 1330, height: 840)
        let scale = min(imageBox.width / CGFloat(cgImage.width), imageBox.height / CGFloat(cgImage.height))
        let size = CGSize(width: CGFloat(cgImage.width) * scale, height: CGFloat(cgImage.height) * scale)
        draw(cgImage, in: CGRect(x: imageBox.midX - size.width / 2, y: imageBox.midY - size.height / 2, width: size.width, height: size.height), context: context)
    } else {
        let iconURL = root.appendingPathComponent("HDRViewer/Assets.xcassets/AppIcon.appiconset/icon_512x512.png")
        if let icon = NSImage(contentsOf: iconURL), let cgImage = icon.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            draw(cgImage, in: CGRect(x: 188, y: 554, width: 190, height: 190), context: context)
        }
        if index == 5 {
            let formats = ["HEIF", "AVIF", "ULTRA HDR", "RAW", "HDR / SDR"]
            for (item, title) in formats.enumerated() {
                let rect = CGRect(x: CGFloat(200 + item * 310), y: 350, width: 280, height: 88)
                let path = NSBezierPath(roundedRect: rect, xRadius: 16, yRadius: 16)
                color(0x202A38).setFill()
                path.fill()
                color(0xFFFFFF, alpha: 0.15).setStroke()
                path.lineWidth = 1
                path.stroke()
                text(title, x: rect.minX + 14, y: 250, width: rect.width - 28, size: 20, weight: .semibold, tint: color(0xF4F2EE))
            }
        }
    }

    let title = scene.0 == nil
    if index == 5 {
        let formatHeading = language == "zh" ? "多种格式，尽览 HDR" : scene.1
        let formatSubtitle = language == "zh" ? "HEIF · AVIF · Ultra HDR · RAW" : scene.2
        let formatDetail = language == "zh" ? "支持 HDR 静态图、动画等内容" : scene.3
        text(formatHeading, x: 460, y: 820, width: 1250, size: language == "zh" ? 48 : 52, weight: .semibold, tint: color(0xF5F3F0))
        text(formatSubtitle, x: 464, y: 760, width: 1200, size: 28, weight: .medium, tint: color(0xC9CFD7))
        text(formatDetail, x: 464, y: 716, width: 1200, size: 18, weight: .regular, tint: color(0x9AA3AE))
    } else if title {
        text(scene.1, x: 460, y: 390, width: 1150, size: 58, weight: .semibold, tint: color(0xF5F3F0))
        text(scene.2, x: 464, y: 326, width: 1050, size: 30, weight: .medium, tint: color(0xC9CFD7))
        text(scene.3, x: 464, y: 282, width: 1050, size: 18, weight: .regular, tint: color(0x9AA3AE))
    } else {
        text(scene.1, x: 1450, y: 770, width: 390, size: 32, weight: .semibold, tint: color(0xF5F3F0))
        text(scene.2, x: 1450, y: 674, width: 390, size: 23, weight: .medium, tint: color(0xC9CFD7))
        text(scene.3, x: 1450, y: 590, width: 390, size: 17, weight: .regular, tint: color(0x9AA3AE))
        if index > 0 && index < scenes.count - 1 {
            text(String(format: "%02d / 07", index), x: 1450, y: 440, width: 180, size: 18, weight: .medium, tint: color(0xE0A574))
        }
    }

    NSGraphicsContext.current?.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    let data = frame.representation(using: .png, properties: [:])!
    try data.write(to: output.appendingPathComponent(String(format: "scene-%02d.png", index + 1)))
}

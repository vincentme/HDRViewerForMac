import Foundation
import ImageIO
import CoreGraphics
import CoreImage

enum ImageLoadError: LocalizedError {
    case cannotOpen
    case cannotDecode
    case cancelled

    var errorDescription: String? {
        switch self {
        case .cannotOpen:
            return L10n.t("无法打开文件", "Could not open file")
        case .cannotDecode:
            return L10n.t("无法解码图像", "Could not decode image")
        case .cancelled:
            return L10n.t("已取消解码", "Decoding cancelled")
        }
    }
}

/// 解码结果。`image` 仍处于文件声明的色彩空间（PQ/HLG/sRGB/P3/线性），
/// 由 `CIContext` 在渲染到 `rgba16Float` 纹理时统一转到线性 BT.2020。
struct LoadedImage {
    let image: CIImage
    let metadata: ImageMetadata
    /// 多帧内容的逐帧来源；单帧为 nil。`image` 始终是第 0 帧。
    var frames: FrameProvider? = nil
}

enum DecodePreferences {
    static let selfFusionKey = "HDRViewer.useSelfFusion"
    static let maxDecodeDimensionKey = "HDRViewer.maxDecodeDimension"

    /// 大图首帧的代理尺寸；扫描完成后先按这个尺寸出图，1:1 再请求全尺寸。
    /// 4096 在 5K/6K 屏的适应窗口下仍有足够细节，内存仍远低于 48MP 全尺寸。
    static let previewMaxDimension = 4096
    /// 超过这个像素数的大图才走两阶段预览，避免普通 12MP 图也被降采样。
    static let proxyPixelThreshold = 16_000_000

    /// 默认使用自研的 ISO 21496-1 融合；失败时自动回退到 ImageIO。
    static var useSelfFusion: Bool {
        UserDefaults.standard.object(forKey: selfFusionKey) as? Bool ?? true
    }

    /// 大图解码的长边上限，0 表示全尺寸；默认按渲染器纹理上限做代理解码。
    static var maxDecodeDimension: Int {
        guard UserDefaults.standard.object(forKey: maxDecodeDimensionKey) != nil else {
            return JXLImageDecoder.defaultProxyMaxDimension
        }
        return max(0, UserDefaults.standard.integer(forKey: maxDecodeDimensionKey))
    }

    static func setMaxDecodeDimension(_ value: Int) {
        if value > 0 {
            UserDefaults.standard.set(value, forKey: maxDecodeDimensionKey)
        } else {
            UserDefaults.standard.set(0, forKey: maxDecodeDimensionKey)
        }
    }
}

enum DecodePipeline {
    /// 与缓存、UI 无关的单次解码入口。
    /// `preferSelfFusion` 默认跟随设置；测试用它对比「自融合」与「ImageIO HDR 解码」。
    /// `rawExtendedDynamicRangeAmount` 只对 RAW 生效，决定 `CIRAWFilter` 的高光余量。
    static func decode(
        url: URL,
        isCancelled: @escaping () -> Bool = { false },
        preferSelfFusion: Bool = DecodePreferences.useSelfFusion,
        maxDimension: Int = DecodePreferences.maxDecodeDimension,
        rawExtendedDynamicRangeAmount: Float = ViewPreferences.rawExtendedDynamicRangeAmount
    ) throws -> LoadedImage {
        let ext = url.pathExtension.lowercased()

        if ext == "jxl" {
            do {
                return try JXLImageDecoder.decode(
                    url: url,
                    isCancelled: isCancelled,
                    maxDimension: maxDimension
                )
            } catch JXLDecodeError.cancelled {
                throw ImageLoadError.cancelled
            }
        }

        if isCancelled() { throw ImageLoadError.cancelled }

        if RawImageDecoder.supportedExtensions.contains(ext) {
            do {
                return try RawImageDecoder.decode(
                    url: url,
                    extendedDynamicRangeAmount: rawExtendedDynamicRangeAmount
                )
            } catch {
                NSLog("[HDRViewer] raw decode failed \(url.lastPathComponent): \(error.localizedDescription); fallback to ImageIO")
                return try decodeWithImageIO(
                    url: url,
                    preferSelfFusion: preferSelfFusion,
                    maxDimension: maxDimension
                )
            }
        }

        if ext == "jpg" || ext == "jpeg" {
            if let ultraHDR = try? UltraHDRImageDecoder.decode(url: url) {
                return ultraHDR
            }
        }

        if isCancelled() { throw ImageLoadError.cancelled }
        return try decodeWithImageIO(
            url: url,
            preferSelfFusion: preferSelfFusion,
            maxDimension: maxDimension
        )
    }

    // MARK: - ImageIO

    private static func decodeWithImageIO(
        url: URL,
        preferSelfFusion: Bool,
        maxDimension: Int
    ) throws -> LoadedImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ImageLoadError.cannotOpen
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let sourceWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let sourceHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let factor = subsampleFactor(
            width: sourceWidth,
            height: sourceHeight,
            maxDimension: maxDimension
        )

        if preferSelfFusion,
           let fused = decodeWithGainMapFusion(
               url: url,
               source: source,
               properties: properties,
               sourceWidth: sourceWidth,
               sourceHeight: sourceHeight,
               maxDimension: maxDimension
           ) {
            return fused
        }

        var hdrOptions: [CFString: Any] = [
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR
        ]
        if factor > 1 {
            hdrOptions[kCGImageSourceSubsampleFactor] = factor
        }
        if #available(macOS 26.0, *) {
            hdrOptions[kCGImageSourceDecodeRequestOptions] = [
                kCGComputeHDRStats: true
            ]
        }

        var cgImage: CGImage?
        if #available(macOS 15.0, *) {
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, hdrOptions as CFDictionary)
        }
        if cgImage == nil, factor > 1 {
            // HDR + subsampling 组合不可用时，至少保住低分辨率首帧。
            cgImage = CGImageSourceCreateImageAtIndex(
                source,
                0,
                [kCGImageSourceSubsampleFactor: factor] as CFDictionary
            )
        }
        if cgImage == nil {
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let cgImage else {
            throw ImageLoadError.cannotDecode
        }

        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? cgImage.width
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? cgImage.height
        let proxyFactor = resolvedProxyFactor(
            sourceWidth: width,
            sourceHeight: height,
            cgImage: cgImage,
            fallback: factor
        )
        let orientationRaw = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: orientationRaw) ?? .up

        let hasAlpha: Bool
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            hasAlpha = false
        default:
            hasAlpha = true
        }

        let contentHeadroom: Float
        if #available(macOS 15.0, *) {
            contentHeadroom = max(cgImage.contentHeadroom, 1.0)
        } else {
            contentHeadroom = 1.0
        }

        // float 容器（EXR、Radiance、float TIFF）没有增益图也没有 CICP 元数据，
        // ImageIO 报 0，动态范围只在像素里；用峰值统计补齐。
        let ciImage = CIImage(cgImage: cgImage)
        let isFloatContainer = cgImage.bitmapInfo.contains(.floatComponents)
        let resolvedHeadroom: Float
        if isFloatContainer, contentHeadroom <= 1.0 {
            resolvedHeadroom = HeadroomEstimator.peakHeadroom(of: ciImage)
        } else {
            resolvedHeadroom = contentHeadroom
        }

        var gainMapSummary: GainMapSummary?
        if let info = gainMapAuxiliaryInfo(source),
           let cgMetadata = imageMetadata(info[kCGImageAuxiliaryDataInfoMetadata]),
           let parsed = GainMapMetadata.parse(cgMetadata) {
            gainMapSummary = GainMapSummary(source: L10n.t("ISO 21496-1（ImageIO）", "ISO 21496-1 (ImageIO)"), metadata: parsed)
        }

        let frameCount = CGImageSourceGetCount(source)
        let metadata = ImageMetadataBuilder.make(
            width: width,
            height: height,
            bitDepth: cgImage.bitsPerComponent,
            hasAlpha: hasAlpha,
            frameCount: frameCount,
            frameDelays: frameDelays(source, count: frameCount),
            loopCount: animationLoopCount(source),
            proxyFactor: proxyFactor,
            colorSpaceName: colorSpaceName(for: cgImage, properties: properties),
            contentHeadroom: resolvedHeadroom,
            orientation: orientation,
            gainMap: gainMapSummary,
            exif: ExifSummary.parse(properties),
            sourceBitDepth: (properties?[kCGImagePropertyDepth] as? NSNumber)?.intValue
        )

        NSLog("[HDRViewer] decoded \(url.lastPathComponent) \(width)x\(height) depth=\(cgImage.bitsPerComponent) headroom=\(resolvedHeadroom) space=\(metadata.colorSpaceName) proxy=\(proxyFactor)")

        return LoadedImage(
            image: ciImage,
            metadata: metadata,
            frames: ImageIOFrameProvider(source: source)
        )
    }

    /// 逐帧读取 GIF / APNG / WebP / HEICS 的显示时长（秒）。
    private static func frameDelays(_ source: CGImageSource, count: Int) -> [Double] {
        guard count > 1 else { return [] }
        return (0..<count).map { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            return animationDelay(from: properties) ?? 0
        }
    }

    private static func animationDelay(from properties: [CFString: Any]?) -> Double? {
        guard let properties else { return nil }
        func value(_ dictionary: CFString, _ key: CFString) -> Double? {
            (properties[dictionary] as? [CFString: Any])?[key] as? Double
        }
        // GIF/WebP 的 unclamped 值精度更高；APNG 用 PNG 字典承载。
        return value(kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime)
            ?? value(kCGImagePropertyGIFDictionary, kCGImagePropertyGIFDelayTime)
            ?? value(kCGImagePropertyWebPDictionary, kCGImagePropertyWebPDelayTime)
            ?? value(kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime)
            ?? value(kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGDelayTime)
            ?? value(kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSDelayTime)
    }

    private static func animationLoopCount(_ source: CGImageSource) -> Int {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return 0
        }
        func value(_ dictionary: CFString, _ key: CFString) -> Int? {
            ((properties[dictionary] as? [CFString: Any])?[key] as? NSNumber)?.intValue
        }
        return value(kCGImagePropertyGIFDictionary, kCGImagePropertyGIFLoopCount)
            ?? value(kCGImagePropertyWebPDictionary, kCGImagePropertyWebPLoopCount)
            ?? value(kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGLoopCount)
            ?? value(kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSLoopCount)
            ?? 0
    }

    /// ISO 21496-1 / HDRToneMap 增益图自融合；没有增益图或融合失败时返回 nil。
    private static func decodeWithGainMapFusion(
        url: URL,
        source: CGImageSource,
        properties: [CFString: Any]?,
        sourceWidth: Int,
        sourceHeight: Int,
        maxDimension: Int
    ) -> LoadedImage? {
        guard let info = gainMapAuxiliaryInfo(source),
              let cgMetadata = imageMetadata(info[kCGImageAuxiliaryDataInfoMetadata]),
              let gainMapMetadata = GainMapMetadata.parse(cgMetadata)
        else { return nil }

        let factor = subsampleFactor(
            width: sourceWidth,
            height: sourceHeight,
            maxDimension: maxDimension
        )
        var baseOptions: [CFString: Any] = [:]
        if factor > 1 {
            baseOptions[kCGImageSourceSubsampleFactor] = factor
        }
        guard let gainImage = CIImage(contentsOf: url, options: [.auxiliaryHDRGainMap: true]),
              let baseCG = CGImageSourceCreateImageAtIndex(
                  source,
                  0,
                  baseOptions.isEmpty ? nil : baseOptions as CFDictionary
              ),
              let fused = GainMapFusion.apply(
                  base: CIImage(cgImage: baseCG),
                  gainMap: gainImage,
                  metadata: gainMapMetadata
              )
        else {
            NSLog("[HDRViewer] gain map fusion failed \(url.lastPathComponent); fallback to ImageIO")
            return nil
        }

        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? baseCG.width
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? baseCG.height
        let proxyFactor = resolvedProxyFactor(
            sourceWidth: width,
            sourceHeight: height,
            cgImage: baseCG,
            fallback: factor
        )
        let orientationRaw = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: orientationRaw) ?? .up

        let hasAlpha: Bool
        switch baseCG.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            hasAlpha = false
        default:
            hasAlpha = true
        }

        let headroom = max(gainMapMetadata.alternateHeadroomLinear, 1)
        let frameCount = CGImageSourceGetCount(source)
        let metadata = ImageMetadataBuilder.make(
            width: width,
            height: height,
            // base 位深是源精度；融合在浮点内核里完成，渲染到 16-bit 浮点纹理。
            bitDepth: 16,
            hasAlpha: hasAlpha,
            frameCount: frameCount,
            frameDelays: frameDelays(source, count: frameCount),
            loopCount: animationLoopCount(source),
            proxyFactor: proxyFactor,
            colorSpaceName: colorSpaceName(for: baseCG, properties: properties),
            contentHeadroom: headroom,
            orientation: orientation,
            gainMap: GainMapSummary(source: L10n.t("ISO 21496-1 自融合", "ISO 21496-1 self-fusion"), metadata: gainMapMetadata),
            exif: ExifSummary.parse(properties),
            sourceBitDepth: (properties?[kCGImagePropertyDepth] as? NSNumber)?.intValue
                ?? baseCG.bitsPerComponent
        )

        NSLog("[HDRViewer] gain map fusion \(url.lastPathComponent) base=\(gainMapMetadata.baseHeadroom) alt=\(gainMapMetadata.alternateHeadroom) min=\(gainMapMetadata.gainMapMin) max=\(gainMapMetadata.gainMapMax) gamma=\(gainMapMetadata.gamma) headroom=\(headroom) proxy=\(proxyFactor)")

        return LoadedImage(
            image: fused,
            metadata: metadata,
            frames: ImageIOFrameProvider(source: source)
        )
    }

    private static func gainMapAuxiliaryInfo(_ source: CGImageSource) -> [CFString: Any]? {
        for type in [kCGImageAuxiliaryDataTypeISOGainMap, kCGImageAuxiliaryDataTypeHDRGainMap] {
            guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, type) as? [CFString: Any] else {
                continue
            }
            if imageMetadata(info[kCGImageAuxiliaryDataInfoMetadata]) != nil {
                return info
            }
        }
        return nil
    }

    /// Swift 不允许从 Any 条件转换到 CGImageMetadata，只能按 CFTypeID 判断后强制拿到对象。
    private static func imageMetadata(_ value: Any?) -> CGImageMetadata? {
        guard let value, CFGetTypeID(value as CFTypeRef) == CGImageMetadataGetTypeID() else { return nil }
        return unsafeBitCast(value as AnyObject, to: CGImageMetadata.self)
    }

    private static func subsampleFactor(width: Int, height: Int, maxDimension: Int) -> Int {
        guard maxDimension > 0, width > 0, height > 0 else { return 1 }
        let longest = max(width, height)
        guard longest > maxDimension else { return 1 }
        // ImageIO 的 subsample factor 实际按 1/2/4/8 的幂生效，直接传 6 会被当成 4，
        // 结果比请求的尺寸大；这里向上取到 2 的幂，保证代理不超过目标长边。
        let ratio = Double(longest) / Double(maxDimension)
        var factor = 1
        while Double(factor) < ratio { factor <<= 1 }
        return max(factor, 1)
    }

    private static func resolvedProxyFactor(
        sourceWidth: Int,
        sourceHeight: Int,
        cgImage: CGImage,
        fallback: Int
    ) -> Int {
        let sourceLongest = max(sourceWidth, sourceHeight)
        let decodedLongest = max(cgImage.width, cgImage.height)
        guard sourceLongest > 0, decodedLongest > 0 else { return max(fallback, 1) }
        return max(1, Int((Double(sourceLongest) / Double(decodedLongest)).rounded()))
    }

    private static func colorSpaceName(
        for cgImage: CGImage,
        properties: [CFString: Any]? = nil
    ) -> String {
        if let name = cgImage.colorSpace?.name as String? {
            return name
        }
        // HDR 解码出的 CGImage 可能没有命名色彩空间，退回文件里的 ICC 配置名。
        if let profile = properties?[kCGImagePropertyProfileName] as? String, !profile.isEmpty {
            return profile
        }
        guard let colorSpace = cgImage.colorSpace else {
            return "Unknown"
        }

        switch colorSpace.model {
        case .rgb:
            return "RGB (unnamed)"
        case .monochrome:
            return "Gray"
        case .cmyk:
            return "CMYK"
        case .lab:
            return "Lab"
        default:
            return "Color model \(colorSpace.model.rawValue)"
        }
    }
}

import Foundation
import ImageIO
import CoreGraphics
import CoreImage

enum ImageLoadError: LocalizedError {
    case cannotOpen
    case cannotDecode

    var errorDescription: String? {
        switch self {
        case .cannotOpen:
            return "无法打开文件"
        case .cannotDecode:
            return "无法解码图像"
        }
    }
}

struct LoadedImage {
    let image: CIImage
    let metadata: ImageMetadata
}

enum DecodePreferences {
    static let selfFusionKey = "HDRViewer.useSelfFusion"

    /// 默认使用自研的 ISO 21496-1 融合；失败时自动回退到 ImageIO。
    static var useSelfFusion: Bool {
        UserDefaults.standard.object(forKey: selfFusionKey) as? Bool ?? true
    }
}

final class ImageLoader {
    private let queue = DispatchQueue(label: "com.yunlu.HDRViewer.decode", qos: .userInitiated)
    private var generation: UInt64 = 0

    func load(url: URL, completion: @escaping (Result<LoadedImage, Error>) -> Void) {
        generation &+= 1
        let currentGeneration = generation

        queue.async { [weak self] in
            let result = Result { try Self.decode(url: url) }

            DispatchQueue.main.async {
                guard let self, self.generation == currentGeneration else { return }
                completion(result)
            }
        }
    }

    private static func decode(url: URL) throws -> LoadedImage {
        let ext = url.pathExtension.lowercased()

        if ext == "jxl" {
            return try JXLImageDecoder.decode(url: url)
        }
        if RawImageDecoder.supportedExtensions.contains(ext) {
            do {
                return try RawImageDecoder.decode(url: url)
            } catch {
                NSLog("[HDRViewer] raw decode failed \(url.lastPathComponent): \(error.localizedDescription); fallback to ImageIO")
                return try decodeWithImageIO(url: url)
            }
        }
        if ext == "jpg" || ext == "jpeg" {
            if let ultraHDR = try? UltraHDRImageDecoder.decode(url: url) {
                return ultraHDR
            }
        }

        return try decodeWithImageIO(url: url)
    }

    private static func decodeWithImageIO(url: URL) throws -> LoadedImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ImageLoadError.cannotOpen
        }

        if DecodePreferences.useSelfFusion, let fused = decodeWithGainMapFusion(url: url, source: source) {
            return fused
        }

        var hdrOptions: [CFString: Any] = [
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR
        ]
        if #available(macOS 26.0, *) {
            hdrOptions[kCGImageSourceDecodeRequestOptions] = [
                kCGComputeHDRStats: true
            ]
        }

        var cgImage: CGImage?
        if #available(macOS 15.0, *) {
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, hdrOptions as CFDictionary)
        }
        if cgImage == nil {
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let cgImage else {
            throw ImageLoadError.cannotDecode
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? cgImage.width
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? cgImage.height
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

        var gainMapSummary: GainMapSummary?
        if let info = gainMapAuxiliaryInfo(source),
           let cgMetadata = imageMetadata(info[kCGImageAuxiliaryDataInfoMetadata]),
           let parsed = GainMapMetadata.parse(cgMetadata) {
            gainMapSummary = GainMapSummary(source: "ISO 21496-1（ImageIO）", metadata: parsed)
        }

        let metadata = ImageMetadata(
            width: width,
            height: height,
            bitDepth: cgImage.bitsPerComponent,
            hasAlpha: hasAlpha,
            frameCount: CGImageSourceGetCount(source),
            colorSpaceName: colorSpaceName(for: cgImage),
            contentHeadroom: contentHeadroom,
            orientation: orientation,
            gainMap: gainMapSummary
        )

        NSLog("[HDRViewer] decoded \(url.lastPathComponent) \(width)x\(height) depth=\(cgImage.bitsPerComponent) headroom=\(contentHeadroom) space=\(metadata.colorSpaceName)")

        return LoadedImage(image: CIImage(cgImage: cgImage), metadata: metadata)
    }

    /// ISO 21496-1 / HDRToneMap 增益图自融合；没有增益图或融合失败时返回 nil。
    private static func decodeWithGainMapFusion(url: URL, source: CGImageSource) -> LoadedImage? {
        guard let info = gainMapAuxiliaryInfo(source),
              let cgMetadata = Self.imageMetadata(info[kCGImageAuxiliaryDataInfoMetadata]),
              let gainMapMetadata = GainMapMetadata.parse(cgMetadata)
        else { return nil }

        guard let gainImage = CIImage(contentsOf: url, options: [.auxiliaryHDRGainMap: true]),
              let baseCG = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let fused = GainMapFusion.apply(
                  base: CIImage(cgImage: baseCG),
                  gainMap: gainImage,
                  metadata: gainMapMetadata
              )
        else {
            NSLog("[HDRViewer] gain map fusion failed \(url.lastPathComponent); fallback to ImageIO")
            return nil
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? baseCG.width
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? baseCG.height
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
        let metadata = ImageMetadata(
            width: width,
            height: height,
            bitDepth: baseCG.bitsPerComponent,
            hasAlpha: hasAlpha,
            frameCount: CGImageSourceGetCount(source),
            colorSpaceName: colorSpaceName(for: baseCG),
            contentHeadroom: headroom,
            orientation: orientation,
            gainMap: GainMapSummary(source: "ISO 21496-1 自融合", metadata: gainMapMetadata)
        )

        NSLog("[HDRViewer] gain map fusion \(url.lastPathComponent) base=\(gainMapMetadata.baseHeadroom) alt=\(gainMapMetadata.alternateHeadroom) min=\(gainMapMetadata.gainMapMin) max=\(gainMapMetadata.gainMapMax) gamma=\(gainMapMetadata.gamma) headroom=\(headroom)")

        return LoadedImage(image: fused, metadata: metadata)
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

    private static func colorSpaceName(for cgImage: CGImage) -> String {
        guard let colorSpace = cgImage.colorSpace else {
            return "Unknown"
        }

        if let name = colorSpace.name as String? {
            return name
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

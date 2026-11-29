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

        let metadata = ImageMetadata(
            width: width,
            height: height,
            bitDepth: cgImage.bitsPerComponent,
            hasAlpha: hasAlpha,
            frameCount: CGImageSourceGetCount(source),
            colorSpaceName: colorSpaceName(for: cgImage),
            contentHeadroom: contentHeadroom,
            orientation: orientation
        )

        NSLog("[HDRViewer] decoded \(url.lastPathComponent) \(width)x\(height) depth=\(cgImage.bitsPerComponent) headroom=\(contentHeadroom) space=\(metadata.colorSpaceName)")

        return LoadedImage(image: CIImage(cgImage: cgImage), metadata: metadata)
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

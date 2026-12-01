import Foundation
import CoreImage
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum ImageExportFormat {
    case hdrPNG
    case sdrPNG
    case sdrJPEG

    var fileExtension: String {
        switch self {
        case .hdrPNG, .sdrPNG: return "png"
        case .sdrJPEG: return "jpg"
        }
    }

    var displayName: String {
        switch self {
        case .hdrPNG: return L10n.t("HDR PNG（16-bit PQ）", "HDR PNG (16-bit PQ)")
        case .sdrPNG: return L10n.t("SDR PNG（8-bit）", "SDR PNG (8-bit)")
        case .sdrJPEG: return L10n.t("SDR JPEG", "SDR JPEG")
        }
    }
}

enum ImageExportError: LocalizedError {
    case invalidImage
    case cannotEncode
    case cannotWrite

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return L10n.t("无法准备导出图像", "Could not prepare the image for export")
        case .cannotEncode:
            return L10n.t("无法编码图像", "Could not encode the image")
        case .cannotWrite:
            return L10n.t("无法写入文件", "Could not write the file")
        }
    }
}

/// 把当前 CIImage + 可选 gain map + 调整参数写成文件。
/// HDR 输出是线性 BT.2020 → 16-bit PNG（BT.2020 PQ）；SDR 输出做 1× 显示 tone map。
final class ImageExportService {
    static let shared = ImageExportService()

    private let queue = DispatchQueue(
        label: "com.yunlu.HDRViewer.imageExport",
        qos: .userInitiated
    )
    private let workingColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private let pq = CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
    private let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!,
        .outputColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!,
        .cacheIntermediates: false
    ])
    /// 导出不超过这个长边，避免 8K 全尺寸浮点缓冲把内存打满。
    private let maxExportDimension = 4096

    private init() {}

    func export(
        image: CIImage,
        orientation: CGImagePropertyOrientation,
        gainMap: SDRToHDRGainMap?,
        strength: Float,
        adjustments: ImageAdjustments,
        format: ImageExportFormat,
        to url: URL,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let result = Result {
                try self.write(
                    image: image,
                    orientation: orientation,
                    gainMap: gainMap,
                    strength: strength,
                    adjustments: adjustments,
                    format: format,
                    to: url
                )
            }
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    private func write(
        image: CIImage,
        orientation: CGImagePropertyOrientation,
        gainMap: SDRToHDRGainMap?,
        strength: Float,
        adjustments: ImageAdjustments,
        format: ImageExportFormat,
        to url: URL
    ) throws {
        let oriented = image.oriented(forExifOrientation: Int32(orientation.rawValue))
        let extent = oriented.extent
        guard extent.width > 0, extent.height > 0 else {
            throw ImageExportError.invalidImage
        }

        let scale = min(1, Double(maxExportDimension) / Double(max(extent.width, extent.height)))
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))
        let scaled = oriented.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let translated = scaled.transformed(by: CGAffineTransform(
            translationX: -scaled.extent.minX,
            y: -scaled.extent.minY
        ))
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)

        var pixels = [Float](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            context.render(
                translated,
                toBitmap: base,
                rowBytes: width * 4 * MemoryLayout<Float>.size,
                bounds: bounds,
                format: .RGBAf,
                colorSpace: workingColorSpace
            )
        }

        let gainScale = (gainMap?.qmax ?? 0) * min(max(strength, 0), 1)
        let clamped = adjustments.clamped()
        let exposureBoost = exp2(clamped.exposure)
        let isHDR = format == .hdrPNG
        let toneMap = !isHDR

        if isHDR {
            var encoded = [UInt16](repeating: 0, count: width * height * 4)
            func encode(_ values: UnsafeBufferPointer<UInt16>?) {
                for y in 0..<height {
                    for x in 0..<width {
                        let index = (y * width + x) * 4
                        let input = SIMD3<Float>(
                            pixels[index],
                            pixels[index + 1],
                            pixels[index + 2]
                        )
                        let rgb = applyAdjustments(
                            input,
                            exposure: exposureBoost,
                            gain: gainValue(
                                atX: x,
                                y: y,
                                width: width,
                                height: height,
                                gainMap: gainMap,
                                values: values
                            ) * gainScale,
                            shadows: clamped.shadows,
                            highlights: clamped.highlights
                        )
                        let q = SIMD3<Float>(
                            pqEncode(max(rgb.x, 0) * 203),
                            pqEncode(max(rgb.y, 0) * 203),
                            pqEncode(max(rgb.z, 0) * 203)
                        )
                        encoded[index] = UInt16(min(max(q.x, 0), 1) * 65535)
                        encoded[index + 1] = UInt16(min(max(q.y, 0), 1) * 65535)
                        encoded[index + 2] = UInt16(min(max(q.z, 0), 1) * 65535)
                        encoded[index + 3] = UInt16(min(max(pixels[index + 3], 0), 1) * 65535)
                    }
                }
            }
            if let gainMap,
               gainMap.data.count >= gainMap.width * gainMap.height * MemoryLayout<UInt16>.stride {
                gainMap.data.withUnsafeBytes { raw in
                    encode(raw.bindMemory(to: UInt16.self))
                }
            } else {
                encode(nil)
            }
            let data = encoded.withUnsafeBufferPointer { Data(buffer: $0) }
            guard let image = makeCGImage(
                data: data,
                width: width,
                height: height,
                bitsPerComponent: 16,
                bytesPerRow: width * 8,
                colorSpace: pq
            ) else {
                throw ImageExportError.cannotEncode
            }
            try write(cgImage: image, format: format, to: url)
        } else {
            var encoded = [UInt8](repeating: 0, count: width * height * 4)
            func encode(_ values: UnsafeBufferPointer<UInt16>?) {
                for y in 0..<height {
                    for x in 0..<width {
                        let index = (y * width + x) * 4
                        let input = SIMD3<Float>(
                            pixels[index],
                            pixels[index + 1],
                            pixels[index + 2]
                        )
                        var rgb = applyAdjustments(
                            input,
                            exposure: exposureBoost,
                            gain: gainValue(
                                atX: x,
                                y: y,
                                width: width,
                                height: height,
                                gainMap: gainMap,
                                values: values
                            ) * gainScale,
                            shadows: clamped.shadows,
                            highlights: clamped.highlights
                        )
                        if toneMap {
                            rgb = toneMapToSDR(rgb)
                        }
                        let srgb = linearBT2020ToSRGB(rgb)
                        encoded[index] = UInt8(min(max(linearToSRGB(srgb.x), 0), 1) * 255)
                        encoded[index + 1] = UInt8(min(max(linearToSRGB(srgb.y), 0), 1) * 255)
                        encoded[index + 2] = UInt8(min(max(linearToSRGB(srgb.z), 0), 1) * 255)
                        encoded[index + 3] = UInt8(min(max(pixels[index + 3], 0), 1) * 255)
                    }
                }
            }
            if let gainMap,
               gainMap.data.count >= gainMap.width * gainMap.height * MemoryLayout<UInt16>.stride {
                gainMap.data.withUnsafeBytes { raw in
                    encode(raw.bindMemory(to: UInt16.self))
                }
            } else {
                encode(nil)
            }
            let data = encoded.withUnsafeBufferPointer { Data(buffer: $0) }
            guard let image = makeCGImage(
                data: data,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                colorSpace: sRGB
            ) else {
                throw ImageExportError.cannotEncode
            }
            try write(cgImage: image, format: format, to: url)
        }
    }

    private func applyAdjustments(
        _ input: SIMD3<Float>,
        exposure: Float,
        gain: Float,
        shadows: Float,
        highlights: Float
    ) -> SIMD3<Float> {
        var rgb = input * exposure
        rgb *= exp2(gain)
        let luma = max(0.2627 * rgb.x + 0.6780 * rgb.y + 0.0593 * rgb.z, 1e-6)
        let shadowMask = 1 - smoothstep(0, 0.75, luma)
        let highlightMask = smoothstep(0.5, 1.5, luma)
        let adjust = min(max(1 + shadows * 0.5 * shadowMask + highlights * 0.5 * highlightMask, 0.1), 4)
        return rgb * adjust
    }

    private func gainValue(
        atX x: Int,
        y: Int,
        width: Int,
        height: Int,
        gainMap: SDRToHDRGainMap?,
        values: UnsafeBufferPointer<UInt16>?
    ) -> Float {
        guard let gainMap, let values, gainMap.width > 0, gainMap.height > 0,
              values.count >= gainMap.width * gainMap.height
        else { return 0 }
        let gx = min(gainMap.width - 1, max(0, Int(Float(x) / Float(width) * Float(gainMap.width))))
        let gy = min(gainMap.height - 1, max(0, Int(Float(y) / Float(height) * Float(gainMap.height))))
        return Float(Float16(bitPattern: values[gy * gainMap.width + gx]))
    }

    private func toneMapToSDR(_ input: SIMD3<Float>) -> SIMD3<Float> {
        let luma = max(0.2627 * input.x + 0.6780 * input.y + 0.0593 * input.z, 1e-6)
        guard luma > 0.75 else { return input }
        let mapped = 0.75 + 0.25 * tanhf((luma - 0.75) / 0.25)
        return input * (mapped / luma)
    }

    private func linearBT2020ToSRGB(_ input: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(
            1.6604910 * input.x - 0.5876411 * input.y - 0.0728499 * input.z,
            -0.1245505 * input.x + 1.1328999 * input.y - 0.0083494 * input.z,
            -0.0181508 * input.x - 0.1005789 * input.y + 1.1187297 * input.z
        )
    }

    private func linearToSRGB(_ value: Float) -> Float {
        let x = max(value, 0)
        return x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1 / 2.4) - 0.055
    }

    private func pqEncode(_ nits: Float) -> Float {
        let m1: Float = 2610 / 16384
        let m2: Float = 2523 / 4096 * 128
        let c1: Float = 3424 / 4096
        let c2: Float = 2413 / 4096 * 32
        let c3: Float = 2392 / 4096 * 32
        let y = powf(min(max(nits, 0), 10000) / 10000, m1)
        return powf((c1 + c2 * y) / (1 + c3 * y), m2)
    }

    private func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    private func makeCGImage(
        data: Data,
        width: Int,
        height: Int,
        bitsPerComponent: Int,
        bytesPerRow: Int,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let alphaInfo: CGImageAlphaInfo = .noneSkipLast
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: bitsPerComponent,
            bitsPerPixel: bitsPerComponent * 4,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: alphaInfo.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private func write(cgImage: CGImage, format: ImageExportFormat, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            format == .sdrJPEG ? UTType.jpeg.identifier as CFString : UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageExportError.cannotWrite
        }

        var properties: [CFString: Any] = [:]
        if format == .sdrJPEG {
            properties[kCGImageDestinationLossyCompressionQuality] = 0.95
        }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ImageExportError.cannotWrite
        }
    }
}

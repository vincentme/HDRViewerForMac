import Foundation
import CoreImage
import CoreGraphics

enum JXLDecodeError: LocalizedError {
    case cannotOpen
    case cannotCreateDecoder
    case cannotDecode

    var errorDescription: String? {
        switch self {
        case .cannotOpen:
            return "无法打开 JXL 文件"
        case .cannotCreateDecoder:
            return "无法创建 JXL 解码器"
        case .cannotDecode:
            return "JXL 解码失败"
        }
    }
}

private final class JXLDownsampleContext {
    let sourceWidth: Int
    let sourceHeight: Int
    let outputWidth: Int
    let outputHeight: Int
    let buffer: UnsafeMutablePointer<UInt16>
    let lock = NSLock()

    init(sourceWidth: Int, sourceHeight: Int, outputWidth: Int, outputHeight: Int) {
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.buffer = UnsafeMutablePointer<UInt16>.allocate(capacity: outputWidth * outputHeight * 4)
    }
}

private let jxlImageOutCallback: JxlImageOutCallback = { opaque, x, y, numPixels, pixels in
    guard let opaque, let pixels else { return }
    let context = Unmanaged<JXLDownsampleContext>.fromOpaque(opaque).takeUnretainedValue()
    let source = pixels.assumingMemoryBound(to: UInt16.self)

    context.lock.lock()
    defer { context.lock.unlock() }

    for index in 0..<numPixels {
        let sourceX = x + index
        let destinationX = sourceX * context.outputWidth / context.sourceWidth
        let destinationY = y * context.outputHeight / context.sourceHeight
        guard destinationX >= 0, destinationX < context.outputWidth,
              destinationY >= 0, destinationY < context.outputHeight else {
            continue
        }
        let sourceOffset = index * 4
        let destinationOffset = (destinationY * context.outputWidth + destinationX) * 4
        context.buffer[destinationOffset] = source[sourceOffset]
        context.buffer[destinationOffset + 1] = source[sourceOffset + 1]
        context.buffer[destinationOffset + 2] = source[sourceOffset + 2]
        context.buffer[destinationOffset + 3] = source[sourceOffset + 3]
    }
}

/// libjxl C API 的最小封装：统一解码到线性 BT.2020、半浮点 RGBA。
/// 通过行回调直接把超大图降采样到 maxDimension，避免 77MP 图像占用 GB 级内存。
final class JXLImageDecoder {
    static func decode(url: URL, maxDimension: Int = 4096) throws -> LoadedImage {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw JXLDecodeError.cannotOpen
        }

        guard let decoder = JxlDecoderCreate(nil) else {
            throw JXLDecodeError.cannotCreateDecoder
        }
        defer { JxlDecoderDestroy(decoder) }

        // 只订阅“informative”事件；NEED_IMAGE_OUT_BUFFER 不需要订阅，会自动返回。
        let events = Int32(0x40 | 0x1000) // BASIC_INFO | FULL_IMAGE
        guard JxlDecoderSubscribeEvents(decoder, events) == JXL_DEC_SUCCESS else {
            throw JXLDecodeError.cannotCreateDecoder
        }

        var colorEncoding = JxlColorEncoding()
        colorEncoding.color_space = JXL_COLOR_SPACE_RGB
        colorEncoding.white_point = JXL_WHITE_POINT_D65
        colorEncoding.primaries = JXL_PRIMARIES_2100
        colorEncoding.transfer_function = JXL_TRANSFER_FUNCTION_LINEAR
        colorEncoding.rendering_intent = JXL_RENDERING_INTENT_RELATIVE
        _ = JxlDecoderSetPreferredColorProfile(decoder, &colorEncoding)

        var basicInfo = JxlBasicInfo()
        var sourceWidth = 0
        var sourceHeight = 0
        var callbackContext: JXLDownsampleContext?
        var pixelFormat = JxlPixelFormat(
            num_channels: 4,
            data_type: JXL_TYPE_FLOAT16,
            endianness: JXL_NATIVE_ENDIAN,
            align: 0
        )

        try data.withUnsafeBytes { rawBuffer in
            guard let input = rawBuffer.baseAddress else {
                throw JXLDecodeError.cannotDecode
            }
            JxlDecoderSetInput(decoder, input.assumingMemoryBound(to: UInt8.self), data.count)
            JxlDecoderCloseInput(decoder)

            while true {
                let status = JxlDecoderProcessInput(decoder)

                switch status.rawValue {
                case 0x40: // JXL_DEC_BASIC_INFO
                    guard JxlDecoderGetBasicInfo(decoder, &basicInfo) == JXL_DEC_SUCCESS else {
                        throw JXLDecodeError.cannotDecode
                    }
                    sourceWidth = Int(basicInfo.xsize)
                    sourceHeight = Int(basicInfo.ysize)
                    guard sourceWidth > 0, sourceHeight > 0 else {
                        throw JXLDecodeError.cannotDecode
                    }

                    let scale = min(1.0, Double(maxDimension) / Double(max(sourceWidth, sourceHeight)))
                    let outputWidth = max(1, Int((Double(sourceWidth) * scale).rounded()))
                    let outputHeight = max(1, Int((Double(sourceHeight) * scale).rounded()))
                    callbackContext = JXLDownsampleContext(
                        sourceWidth: sourceWidth,
                        sourceHeight: sourceHeight,
                        outputWidth: outputWidth,
                        outputHeight: outputHeight
                    )

                case 0x5: // JXL_DEC_NEED_IMAGE_OUT_BUFFER
                    guard let callbackContext else {
                        throw JXLDecodeError.cannotDecode
                    }
                    let opaque = Unmanaged.passUnretained(callbackContext).toOpaque()
                    guard JxlDecoderSetImageOutCallback(
                        decoder,
                        &pixelFormat,
                        jxlImageOutCallback,
                        opaque
                    ) == JXL_DEC_SUCCESS else {
                        throw JXLDecodeError.cannotDecode
                    }

                case 0x1000: // JXL_DEC_FULL_IMAGE
                    break

                case 0: // JXL_DEC_SUCCESS
                    return

                case 1: // JXL_DEC_ERROR
                    throw JXLDecodeError.cannotDecode

                case 2: // JXL_DEC_NEED_MORE_INPUT
                    throw JXLDecodeError.cannotDecode

                default:
                    continue
                }
            }
        }

        guard let callbackContext else {
            throw JXLDecodeError.cannotDecode
        }

        let width = callbackContext.outputWidth
        let height = callbackContext.outputHeight
        let dataSize = width * height * 8
        let headroom = maxLinearHeadroom(in: callbackContext.buffer, pixelCount: width * height)
        let pixelData = Data(
            bytesNoCopy: callbackContext.buffer,
            count: dataSize,
            deallocator: .custom { pointer, _ in pointer.deallocate() }
        )
        let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!

        let image = CIImage(
            bitmapData: pixelData,
            bytesPerRow: width * 8,
            size: CGSize(width: width, height: height),
            format: .RGBAh,
            colorSpace: colorSpace
        )

        let metadata = ImageMetadata(
            width: sourceWidth,
            height: sourceHeight,
            bitDepth: Int(basicInfo.bits_per_sample),
            hasAlpha: basicInfo.alpha_bits != 0,
            frameCount: 1,
            colorSpaceName: "ITU-R BT.2020 (linear)",
            contentHeadroom: headroom,
            orientation: .up
        )

        NSLog("[HDRViewer] jxl \(url.lastPathComponent) source=\(sourceWidth)x\(sourceHeight) decoded=\(width)x\(height) depth=\(basicInfo.bits_per_sample) headroom=\(headroom)")
        return LoadedImage(image: image, metadata: metadata)
    }

    private static func maxLinearHeadroom(in buffer: UnsafePointer<UInt16>, pixelCount: Int) -> Float {
        var maximum: Float = 1.0
        var index = 0
        while index + 2 < pixelCount * 4 {
            let r = Float(Float16(bitPattern: buffer[index]))
            let g = Float(Float16(bitPattern: buffer[index + 1]))
            let b = Float(Float16(bitPattern: buffer[index + 2]))
            maximum = max(maximum, max(r, max(g, b)))
            index += 4
        }
        return min(maximum, 100.0)
    }
}

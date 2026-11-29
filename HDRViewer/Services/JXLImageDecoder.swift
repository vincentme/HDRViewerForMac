import Foundation
import CoreImage
import CoreGraphics

enum JXLDecodeError: LocalizedError {
    case cannotOpen
    case cannotCreateDecoder
    case cannotDecode
    case cancelled

    var errorDescription: String? {
        switch self {
        case .cannotOpen:
            return "无法打开 JXL 文件"
        case .cannotCreateDecoder:
            return "无法创建 JXL 解码器"
        case .cannotDecode:
            return "JXL 解码失败"
        case .cancelled:
            return "已取消 JXL 解码"
        }
    }
}

/// libjxl C API 封装。
/// 保留文件原始编码（PQ/HLG/sRGB/linear），交给 Core Image 做色彩管理；
/// 不再在 Swift 回调里逐像素降采样，避免把 0.5 秒的解码拖成 10 秒。
final class JXLImageDecoder {
    /// 只读文件头解析尺寸，供预取判断解码后的内存占用。
    static func imageSize(url: URL) -> (width: Int, height: Int)? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let decoder = JxlDecoderCreate(nil)
        else { return nil }
        defer { JxlDecoderDestroy(decoder) }

        guard JxlDecoderSubscribeEvents(decoder, Int32(0x40)) == JXL_DEC_SUCCESS else { return nil }

        var basicInfo = JxlBasicInfo()
        var result: (width: Int, height: Int)?

        data.withUnsafeBytes { rawBuffer in
            guard let input = rawBuffer.baseAddress else { return }
            JxlDecoderSetInput(decoder, input.assumingMemoryBound(to: UInt8.self), data.count)
            JxlDecoderCloseInput(decoder)

            while true {
                let status = JxlDecoderProcessInput(decoder)
                switch status.rawValue {
                case 0x40: // BASIC_INFO
                    if JxlDecoderGetBasicInfo(decoder, &basicInfo) == JXL_DEC_SUCCESS,
                       basicInfo.xsize > 0, basicInfo.ysize > 0 {
                        result = (Int(basicInfo.xsize), Int(basicInfo.ysize))
                    }
                    return
                case 0, 1, 2: // SUCCESS / ERROR / NEED_MORE_INPUT
                    return
                default:
                    continue
                }
            }
        }

        return result
    }

    static func decode(url: URL, isCancelled: (() -> Bool)? = nil) throws -> LoadedImage {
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

        // BASIC_INFO | COLOR_ENCODING | FULL_IMAGE
        // NEED_IMAGE_OUT_BUFFER 不需要订阅，会自动返回。
        let events = Int32(0x40 | 0x100 | 0x1000)
        guard JxlDecoderSubscribeEvents(decoder, events) == JXL_DEC_SUCCESS else {
            throw JXLDecodeError.cannotCreateDecoder
        }

        // 多线程解码；默认 runner 是单线程的，77MP 会慢很多。
        let workerThreads = size_t(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount)))
        let runner = JxlThreadParallelRunnerCreate(nil, workerThreads)
        defer {
            if let runner { JxlThreadParallelRunnerDestroy(runner) }
        }
        if let runner {
            JxlDecoderSetParallelRunner(decoder, JxlThreadParallelRunner, runner)
        }

        var basicInfo = JxlBasicInfo()
        var originalEncoding = JxlColorEncoding()
        var hasEncodedProfile = false
        var width = 0
        var height = 0
        var outputBuffer: UnsafeMutableRawPointer?
        var outputSize = 0
        var bufferOwnedByData = false
        var pixelFormat = JxlPixelFormat(
            num_channels: 4,
            data_type: JXL_TYPE_FLOAT16,
            endianness: JXL_NATIVE_ENDIAN,
            align: 0
        )

        defer {
            if !bufferOwnedByData, let outputBuffer {
                outputBuffer.deallocate()
            }
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let input = rawBuffer.baseAddress, data.count > 0 else {
                throw JXLDecodeError.cannotDecode
            }

            // 分块喂输入，让 ProcessInput 频繁返回 NEED_MORE_INPUT，
            // 从而有机会在解码途中响应取消，而不是一口气解完 77MP。
            let bytes = input.assumingMemoryBound(to: UInt8.self)
            let chunkSize = 1 << 20
            var inputEnd = min(chunkSize, data.count)
            JxlDecoderSetInput(decoder, bytes, inputEnd)
            if inputEnd >= data.count {
                JxlDecoderCloseInput(decoder)
            }

            while true {
                if isCancelled?() == true {
                    throw JXLDecodeError.cancelled
                }

                let status = JxlDecoderProcessInput(decoder)

                switch status.rawValue {
                case 0x40: // BASIC_INFO
                    guard JxlDecoderGetBasicInfo(decoder, &basicInfo) == JXL_DEC_SUCCESS else {
                        throw JXLDecodeError.cannotDecode
                    }
                    width = Int(basicInfo.xsize)
                    height = Int(basicInfo.ysize)

                case 0x100: // COLOR_ENCODING
                    hasEncodedProfile = JxlDecoderGetColorAsEncodedProfile(
                        decoder,
                        JXL_COLOR_PROFILE_TARGET_ORIGINAL,
                        &originalEncoding
                    ) == JXL_DEC_SUCCESS

                case 0x5: // NEED_IMAGE_OUT_BUFFER
                    guard width > 0, height > 0 else {
                        throw JXLDecodeError.cannotDecode
                    }
                    var size = 0
                    guard JxlDecoderImageOutBufferSize(decoder, &pixelFormat, &size) == JXL_DEC_SUCCESS else {
                        throw JXLDecodeError.cannotDecode
                    }
                    outputBuffer?.deallocate()
                    outputBuffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 2)
                    outputSize = size
                    guard JxlDecoderSetImageOutBuffer(decoder, &pixelFormat, outputBuffer, size) == JXL_DEC_SUCCESS else {
                        throw JXLDecodeError.cannotDecode
                    }

                case 0x1000: // FULL_IMAGE
                    break

                case 0: // SUCCESS
                    return

                case 1: // ERROR
                    throw JXLDecodeError.cannotDecode

                case 2: // NEED_MORE_INPUT
                    // 必须先 ReleaseInput 拿到未消费的尾部，再和下一块一起喂回去。
                    let remaining = Int(JxlDecoderReleaseInput(decoder))
                    let resume = inputEnd - remaining
                    guard resume < data.count else {
                        throw JXLDecodeError.cannotDecode
                    }
                    let nextEnd = min(resume + chunkSize, data.count)
                    JxlDecoderSetInput(decoder, bytes.advanced(by: resume), nextEnd - resume)
                    inputEnd = nextEnd
                    if inputEnd >= data.count {
                        JxlDecoderCloseInput(decoder)
                    }

                default:
                    continue
                }
            }
        }

        guard let outputBuffer, width > 0, height > 0, outputSize > 0 else {
            throw JXLDecodeError.cannotDecode
        }

        let colorSpace = colorSpace(for: originalEncoding, hasEncodedProfile: hasEncodedProfile, decoder: decoder)
        let isHDR = originalEncoding.transfer_function == JXL_TRANSFER_FUNCTION_PQ
            || originalEncoding.transfer_function == JXL_TRANSFER_FUNCTION_HLG
        let intensityTarget = basicInfo.intensity_target
        let headroom: Float
        if isHDR {
            let target = intensityTarget > 1 ? intensityTarget : 1000
            headroom = max(1, min(target / 203.0, 100))
        } else {
            headroom = 1.0
        }

        let pixelData = Data(
            bytesNoCopy: outputBuffer,
            count: outputSize,
            deallocator: .custom { pointer, _ in pointer.deallocate() }
        )
        bufferOwnedByData = true
        let image = CIImage(
            bitmapData: pixelData,
            bytesPerRow: width * 8,
            size: CGSize(width: width, height: height),
            format: .RGBAh,
            colorSpace: colorSpace
        )

        let metadata = ImageMetadata(
            width: width,
            height: height,
            bitDepth: Int(basicInfo.bits_per_sample),
            hasAlpha: basicInfo.alpha_bits != 0,
            frameCount: 1,
            colorSpaceName: colorSpace.name as String? ?? "Unknown",
            contentHeadroom: headroom,
            orientation: .up
        )

        NSLog("[HDRViewer] jxl \(url.lastPathComponent) \(width)x\(height) depth=\(basicInfo.bits_per_sample) transfer=\(originalEncoding.transfer_function.rawValue) intensity=\(intensityTarget) headroom=\(headroom)")
        return LoadedImage(image: image, metadata: metadata)
    }

    private static func colorSpace(
        for encoding: JxlColorEncoding,
        hasEncodedProfile: Bool,
        decoder: OpaquePointer
    ) -> CGColorSpace {
        if hasEncodedProfile {
            switch encoding.transfer_function {
            case JXL_TRANSFER_FUNCTION_PQ:
                return CGColorSpace(name: CGColorSpace.itur_2100_PQ) ?? CGColorSpace(name: CGColorSpace.sRGB)!
            case JXL_TRANSFER_FUNCTION_HLG:
                return CGColorSpace(name: CGColorSpace.itur_2100_HLG) ?? CGColorSpace(name: CGColorSpace.sRGB)!
            case JXL_TRANSFER_FUNCTION_LINEAR:
                if encoding.primaries == JXL_PRIMARIES_2100 {
                    return CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020) ?? CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
                }
                return CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
            case JXL_TRANSFER_FUNCTION_SRGB, JXL_TRANSFER_FUNCTION_709:
                if encoding.primaries == JXL_PRIMARIES_P3 {
                    return CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB)!
                }
                return CGColorSpace(name: CGColorSpace.sRGB)!
            default:
                break
            }
        }

        // 结构化 profile 不可用时，尝试使用文件内嵌 ICC。
        var iccSize = 0
        if JxlDecoderGetICCProfileSize(decoder, JXL_COLOR_PROFILE_TARGET_ORIGINAL, &iccSize) == JXL_DEC_SUCCESS,
           iccSize > 0 {
            var iccData = [UInt8](repeating: 0, count: iccSize)
            let status = iccData.withUnsafeMutableBytes { buffer -> JxlDecoderStatus in
                guard let base = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return JXL_DEC_ERROR
                }
                return JxlDecoderGetColorAsICCProfile(
                    decoder,
                    JXL_COLOR_PROFILE_TARGET_ORIGINAL,
                    base,
                    iccSize
                )
            }
            if status == JXL_DEC_SUCCESS,
               let space = CGColorSpace(iccData: Data(iccData) as CFData) {
                return space
            }
        }

        return CGColorSpace(name: CGColorSpace.sRGB)!
    }
}

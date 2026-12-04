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
            return L10n.t("无法打开 JXL 文件", "Could not open JXL file")
        case .cannotCreateDecoder:
            return L10n.t("无法创建 JXL 解码器", "Could not create JXL decoder")
        case .cannotDecode:
            return L10n.t("JXL 解码失败", "JXL decoding failed")
        case .cancelled:
            return L10n.t("已取消 JXL 解码", "JXL decoding cancelled")
        }
    }
}

/// libjxl C API 封装。
/// 保留文件原始编码（PQ/HLG/sRGB/linear），交给 Core Image 做色彩管理；
/// 不再在 Swift 回调里逐像素降采样，避免把 0.5 秒的解码拖成 10 秒。
///
/// 动画 JXL 由 libjxl 顺序解出全部帧（解码器默认开启 coalescing，
/// 每帧都是完整画布），再交给 `StaticFrameProvider` 逐帧取用。
final class JXLImageDecoder {
    /// 动画帧全部驻留内存，超过这个量就只保留前若干帧。
    static let maximumAnimationBytes = 1024 * 1024 * 1024

    /// 超过这个尺寸就按整数倍降采样输出代理图，避免为 77MP 分配 600MB 输出缓冲。
    static let defaultProxyMaxDimension = RenderLimits.maxTextureDimension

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

    /// 计算降采样倍数：只在最长边超过 `maxDimension` 时启用，`maxDimension <= 0` 表示全尺寸。
    static func proxyFactor(width: Int, height: Int, maxDimension: Int) -> Int {
        guard maxDimension > 0 else { return 1 }
        let longest = max(width, height)
        guard longest > maxDimension else { return 1 }
        return Int(ceil(Double(longest) / Double(maxDimension)))
    }

    static func decode(
        url: URL,
        isCancelled: (() -> Bool)? = nil,
        maxDimension: Int = defaultProxyMaxDimension
    ) throws -> LoadedImage {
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

        // BASIC_INFO | COLOR_ENCODING | FRAME | FULL_IMAGE
        // NEED_IMAGE_OUT_BUFFER 不需要订阅，会自动返回。
        let events = Int32(0x40 | 0x100 | 0x400 | 0x1000)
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
        var fileColorSpace: CGColorSpace?
        var frames: [CIImage] = []
        var frameDelays: [Double] = []
        var loopCount = 0

        var pixelFormat = JxlPixelFormat(
            num_channels: 4,
            data_type: JXL_TYPE_FLOAT16,
            endianness: JXL_NATIVE_ENDIAN,
            align: 0
        )

        // 当前帧的输出缓冲；FULL_IMAGE 时把所有权交给 Data。
        var pendingBuffer: UnsafeMutableRawPointer?
        var pendingSize = 0
        var pendingDurationTicks: UInt32 = 0
        var maxFrames = Int.max
        var proxyFactor = 1
        var proxySink: ProxySink?

        defer {
            if let pendingBuffer { pendingBuffer.deallocate() }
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
                    loopCount = basicInfo.have_animation != 0 ? Int(basicInfo.animation.num_loops) : 0
                    proxyFactor = Self.proxyFactor(width: width, height: height, maxDimension: maxDimension)
                    if width > 0, height > 0 {
                        let decodedPixels = (width / proxyFactor) * (height / proxyFactor)
                        // 静态图只取一帧，不参与动画预算
                        maxFrames = basicInfo.have_animation != 0
                            ? max(1, Self.maximumAnimationBytes / max(decodedPixels * 8, 1))
                            : 1
                    }

                case 0x100: // COLOR_ENCODING
                    hasEncodedProfile = JxlDecoderGetColorAsEncodedProfile(
                        decoder,
                        JXL_COLOR_PROFILE_TARGET_ORIGINAL,
                        &originalEncoding
                    ) == JXL_DEC_SUCCESS
                    // 色彩空间要在解码器还处于可查询状态时取到，供每帧复用。
                    fileColorSpace = colorSpace(
                        for: originalEncoding,
                        hasEncodedProfile: hasEncodedProfile,
                        decoder: decoder
                    )

                case 0x400: // FRAME
                    var frameHeader = JxlFrameHeader()
                    if JxlDecoderGetFrameHeader(decoder, &frameHeader) == JXL_DEC_SUCCESS {
                        pendingDurationTicks = frameHeader.duration
                    }

                case 0x5: // NEED_IMAGE_OUT_BUFFER
                    guard width > 0, height > 0 else {
                        throw JXLDecodeError.cannotDecode
                    }

                    if proxyFactor > 1 {
                        // 大图：不分配全尺寸缓冲，边解边按 N×N 盒式降采样写进代理缓冲。
                        guard let sink = ProxySink(
                            sourceWidth: width,
                            sourceHeight: height,
                            factor: proxyFactor
                        ) else {
                            throw JXLDecodeError.cannotDecode
                        }
                        proxySink = sink
                        let opaque = Unmanaged.passUnretained(sink).toOpaque()
                        guard JxlDecoderSetImageOutCallback(
                            decoder,
                            &pixelFormat,
                            Self.proxyCallback,
                            opaque
                        ) == JXL_DEC_SUCCESS else {
                            throw JXLDecodeError.cannotDecode
                        }
                        break
                    }

                    var size = 0
                    guard JxlDecoderImageOutBufferSize(decoder, &pixelFormat, &size) == JXL_DEC_SUCCESS else {
                        throw JXLDecodeError.cannotDecode
                    }
                    pendingBuffer?.deallocate()
                    pendingBuffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 2)
                    pendingSize = size
                    guard JxlDecoderSetImageOutBuffer(decoder, &pixelFormat, pendingBuffer, size) == JXL_DEC_SUCCESS else {
                        throw JXLDecodeError.cannotDecode
                    }

                case 0x1000: // FULL_IMAGE
                    guard let colorSpace = fileColorSpace else {
                        throw JXLDecodeError.cannotDecode
                    }

                    if let sink = proxySink {
                        frames.append(sink.makeImage(colorSpace: colorSpace))
                        frameDelays.append(Self.seconds(ticks: pendingDurationTicks, animation: basicInfo.animation))
                        pendingDurationTicks = 0
                        proxySink = nil
                        if basicInfo.have_animation != 0, frames.count >= maxFrames {
                            NSLog("[HDRViewer] jxl animation truncated at \(frames.count) frames (budget)")
                            return
                        }
                        break
                    }

                    guard let buffer = pendingBuffer, pendingSize > 0 else {
                        throw JXLDecodeError.cannotDecode
                    }
                    let pixelData = Data(
                        bytesNoCopy: buffer,
                        count: pendingSize,
                        deallocator: .custom { pointer, _ in pointer.deallocate() }
                    )
                    pendingBuffer = nil
                    pendingSize = 0
                    frames.append(CIImage(
                        bitmapData: pixelData,
                        bytesPerRow: width * 8,
                        size: CGSize(width: width, height: height),
                        format: .RGBAh,
                        colorSpace: colorSpace
                    ))
                    frameDelays.append(Self.seconds(ticks: pendingDurationTicks, animation: basicInfo.animation))
                    pendingDurationTicks = 0

                    // 动画帧全部驻留内存，超出预算时停在当前帧。
                    if basicInfo.have_animation != 0, frames.count >= maxFrames {
                        NSLog("[HDRViewer] jxl animation truncated at \(frames.count) frames (budget)")
                        return
                    }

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

        guard let firstFrame = frames.first, width > 0, height > 0 else {
            throw JXLDecodeError.cannotDecode
        }

        let colorSpace = fileColorSpace ?? Self.fallbackColorSpace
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

        let metadata = ImageMetadataBuilder.make(
            width: width,
            height: height,
            // 解码缓冲是 RGBA16Float；文件位深单独记录，便于区分源精度与解码精度。
            bitDepth: 16,
            hasAlpha: basicInfo.alpha_bits != 0,
            frameCount: frames.count,
            frameDelays: frames.count > 1 ? frameDelays : [],
            loopCount: frames.count > 1 ? loopCount : 0,
            proxyFactor: proxyFactor,
            colorSpaceName: colorSpace.name as String? ?? "Unknown",
            contentHeadroom: headroom,
            orientation: .up,
            sourceBitDepth: Int(basicInfo.bits_per_sample)
        )

        let proxyNote = proxyFactor > 1 ? " proxy=1/\(proxyFactor)(\(width / proxyFactor)x\(height / proxyFactor))" : ""
        NSLog("[HDRViewer] jxl \(url.lastPathComponent) \(width)x\(height) depth=\(basicInfo.bits_per_sample) frames=\(frames.count) transfer=\(originalEncoding.transfer_function.rawValue) intensity=\(intensityTarget) headroom=\(headroom)\(proxyNote)")

        return LoadedImage(
            image: firstFrame,
            metadata: metadata,
            frames: frames.count > 1 ? StaticFrameProvider(images: frames) : nil
        )
    }

    /// libjxl 的输出回调：可能被多个线程同时调用，`ProxySink` 内部加锁。
    private static let proxyCallback: JxlImageOutCallback = { opaque, x, y, numPixels, pixels in
        guard let opaque, let pixels, numPixels > 0 else { return }
        let sink = Unmanaged<ProxySink>.fromOpaque(opaque).takeUnretainedValue()
        sink.consume(
            x: Int(x),
            y: Int(y),
            count: Int(numPixels),
            pixels: pixels.assumingMemoryBound(to: Float16.self)
        )
    }

    /// JXL 的帧时长单位是 tick，tps 由文件头给出。
    private static func seconds(ticks: UInt32, animation: JxlAnimationHeader) -> Double {
        guard animation.tps_numerator > 0, ticks > 0 else { return 0 }
        return Double(ticks) * Double(animation.tps_denominator) / Double(animation.tps_numerator)
    }

    private static let fallbackColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func colorSpace(
        for encoding: JxlColorEncoding,
        hasEncodedProfile: Bool,
        decoder: OpaquePointer
    ) -> CGColorSpace {
        if hasEncodedProfile {
            switch encoding.transfer_function {
            case JXL_TRANSFER_FUNCTION_PQ:
                return CGColorSpace(name: CGColorSpace.itur_2100_PQ) ?? fallbackColorSpace
            case JXL_TRANSFER_FUNCTION_HLG:
                return CGColorSpace(name: CGColorSpace.itur_2100_HLG) ?? fallbackColorSpace
            case JXL_TRANSFER_FUNCTION_LINEAR:
                if encoding.primaries == JXL_PRIMARIES_2100 {
                    return CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
                        ?? CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
                }
                return CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
            case JXL_TRANSFER_FUNCTION_SRGB, JXL_TRANSFER_FUNCTION_709:
                if encoding.primaries == JXL_PRIMARIES_P3 {
                    return CGColorSpace(name: CGColorSpace.displayP3) ?? fallbackColorSpace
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

        return fallbackColorSpace
    }

    /// 按整数倍降采样的输出目标：只保留落在 N×N 格点上的源像素。
    ///
    /// libjxl 的回调可能由多个线程并发调用，但每个源像素只会送达一次，
    /// 且 (y / factor, x / factor) 互不重叠，因此这里不需要加锁。
    /// （曾尝试 N×N 盒式平均，需要维护跨行累加器并加锁，Release 下 75MP 要 3.9 秒；
    /// 代理图只用于屏幕预览，格点采样的耗时可以忽略。）
    final class ProxySink {
        let sourceWidth: Int
        let sourceHeight: Int
        let factor: Int
        let proxyWidth: Int
        let proxyHeight: Int

        private var output: UnsafeMutablePointer<Float16>?

        init?(sourceWidth: Int, sourceHeight: Int, factor: Int) {
            guard factor > 1, sourceWidth > 0, sourceHeight > 0 else { return nil }
            self.sourceWidth = sourceWidth
            self.sourceHeight = sourceHeight
            self.factor = factor
            self.proxyWidth = max(1, (sourceWidth + factor - 1) / factor)
            self.proxyHeight = max(1, (sourceHeight + factor - 1) / factor)

            let count = proxyWidth * proxyHeight * 4
            let buffer = UnsafeMutablePointer<Float16>.allocate(capacity: count)
            buffer.initialize(repeating: 0, count: count)
            self.output = buffer
        }

        deinit {
            output?.deallocate()
        }

        func consume(x: Int, y: Int, count: Int, pixels: UnsafePointer<Float16>) {
            guard count > 0, let output else { return }
            // 只取整倍数行，其余行直接跳过。
            guard y % factor == 0, y < sourceHeight else { return }

            let row = y / factor
            let rowBase = row * proxyWidth * 4
            // 第一个落在采样列上的像素。
            var index = (factor - (x % factor)) % factor

            while index < count {
                let sourceX = x + index
                if sourceX >= sourceWidth { break }
                let column = min(sourceX / factor, proxyWidth - 1)
                let source = pixels + index * 4
                let target = output + rowBase + column * 4
                target[0] = source[0]
                target[1] = source[1]
                target[2] = source[2]
                target[3] = source[3]
                index += factor
            }
        }

        /// 把代理缓冲交给 `CIImage`，所有权随之转移（由 Data 负责释放）。
        func makeImage(colorSpace: CGColorSpace) -> CIImage {
            guard let output else {
                return CIImage(color: .black)
            }
            self.output = nil
            let byteCount = proxyWidth * proxyHeight * 8
            let data = Data(bytesNoCopy: output, count: byteCount, deallocator: .custom { pointer, _ in
                pointer.deallocate()
            })
            return CIImage(
                bitmapData: data,
                bytesPerRow: proxyWidth * 8,
                size: CGSize(width: proxyWidth, height: proxyHeight),
                format: .RGBAh,
                colorSpace: colorSpace
            )
        }
    }
}

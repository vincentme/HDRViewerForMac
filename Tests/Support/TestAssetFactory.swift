import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

// MARK: - 颜色描述

struct RGB8: Equatable {
    var r: UInt8
    var g: UInt8
    var b: UInt8

    static let gray128 = RGB8(r: 128, g: 128, b: 128)
    static let red = RGB8(r: 255, g: 0, b: 0)
    static let white = RGB8(r: 255, g: 255, b: 255)
    static let black = RGB8(r: 0, g: 0, b: 0)
}

enum TestColorSpaces {
    static let bt2020Linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    static let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!
}

// MARK: - 素材工厂

/// 在临时目录里生成小尺寸（32×32 / 64×64）素材，避免依赖仓库外的样本文件。
///
/// 所有「色带」素材都是左右两条纯色竖带：采样点取每条带的中心，
/// 这样 JPEG 的色度子采样和缩放的插值都不会污染 golden 值。
enum TestAssetFactory {
    /// 8-bit 素材尺寸：足够避开 JPEG 色度子采样的影响。
    static let smallWidth = 32
    static let smallHeight = 32
    /// HDR 素材尺寸。
    static let hdrWidth = 64
    static let hdrHeight = 64

    static func makeWorkingDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("HDRViewerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: 8-bit 色带位图

    /// 生成 count 条等宽竖带的 RGBA8 像素，带顺序从左到右。
    static func bandedPixels(colors: [RGB8], width: Int, height: Int) -> [UInt8] {
        precondition(colors.count > 0, "至少一条色带")
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let band = min(colors.count - 1, x * colors.count / width)
                let color = colors[band]
                let offset = (y * width + x) * 4
                pixels[offset] = color.r
                pixels[offset + 1] = color.g
                pixels[offset + 2] = color.b
                pixels[offset + 3] = 255
            }
        }
        return pixels
    }

    static func makeCGImage(pixels: [UInt8], width: Int, height: Int, colorSpace: CGColorSpace) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// 用 ImageIO 写 PNG / JPEG / HEIC 等容器。
    @discardableResult
    static func write(
        cgImage: CGImage,
        to url: URL,
        type: UTType,
        quality: Double? = nil,
        orientation: CGImagePropertyOrientation? = nil
    ) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            type.identifier as CFString,
            1,
            nil
        ) else { return false }

        var properties: [CFString: Any] = [:]
        if let quality {
            properties[kCGImageDestinationLossyCompressionQuality] = quality
        }
        if let orientation {
            properties[kCGImagePropertyOrientation] = orientation.rawValue
        }

        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    /// 16-bit 灰阶/彩色 PNG：每通道 16 位，验证位深没有被降到 8 位。
    @discardableResult
    static func writePNG16(
        values: [UInt16],
        to url: URL,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace = TestColorSpaces.srgb
    ) -> Bool {
        let bigEndian = values.map { $0.bigEndian }
        let data = bigEndian.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 16,
                  bitsPerPixel: 64,
                  bytesPerRow: width * 8,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
                      .union(CGBitmapInfo.byteOrder16Big),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              )
        else { return false }

        return write(cgImage: image, to: url, type: .png)
    }

    // MARK: 32-bit float TIFF

    /// ImageIO 不能写 32-bit float TIFF，这里手写一个未压缩的小端 TIFF（tag 34675 嵌入 ICC）。
    static func writeFloatTIFF(
        colors: [(Float, Float, Float)],
        to url: URL,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) throws {
        guard let icc = colorSpace.copyICCData() as Data? else {
            throw TestAssetError.cannotCreate("无法取得 ICC profile")
        }

        var entries: [IfdEntry] = [
            IfdEntry(tag: 256, type: 4, count: 1, inlineValue: UInt32(width)),
            IfdEntry(tag: 257, type: 4, count: 1, inlineValue: UInt32(height)),
            IfdEntry(tag: 258, type: 3, count: 3, payload: Data([32, 0, 32, 0, 32, 0])),
            IfdEntry(tag: 259, type: 3, count: 1, inlineValue: 1),
            IfdEntry(tag: 262, type: 3, count: 1, inlineValue: 2),
            IfdEntry(tag: 273, type: 4, count: 1, inlineValue: 0),
            IfdEntry(tag: 277, type: 3, count: 1, inlineValue: 3),
            IfdEntry(tag: 278, type: 4, count: 1, inlineValue: UInt32(height)),
            IfdEntry(tag: 279, type: 4, count: 1, inlineValue: UInt32(width * height * 12)),
            IfdEntry(tag: 282, type: 5, count: 1, payload: Data(le32(72) + le32(1))),
            IfdEntry(tag: 283, type: 5, count: 1, payload: Data(le32(72) + le32(1))),
            IfdEntry(tag: 284, type: 3, count: 1, inlineValue: 1),
            IfdEntry(tag: 296, type: 3, count: 1, inlineValue: 2),
            IfdEntry(tag: 339, type: 3, count: 3, payload: Data([3, 0, 3, 0, 3, 0])),
            IfdEntry(tag: 34675, type: 7, count: UInt32(icc.count), payload: icc)
        ]
        entries.sort { $0.tag < $1.tag }

        let ifdOffset = 8
        var cursor = ifdOffset + 2 + entries.count * 12 + 4
        var blobs = Data()
        for index in entries.indices where entries[index].payload != nil {
            entries[index].payloadOffset = UInt32(cursor)
            let payload = entries[index].payload!
            blobs.append(payload)
            cursor += payload.count
            if cursor % 2 == 1 {
                blobs.append(0)
                cursor += 1
            }
        }
        let pixelOffset = cursor

        var file = Data([0x49, 0x49, 0x2A, 0x00])
        file.append(contentsOf: le32(UInt32(ifdOffset)))
        file.append(contentsOf: le16(UInt16(entries.count)))
        for entry in entries {
            file.append(contentsOf: le16(entry.tag))
            file.append(contentsOf: le16(entry.type))
            file.append(contentsOf: le32(entry.count))
            if entry.tag == 273 {
                file.append(contentsOf: le32(UInt32(pixelOffset)))
            } else if let payload = entry.payload {
                if payload.count <= 4 {
                    file.append(payload)
                    for _ in payload.count..<4 { file.append(0) }
                } else {
                    file.append(contentsOf: le32(entry.payloadOffset))
                }
            } else if entry.type == 3 && entry.count == 1 {
                file.append(contentsOf: le16(UInt16(entry.inlineValue)))
                file.append(contentsOf: [0, 0])
            } else {
                file.append(contentsOf: le32(entry.inlineValue))
            }
        }
        file.append(contentsOf: le32(0))
        file.append(blobs)

        for y in 0..<height {
            for x in 0..<width {
                let band = min(colors.count - 1, x * colors.count / width)
                let color = colors[band]
                for channel in [color.0, color.1, color.2] {
                    file.append(contentsOf: le32(channel.bitPattern))
                }
            }
        }

        try file.write(to: url)
    }

    // MARK: OpenEXR

    /// ImageIO 可以把 float `CGImage` 写成 OpenEXR，解码端会原样给出 32-bit float。
    @discardableResult
    static func writeEXR(
        colors: [(Float, Float, Float)],
        to url: URL,
        width: Int,
        height: Int
    ) -> Bool {
        var pixels = [Float]()
        pixels.reserveCapacity(width * height * 4)
        for _ in 0..<height {
            for x in 0..<width {
                let band = min(colors.count - 1, x * colors.count / width)
                let color = colors[band]
                pixels.append(contentsOf: [color.0, color.1, color.2, 1])
            }
        }

        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return false }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
            .union(.floatComponents)
            .union(CGBitmapInfo.byteOrder32Little)
        guard let image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 32,
            bitsPerPixel: 128,
            bytesPerRow: width * 16,
            space: TestColorSpaces.linearSRGB,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else { return false }

        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            "com.ilm.openexr-image" as CFString,
            1,
            nil
        ) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }

    // MARK: Radiance HDR

    /// ImageIO 只能读 Radiance、不能写，这里手写 RGBE + 新式 RLE 扫描线。
    static func writeRadianceHDR(
        linearBands: [Float],
        to url: URL,
        width: Int,
        height: Int
    ) throws {
        func rgbe(_ r: Float, _ g: Float, _ b: Float) -> [UInt8] {
            let peak = max(r, max(g, b))
            guard peak > 1e-32 else { return [0, 0, 0, 0] }
            var exponent: Int32 = 0
            let mantissa = frexp(Double(peak), &exponent)
            let scale = Float(mantissa * 256.0 / Double(peak))
            func clamp(_ value: Float) -> UInt8 {
                UInt8(max(0, min(255, Int(value * scale))))
            }
            return [clamp(r), clamp(g), clamp(b), UInt8(max(0, min(255, exponent + 128)))]
        }

        var output = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\nEXPOSURE=1.0\n\n".utf8)
        output.append(Data("-Y \(height) +X \(width)\n".utf8))

        for _ in 0..<height {
            var channels = [[UInt8]](repeating: [], count: 4)
            for x in 0..<width {
                let band = min(linearBands.count - 1, x * linearBands.count / width)
                let value = linearBands[band]
                let encoded = rgbe(value, value, value)
                for channel in 0..<4 {
                    channels[channel].append(encoded[channel])
                }
            }

            output.append(contentsOf: [2, 2, UInt8(width >> 8), UInt8(width & 0xFF)])
            for channel in 0..<4 {
                var index = 0
                while index < width {
                    let run = min(128, width - index)
                    output.append(UInt8(run))
                    output.append(contentsOf: channels[channel][index..<(index + run)])
                    index += run
                }
            }
        }

        try output.write(to: url)
    }

    // MARK: JPEG 2000

    /// ImageIO 的 JP2 编码只支持 8-bit：float/16-bit 输入会被降到 8-bit sRGB。
    @discardableResult
    static func writeJPEG2000(
        sRGBColors colors: [RGB8],
        to url: URL,
        width: Int,
        height: Int
    ) -> Bool {
        guard let image = makeCGImage(
            pixels: bandedPixels(colors: colors, width: width, height: height),
            width: width,
            height: height,
            colorSpace: TestColorSpaces.srgb
        ) else { return false }
        return write(cgImage: image, to: url, type: UTType("public.jpeg-2000") ?? .jpeg)
    }

    // MARK: 多帧 / 动画容器

    /// 用 ImageIO 写多帧容器：GIF、APNG（PNG）、HEICS。`delays` 为每帧时长（秒）。
    @discardableResult
    static func writeAnimated(
        colors: [RGB8],
        delays: Double,
        to url: URL,
        type: UTType,
        width: Int = 32,
        height: Int = 32
    ) -> Bool {
        guard !colors.isEmpty,
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  type.identifier as CFString,
                  colors.count,
                  nil
              )
        else { return false }

        for color in colors {
            guard let image = makeCGImage(
                pixels: bandedPixels(colors: [color], width: width, height: height),
                width: width,
                height: height,
                colorSpace: TestColorSpaces.srgb
            ) else { return false }

            var properties: [CFString: Any] = [:]
            switch type.identifier {
            case UTType.gif.identifier:
                properties[kCGImagePropertyGIFDictionary] = [
                    kCGImagePropertyGIFDelayTime: delays,
                    kCGImagePropertyGIFLoopCount: 0
                ] as [CFString: Any]
            case "public.heics":
                properties[kCGImagePropertyHEICSDictionary] = [
                    kCGImagePropertyHEICSDelayTime: delays,
                    kCGImagePropertyHEICSLoopCount: 0
                ] as [CFString: Any]
            case UTType.png.identifier:
                properties[kCGImagePropertyPNGDictionary] = [
                    kCGImagePropertyAPNGDelayTime: delays,
                    kCGImagePropertyAPNGLoopCount: 0
                ] as [CFString: Any]
            default:
                break
            }
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        }

        return CGImageDestinationFinalize(destination)
    }

    // MARK: ISO 21496-1 增益图容器

    /// 用系统的 HDR 编码请求生成带 ISO 21496-1 增益图的 HEIC/AVIF：
    /// 传入线性 float 图（含 >1 的高光）并标记 headroom，ImageIO 负责写
    /// SDR base + 增益图 + `HDRToneMap` 元数据（`BaseHeadroom` / `AlternateHeadroom`）。
    @discardableResult
    static func writeISO1961GainMap(
        linearBands: [Float],
        to url: URL,
        width: Int,
        height: Int,
        headroom: Float,
        type: UTType
    ) -> Bool {
        var pixels = [Float]()
        pixels.reserveCapacity(width * height * 4)
        for _ in 0..<height {
            for x in 0..<width {
                let band = min(linearBands.count - 1, x * linearBands.count / width)
                let value = linearBands[band]
                pixels.append(contentsOf: [value, value, value, 1])
            }
        }

        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return false }

        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
            .union(.floatComponents)
            .union(CGBitmapInfo.byteOrder32Little)
        guard let source = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 32,
            bitsPerPixel: 128,
            bytesPerRow: width * 16,
            space: TestColorSpaces.linearSRGB,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else { return false }

        // 不带 headroom 的 float 图会被 ImageIO 当成 SDR，写出的增益图全为 0。
        guard let hdr = CGImageCreateCopyWithContentHeadroom(headroom, source) else { return false }

        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            type.identifier as CFString,
            1,
            nil
        ) else { return false }

        CGImageDestinationAddImage(destination, hdr, [
            kCGImageDestinationEncodeRequest: kCGImageDestinationEncodeToISOGainmap
        ] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    // MARK: JPEG XL

    /// 用 libjxl 编码无损 JXL。`transfer` 决定解码端应看到的传递函数：
    /// sRGB 走编码曲线，PQ/HLG 走 16-bit 绝对亮度码值。
    static func writeJXL(
        sRGBColors colors: [RGB8],
        to url: URL,
        width: Int,
        height: Int
    ) throws {
        let pixels = bandedPixels(colors: colors, width: width, height: height)
            .enumerated()
            .filter { $0.offset % 4 != 3 }
            .map { $0.element }

        var color = JxlColorEncoding()
        JxlColorEncodingSetToSRGB(&color, JXL_FALSE)
        try encodeJXL(
            frames: [(pixels, 0)],
            channels: 3,
            bitsPerSample: 8,
            dataType: JXL_TYPE_UINT8,
            colorEncoding: color,
            intensityTarget: 255,
            width: width,
            height: height,
            url: url
        )
    }

    /// PQ 编码的 16-bit JXL：输入是绝对亮度（nits），按 BT.2100 编码。
    static func writeJXLPQ(
        nitsPerBand: [Float],
        to url: URL,
        width: Int,
        height: Int,
        intensityTarget: Float
    ) throws {
        var pixels = [UInt8]()
        pixels.reserveCapacity(width * height * 6)
        for _ in 0..<height {
            for x in 0..<width {
                let band = min(nitsPerBand.count - 1, x * nitsPerBand.count / width)
                let code = UInt16((TransferMath.pqCode(forNits: nitsPerBand[band]) * 65535).rounded())
                // JXL_NATIVE_ENDIAN 在 arm64 上是小端
                for _ in 0..<3 {
                    pixels.append(UInt8(code & 0xFF))
                    pixels.append(UInt8(code >> 8))
                }
            }
        }

        var color = JxlColorEncoding()
        color.color_space = JXL_COLOR_SPACE_RGB
        color.white_point = JXL_WHITE_POINT_D65
        color.primaries = JXL_PRIMARIES_2100
        color.transfer_function = JXL_TRANSFER_FUNCTION_PQ
        color.rendering_intent = JXL_RENDERING_INTENT_RELATIVE

        try encodeJXL(
            frames: [(pixels, 0)],
            channels: 3,
            bitsPerSample: 16,
            dataType: JXL_TYPE_UINT16,
            colorEncoding: color,
            intensityTarget: intensityTarget,
            width: width,
            height: height,
            url: url
        )
    }

    /// JXL 动画：每帧一种纯色，`frameDelay` 秒/帧。
    static func writeJXLAnimation(
        sRGBColors colors: [RGB8],
        frameDelay: Double,
        to url: URL,
        width: Int,
        height: Int
    ) throws {
        var color = JxlColorEncoding()
        JxlColorEncodingSetToSRGB(&color, JXL_FALSE)

        let frames = colors.map { frame -> (pixels: [UInt8], durationMs: UInt32) in
            let rgba = bandedPixels(colors: [frame], width: width, height: height)
            let rgb = rgba.enumerated().filter { $0.offset % 4 != 3 }.map { $0.element }
            return (rgb, UInt32((frameDelay * 1000).rounded()))
        }

        try encodeJXL(
            frames: frames,
            channels: 3,
            bitsPerSample: 8,
            dataType: JXL_TYPE_UINT8,
            colorEncoding: color,
            intensityTarget: 255,
            width: width,
            height: height,
            animated: true,
            url: url
        )
    }

    private static func encodeJXL(
        frames: [(pixels: [UInt8], durationMs: UInt32)],
        channels: UInt32,
        bitsPerSample: UInt32,
        dataType: JxlDataType,
        colorEncoding: JxlColorEncoding,
        intensityTarget: Float,
        width: Int,
        height: Int,
        animated: Bool = false,
        url: URL
    ) throws {
        guard let encoder = JxlEncoderCreate(nil) else {
            throw TestAssetError.cannotCreate("JxlEncoderCreate 失败")
        }
        defer { JxlEncoderDestroy(encoder) }

        var info = JxlBasicInfo()
        JxlEncoderInitBasicInfo(&info)
        info.xsize = UInt32(width)
        info.ysize = UInt32(height)
        info.bits_per_sample = bitsPerSample
        info.num_color_channels = channels
        info.alpha_bits = 0
        info.uses_original_profile = JXL_TRUE
        info.intensity_target = intensityTarget
        if animated {
            info.have_animation = JXL_TRUE
            info.animation.tps_numerator = 1000
            info.animation.tps_denominator = 1
            info.animation.num_loops = 0
        }
        guard JxlEncoderSetBasicInfo(encoder, &info) == JXL_ENC_SUCCESS else {
            throw TestAssetError.cannotCreate("JxlEncoderSetBasicInfo 失败")
        }

        var color = colorEncoding
        guard JxlEncoderSetColorEncoding(encoder, &color) == JXL_ENC_SUCCESS else {
            throw TestAssetError.cannotCreate("JxlEncoderSetColorEncoding 失败")
        }

        var format = JxlPixelFormat(
            num_channels: channels,
            data_type: dataType,
            endianness: JXL_NATIVE_ENDIAN,
            align: 0
        )

        for framePixels in frames {
            guard let frame = JxlEncoderFrameSettingsCreate(encoder, nil),
                  JxlEncoderSetFrameLossless(frame, JXL_TRUE) == JXL_ENC_SUCCESS
            else {
                throw TestAssetError.cannotCreate("JxlEncoderFrameSettingsCreate 失败")
            }
            JxlEncoderFrameSettingsSetOption(frame, JXL_ENC_FRAME_SETTING_EFFORT, 3)

            if animated {
                var header = JxlFrameHeader()
                header.duration = framePixels.durationMs
                guard JxlEncoderSetFrameHeader(frame, &header) == JXL_ENC_SUCCESS else {
                    throw TestAssetError.cannotCreate("JxlEncoderSetFrameHeader 失败")
                }
            }

            let status = framePixels.pixels.withUnsafeBytes { buffer -> JxlEncoderStatus in
                guard let base = buffer.baseAddress else { return JXL_ENC_ERROR }
                return JxlEncoderAddImageFrame(frame, &format, base, buffer.count)
            }
            guard status == JXL_ENC_SUCCESS else {
                throw TestAssetError.cannotCreate("JxlEncoderAddImageFrame 失败")
            }
        }
        JxlEncoderCloseInput(encoder)

        var output = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            var next = chunk.withUnsafeMutableBufferPointer { $0.baseAddress }
            var available: size_t = chunk.count
            let result = JxlEncoderProcessOutput(encoder, &next, &available)
            let produced = chunk.count - available
            if produced > 0 {
                output.append(contentsOf: chunk[0..<produced])
            }
            if result == JXL_ENC_SUCCESS { break }
            if result == JXL_ENC_ERROR {
                throw TestAssetError.cannotCreate("JxlEncoderProcessOutput 失败")
            }
        }
        try output.write(to: url)
    }

    // MARK: Ultra HDR JPEG

    /// 用 libultrahdr 生成 Ultra HDR JPEG：HDR intent 为线性 Display P3，
    /// SDR intent 全白，峰值 1000 nits，因此解码端在 16× 显示 boost 下能取回完整 HDR。
    static func writeUltraHDRJPEG(
        linearP3Values values: [Float],
        to url: URL,
        width: Int,
        height: Int
    ) throws {
        var halves = [Float16]()
        halves.reserveCapacity(width * height * 4)
        for _ in 0..<height {
            for x in 0..<width {
                let band = min(values.count - 1, x * values.count / width)
                let value = Float16(values[band])
                halves.append(contentsOf: [value, value, value, 1.0])
            }
        }
        var sdrPixels = [UInt8](repeating: 255, count: width * height * 4)

        let data: Data = try halves.withUnsafeBytes { raw in
            var hdr = uhdr_raw_image_t()
            hdr.fmt = UHDR_IMG_FMT_64bppRGBAHalfFloat
            hdr.cg = UHDR_CG_DISPLAY_P3
            hdr.ct = UHDR_CT_LINEAR
            hdr.range = UHDR_CR_FULL_RANGE
            hdr.w = UInt32(width)
            hdr.h = UInt32(height)
            hdr.stride.0 = UInt32(width)
            hdr.planes.0 = UnsafeMutableRawPointer(mutating: raw.baseAddress)

            guard let encoder = uhdr_create_encoder() else {
                throw TestAssetError.cannotCreate("uhdr_create_encoder 失败")
            }
            defer { uhdr_release_encoder(encoder) }

            try sdrPixels.withUnsafeMutableBytes { sdrRaw in
                var sdr = uhdr_raw_image_t()
                sdr.fmt = UHDR_IMG_FMT_32bppRGBA8888
                sdr.cg = UHDR_CG_DISPLAY_P3
                sdr.ct = UHDR_CT_SRGB
                sdr.range = UHDR_CR_FULL_RANGE
                sdr.w = UInt32(width)
                sdr.h = UInt32(height)
                sdr.stride.0 = UInt32(width)
                sdr.planes.0 = sdrRaw.baseAddress
                try check(uhdr_enc_set_raw_image(encoder, &sdr, UHDR_SDR_IMG), "设置 SDR intent")
            }

            try check(uhdr_enc_set_raw_image(encoder, &hdr, UHDR_HDR_IMG), "设置 HDR intent")
            try check(uhdr_enc_set_output_format(encoder, UHDR_CODEC_JPG), "设置输出格式")
            try check(uhdr_enc_set_quality(encoder, 95, UHDR_BASE_IMG), "设置质量")
            try check(uhdr_enc_set_min_max_content_boost(encoder, 1.0, 4.0), "设置 boost 范围")
            try check(uhdr_enc_set_target_display_peak_brightness(encoder, 1000), "设置峰值亮度")
            try check(uhdr_encode(encoder), "编码")

            guard let stream = uhdr_get_encoded_stream(encoder),
                  let pointer = stream.pointee.data
            else {
                throw TestAssetError.cannotCreate("uhdr_get_encoded_stream 返回空")
            }
            return Data(bytes: pointer, count: stream.pointee.data_sz)
        }

        try data.write(to: url)
    }

    // MARK: 辅助

    private struct IfdEntry {
        let tag: UInt16
        let type: UInt16
        let count: UInt32
        var inlineValue: UInt32 = 0
        var payload: Data?
        var payloadOffset: UInt32 = 0
    }

    private static func le16(_ value: UInt16) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8)]
    }

    private static func le32(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8(value >> 24)]
    }

    private static func check(_ info: uhdr_error_info_t, _ label: String) throws {
        guard info.error_code == UHDR_CODEC_OK else {
            throw TestAssetError.cannotCreate("\(label) 失败：\(info.error_code.rawValue)")
        }
    }
}

enum TestAssetError: LocalizedError {
    case cannotCreate(String)

    var errorDescription: String? {
        switch self {
        case .cannotCreate(let message):
            return message
        }
    }
}

// MARK: - 传递函数

enum TransferMath {
    /// sRGB 逆 EOTF（码值 → 线性）。
    static func srgbToLinear(_ value: Float) -> Float {
        value <= 0.04045 ? value / 12.92 : powf((value + 0.055) / 1.055, 2.4)
    }

    /// BT.2020 亮度权重。
    static let bt2020LumaWeights: (Float, Float, Float) = (0.2627, 0.6780, 0.0593)

    /// sRGB 线性 → BT.2020 线性（附录 B 的矩阵，D65）。
    static func linearSRGBToBT2020(_ rgb: (Float, Float, Float)) -> (Float, Float, Float) {
        (
            0.6274040 * rgb.0 + 0.3292820 * rgb.1 + 0.0433136 * rgb.2,
            0.0690970 * rgb.0 + 0.9195400 * rgb.1 + 0.0113612 * rgb.2,
            0.0163916 * rgb.0 + 0.0880132 * rgb.1 + 0.8955950 * rgb.2
        )
    }

    /// SMPTE ST 2084 EOTF：归一化码值 → 绝对亮度（nits）。
    static func pqEOTF(_ code: Float) -> Float {
        let m1: Float = 2610.0 / 16384.0
        let m2: Float = 2523.0 / 32.0
        let c1: Float = 3424.0 / 4096.0
        let c2: Float = 2413.0 / 128.0
        let c3: Float = 2392.0 / 128.0

        let powered = powf(max(code, 0), 1 / m2)
        let numerator = max(powered - c1, 0)
        let denominator = c2 - c3 * powered
        return 10000 * powf(numerator / denominator, 1 / m1)
    }

    /// 逆 EOTF：绝对亮度（nits） → PQ 码值。
    static func pqCode(forNits nits: Float) -> Float {
        let m1: Float = 2610.0 / 16384.0
        let m2: Float = 2523.0 / 32.0
        let c1: Float = 3424.0 / 4096.0
        let c2: Float = 2413.0 / 128.0
        let c3: Float = 2392.0 / 128.0

        let y = powf(max(nits, 0) / 10000, m1)
        return powf((c1 + c2 * y) / (1 + c3 * y), m2)
    }

    /// BT.2408 参考白：Core Image 把 PQ 线性化到「1.0 = 203 nits」。
    static let referenceWhiteNits: Float = 203
}

// MARK: - 像素读取

/// 把 CIImage 渲染到线性 BT.2020 的 float 位图并取色，模拟渲染器的最终输出。
struct PixelProbe {
    let context: CIContext

    init() {
        context = CIContext(options: [
            .workingColorSpace: TestColorSpaces.bt2020Linear,
            .outputColorSpace: TestColorSpaces.bt2020Linear,
            .cacheIntermediates: false
        ])
    }

    func sample(_ image: CIImage, x: CGFloat, y: CGFloat) -> (Float, Float, Float) {
        var buffer = [Float](repeating: 0, count: 4)
        context.render(
            image,
            toBitmap: &buffer,
            rowBytes: 4 * MemoryLayout<Float>.size,
            bounds: CGRect(x: x, y: y, width: 1, height: 1),
            format: .RGBAf,
            colorSpace: TestColorSpaces.bt2020Linear
        )
        return (buffer[0], buffer[1], buffer[2])
    }

    /// 取第 band 条竖带的中心点（band 从 0 开始，共 bandCount 条）。
    func sampleBand(_ image: CIImage, band: Int, bandCount: Int, width: CGFloat, height: CGFloat) -> (Float, Float, Float) {
        let bandWidth = width / CGFloat(bandCount)
        let x = bandWidth * CGFloat(band) + bandWidth / 2
        return sample(image, x: x, y: height / 2)
    }
}

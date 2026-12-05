import XCTest
import CoreImage
import CoreGraphics
import Metal
import UniformTypeIdentifiers
import UniformTypeIdentifiers

/// 解码管线集成测试：素材在运行时生成（32×32 / 64×64），
/// 断言解码结果的线性 BT.2020 数值、headroom、方向和色彩空间。
final class DecodePipelineTests: XCTestCase {
    private var directory: URL!
    private let probe = PixelProbe()

    override func setUpWithError() throws {
        directory = try TestAssetFactory.makeWorkingDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: - PNG（8-bit sRGB）

    func testPNGDecodesToExpectedLinearBT2020() throws {
        let colors = [RGB8.gray128, RGB8.red]
        let width = TestAssetFactory.smallWidth
        let height = TestAssetFactory.smallHeight
        let cgImage = try XCTUnwrap(TestAssetFactory.makeCGImage(
            pixels: TestAssetFactory.bandedPixels(colors: colors, width: width, height: height),
            width: width,
            height: height,
            colorSpace: TestColorSpaces.srgb
        ))
        let url = directory.appendingPathComponent("bands.png")
        XCTAssertTrue(TestAssetFactory.write(cgImage: cgImage, to: url, type: .png))

        let loaded = try DecodePipeline.decode(url: url)

        XCTAssertEqual(loaded.metadata.width, width)
        XCTAssertEqual(loaded.metadata.height, height)
        XCTAssertEqual(loaded.metadata.bitDepth, 8)
        XCTAssertFalse(loaded.metadata.hasAlpha)
        XCTAssertEqual(loaded.metadata.frameCount, 1)
        XCTAssertEqual(loaded.metadata.orientation, .up)
        XCTAssertEqual(loaded.metadata.contentHeadroom, 1.0, accuracy: 1e-6)
        XCTAssertEqual(loaded.metadata.colorSpaceName.lowercased(), "kcgcolorspacesrgb")

        // 中性灰在 sRGB→BT.2020 矩阵下保持不变
        let gray = TransferMath.srgbToLinear(128.0 / 255.0)
        assertColor(
            probe.sampleBand(loaded.image, band: 0, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (gray, gray, gray),
            accuracy: 1e-3,
            "灰色带"
        )

        let red = TransferMath.linearSRGBToBT2020((1, 0, 0))
        assertColor(
            probe.sampleBand(loaded.image, band: 1, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            red,
            accuracy: 1e-3,
            "红色带"
        )
    }

    // MARK: - JPEG（8-bit sRGB + EXIF 方向）

    func testJPEGDecodesWithOrientation() throws {
        let colors = [RGB8.gray128, RGB8.red]
        let width = TestAssetFactory.smallWidth
        let height = TestAssetFactory.smallHeight
        let cgImage = try XCTUnwrap(TestAssetFactory.makeCGImage(
            pixels: TestAssetFactory.bandedPixels(colors: colors, width: width, height: height),
            width: width,
            height: height,
            colorSpace: TestColorSpaces.srgb
        ))
        let url = directory.appendingPathComponent("rotated.jpg")
        XCTAssertTrue(TestAssetFactory.write(
            cgImage: cgImage,
            to: url,
            type: .jpeg,
            quality: 0.95,
            orientation: .right
        ))

        let loaded = try DecodePipeline.decode(url: url)

        XCTAssertEqual(loaded.metadata.orientation, .right, "EXIF Orientation=6 应被读出")
        XCTAssertEqual(loaded.metadata.width, width)
        XCTAssertEqual(loaded.metadata.height, height)
        XCTAssertEqual(loaded.metadata.contentHeadroom, 1.0, accuracy: 1e-6)

        let gray = TransferMath.srgbToLinear(128.0 / 255.0)
        assertColor(
            probe.sampleBand(loaded.image, band: 0, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (gray, gray, gray),
            accuracy: 8e-3,
            "灰色带（JPEG 有损）"
        )

        let red = TransferMath.linearSRGBToBT2020((1, 0, 0))
        assertColor(
            probe.sampleBand(loaded.image, band: 1, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            red,
            accuracy: 8e-3,
            "红色带（JPEG 有损）"
        )
    }

    // MARK: - ImageIO 大图代理

    func testImageIOSubsamplesWhenMaxDimensionIsSmallerThanSource() throws {
        let width = 512
        let height = 256
        let cgImage = try XCTUnwrap(TestAssetFactory.makeCGImage(
            pixels: TestAssetFactory.bandedPixels(
                colors: [.gray128, .red],
                width: width,
                height: height
            ),
            width: width,
            height: height,
            colorSpace: TestColorSpaces.srgb
        ))
        let url = directory.appendingPathComponent("proxy.jpg")
        XCTAssertTrue(TestAssetFactory.write(cgImage: cgImage, to: url, type: .jpeg, quality: 0.95))

        let preview = try DecodePipeline.decode(url: url, maxDimension: 128)
        XCTAssertEqual(preview.metadata.width, width)
        XCTAssertEqual(preview.metadata.height, height)
        XCTAssertEqual(preview.metadata.proxyFactor, 4)
        XCTAssertEqual(Int(preview.image.extent.width), 128)
        XCTAssertEqual(Int(preview.image.extent.height), 64)

        let full = try DecodePipeline.decode(url: url, maxDimension: 0)
        XCTAssertEqual(full.metadata.proxyFactor, 1)
        XCTAssertEqual(Int(full.image.extent.width), width)
        XCTAssertEqual(Int(full.image.extent.height), height)
    }

    // MARK: - HEIC

    func testHEICDecodesWithOrientation() throws {
        let colors = [RGB8.gray128, RGB8.red]
        let width = TestAssetFactory.smallWidth
        let height = TestAssetFactory.smallHeight
        let cgImage = try XCTUnwrap(TestAssetFactory.makeCGImage(
            pixels: TestAssetFactory.bandedPixels(colors: colors, width: width, height: height),
            width: width,
            height: height,
            colorSpace: TestColorSpaces.srgb
        ))
        let url = directory.appendingPathComponent("bands.heic")
        guard TestAssetFactory.write(cgImage: cgImage, to: url, type: .heic, orientation: .right) else {
            throw XCTSkip("当前系统无法写 HEIC，跳过")
        }

        let loaded = try DecodePipeline.decode(url: url)

        XCTAssertEqual(loaded.metadata.orientation, .right)
        XCTAssertEqual(loaded.metadata.width, width)
        XCTAssertEqual(loaded.metadata.height, height)
        XCTAssertEqual(loaded.metadata.contentHeadroom, 1.0, accuracy: 1e-6)

        let gray = TransferMath.srgbToLinear(128.0 / 255.0)
        assertColor(
            probe.sampleBand(loaded.image, band: 0, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (gray, gray, gray),
            accuracy: 8e-3,
            "灰色带（HEIC 有损）"
        )
    }

    // MARK: - 16-bit PNG

    func testPNG16KeepsDepthAndValues() throws {
        let width = 32
        let height = 32
        var values = [UInt16]()
        for _ in 0..<height {
            for x in 0..<width {
                let sample: UInt16 = x < width / 2 ? 32768 : 65535
                values.append(contentsOf: [sample, sample, sample, 65535])
            }
        }
        let url = directory.appendingPathComponent("bands16.png")
        guard TestAssetFactory.writePNG16(values: values, to: url, width: width, height: height) else {
            throw XCTSkip("无法写 16-bit PNG")
        }

        let loaded = try DecodePipeline.decode(url: url)
        XCTAssertEqual(loaded.metadata.bitDepth, 16, "16-bit PNG 不应被降到 8 位")

        let white = probe.sampleBand(loaded.image, band: 1, bandCount: 2, width: CGFloat(width), height: CGFloat(height))
        assertColor(white, (1, 1, 1), accuracy: 2e-3, "16-bit 白")

        // 16-bit 32768 ≈ 0.5 码值；与 8-bit 128 的结果相差不到 0.003
        let gray = TransferMath.srgbToLinear(0.5)
        assertColor(
            probe.sampleBand(loaded.image, band: 0, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (gray, gray, gray),
            accuracy: 3e-3,
            "16-bit 中灰"
        )
    }

    // MARK: - 32-bit float TIFF

    func testFloatTIFFKeepsExtendedRange() throws {
        let width = 32
        let height = 32
        let url = directory.appendingPathComponent("extended.tiff")
        try TestAssetFactory.writeFloatTIFF(
            colors: [(0.5, 0.5, 0.5), (4.0, 4.0, 4.0)],
            to: url,
            width: width,
            height: height,
            colorSpace: TestColorSpaces.linearSRGB
        )

        let loaded = try DecodePipeline.decode(url: url)
        XCTAssertEqual(loaded.metadata.width, width)
        XCTAssertEqual(loaded.metadata.height, height)
        XCTAssertEqual(loaded.metadata.bitDepth, 32, "float TIFF 应保持 32 位浮点")

        // 线性光 >1.0 必须一路保留到 BT.2020，不能在解码阶段被裁
        assertColor(
            probe.sampleBand(loaded.image, band: 0, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (0.5, 0.5, 0.5),
            accuracy: 2e-3,
            "float TIFF 中灰"
        )
        assertColor(
            probe.sampleBand(loaded.image, band: 1, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (4.0, 4.0, 4.0),
            accuracy: 0.02,
            "float TIFF 高光（4× SDR 白）"
        )
        XCTAssertEqual(
            loaded.metadata.contentHeadroom,
            4.0,
            accuracy: 0.05,
            "float TIFF 的 headroom 应由峰值统计补齐"
        )
    }

    // MARK: - JPEG XL

    func testJXLLosslessDecodesExactly() throws {
        let width = TestAssetFactory.hdrWidth
        let height = TestAssetFactory.hdrHeight
        let url = directory.appendingPathComponent("bands.jxl")
        try TestAssetFactory.writeJXL(sRGBColors: [.gray128, .red], to: url, width: width, height: height)

        let loaded = try DecodePipeline.decode(url: url)

        XCTAssertEqual(loaded.metadata.width, width)
        XCTAssertEqual(loaded.metadata.height, height)
        XCTAssertEqual(loaded.metadata.bitDepth, 16, "解码缓冲是 16-bit 浮点")
        XCTAssertEqual(loaded.metadata.sourceBitDepth, 8, "文件本身是 8-bit")
        XCTAssertEqual(loaded.metadata.contentHeadroom, 1.0, accuracy: 1e-6)
        XCTAssertEqual(loaded.metadata.orientation, .up)
        XCTAssertTrue(loaded.metadata.colorSpaceName.lowercased().contains("srgb"))

        let gray = TransferMath.srgbToLinear(128.0 / 255.0)
        assertColor(
            probe.sampleBand(loaded.image, band: 0, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (gray, gray, gray),
            accuracy: 2e-3,
            "JXL 灰色带"
        )

        let red = TransferMath.linearSRGBToBT2020((1, 0, 0))
        assertColor(
            probe.sampleBand(loaded.image, band: 1, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            red,
            accuracy: 2e-3,
            "JXL 红色带"
        )
    }

    func testJXLPQUsesAbsoluteLuminanceAndHeadroom() throws {
        let width = TestAssetFactory.hdrWidth
        let height = TestAssetFactory.hdrHeight
        let intensityTarget: Float = 1000
        let bandNits: [Float] = [92.6, 1000]
        let url = directory.appendingPathComponent("pq.jxl")
        try TestAssetFactory.writeJXLPQ(
            nitsPerBand: bandNits,
            to: url,
            width: width,
            height: height,
            intensityTarget: intensityTarget
        )

        let loaded = try DecodePipeline.decode(url: url)

        XCTAssertEqual(loaded.metadata.bitDepth, 16)
        XCTAssertTrue(loaded.metadata.colorSpaceName.lowercased().contains("pq"), "应保留 PQ 编码：\(loaded.metadata.colorSpaceName)")
        XCTAssertTrue(loaded.metadata.colorSpaceName.lowercased().contains("2100"), "应为 BT.2020 原色：\(loaded.metadata.colorSpaceName)")

        // 内容 headroom 按 intensity_target / 203 估算
        XCTAssertEqual(
            loaded.metadata.contentHeadroom,
            intensityTarget / TransferMath.referenceWhiteNits,
            accuracy: 0.02
        )

        // Core Image 把 PQ 线性化到「1.0 = 203 nits」，所以每带应等于 nits / 203
        for (index, nits) in bandNits.enumerated() {
            let expected = nits / TransferMath.referenceWhiteNits
            assertColor(
                probe.sampleBand(loaded.image, band: index, bandCount: bandNits.count, width: CGFloat(width), height: CGFloat(height)),
                (expected, expected, expected),
                accuracy: expected * 0.01,
                "PQ 色带 \(index)（\(nits) nits）"
            )
        }
    }

    // MARK: - Ultra HDR JPEG

    func testUltraHDRJPEGRecoversHDRValues() throws {
        let width = TestAssetFactory.hdrWidth
        let height = TestAssetFactory.hdrHeight
        let url = directory.appendingPathComponent("ultra.jpg")
        try TestAssetFactory.writeUltraHDRJPEG(linearP3Values: [1.0, 4.0], to: url, width: width, height: height)

        let loaded = try DecodePipeline.decode(url: url)

        XCTAssertEqual(loaded.metadata.width, width)
        XCTAssertEqual(loaded.metadata.height, height)
        XCTAssertTrue(
            loaded.metadata.colorSpaceName.lowercased().contains("p3"),
            "Ultra HDR 应保留 Display P3：\(loaded.metadata.colorSpaceName)"
        )
        // gain map 的 max_content_boost 是 4.0
        XCTAssertEqual(loaded.metadata.contentHeadroom, 4.0, accuracy: 0.05)

        assertColor(
            probe.sampleBand(loaded.image, band: 0, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (1, 1, 1),
            accuracy: 0.03,
            "SDR 参考白"
        )
        assertColor(
            probe.sampleBand(loaded.image, band: 1, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (4, 4, 4),
            accuracy: 0.2,
            "4× SDR 白的高光"
        )
    }

    // MARK: - OpenEXR

    func testEXRKeepsFloatRangeAndEstimatesHeadroom() throws {
        let width = 32
        let height = 32
        let url = directory.appendingPathComponent("extended.exr")
        guard TestAssetFactory.writeEXR(colors: [(0.5, 0.5, 0.5), (4, 4, 4)], to: url, width: width, height: height) else {
            throw XCTSkip("当前系统无法写 OpenEXR")
        }

        let loaded = try DecodePipeline.decode(url: url)

        XCTAssertEqual(loaded.metadata.width, width)
        XCTAssertEqual(loaded.metadata.height, height)
        XCTAssertEqual(loaded.metadata.bitDepth, 32, "EXR 应保持 32-bit float")
        XCTAssertTrue(
            loaded.metadata.colorSpaceName.lowercased().contains("linear"),
            "EXR 应被当作线性：\(loaded.metadata.colorSpaceName)"
        )

        assertColor(
            probe.sampleBand(loaded.image, band: 0, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (0.5, 0.5, 0.5),
            accuracy: 2e-3,
            "EXR 中灰"
        )
        assertColor(
            probe.sampleBand(loaded.image, band: 1, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (4, 4, 4),
            accuracy: 0.02,
            "EXR 高光"
        )
        XCTAssertEqual(
            loaded.metadata.contentHeadroom,
            4.0,
            accuracy: 0.05,
            "float 容器的 headroom 应由峰值统计补齐"
        )
    }

    // MARK: - Radiance HDR

    func testRadianceHDRDecodesLinearly() throws {
        let width = 32
        let height = 32
        let url = directory.appendingPathComponent("bands.hdr")
        try TestAssetFactory.writeRadianceHDR(
            linearBands: [0.5, 4.0],
            to: url,
            width: width,
            height: height
        )

        let loaded = try DecodePipeline.decode(url: url)

        XCTAssertEqual(loaded.metadata.width, width)
        XCTAssertEqual(loaded.metadata.height, height)
        XCTAssertTrue(
            loaded.metadata.colorSpaceName.lowercased().contains("linear"),
            "Radiance 应被当作线性：\(loaded.metadata.colorSpaceName)"
        )

        // RGBE 每通道 8 位尾数，误差按 1% 放
        assertColor(
            probe.sampleBand(loaded.image, band: 0, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (0.5, 0.5, 0.5),
            accuracy: 0.01,
            "Radiance 中灰"
        )
        assertColor(
            probe.sampleBand(loaded.image, band: 1, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (4, 4, 4),
            accuracy: 0.05,
            "Radiance 高光"
        )
        XCTAssertEqual(loaded.metadata.contentHeadroom, 4.0, accuracy: 0.05)
    }

    // MARK: - JPEG 2000

    func testJPEG2000DecodesToExpectedValues() throws {
        let width = 32
        let height = 32
        let url = directory.appendingPathComponent("bands.jp2")
        guard TestAssetFactory.writeJPEG2000(
            sRGBColors: [.gray128, .red],
            to: url,
            width: width,
            height: height
        ) else {
            throw XCTSkip("当前系统无法写 JPEG 2000")
        }

        let loaded = try DecodePipeline.decode(url: url)

        XCTAssertEqual(loaded.metadata.width, width)
        XCTAssertEqual(loaded.metadata.height, height)
        XCTAssertEqual(loaded.metadata.bitDepth, 8)
        XCTAssertEqual(loaded.metadata.contentHeadroom, 1.0, accuracy: 1e-6)

        let gray = TransferMath.srgbToLinear(128.0 / 255.0)
        assertColor(
            probe.sampleBand(loaded.image, band: 0, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            (gray, gray, gray),
            accuracy: 2e-3,
            "JP2 灰色带"
        )

        let red = TransferMath.linearSRGBToBT2020((1, 0, 0))
        assertColor(
            probe.sampleBand(loaded.image, band: 1, bandCount: 2, width: CGFloat(width), height: CGFloat(height)),
            red,
            accuracy: 2e-3,
            "JP2 红色带"
        )
    }

    func testFormatRegistryCoversNewContainers() {
        let expected = ["exr", "hdr", "jp2", "j2k", "jpx", "jpf"]
        for ext in expected {
            XCTAssertTrue(
                FormatRegistry.imageExtensions.contains(ext),
                "格式白名单应包含 .\(ext)"
            )
        }
    }

    // MARK: - HUD 元数据描述

    /// HUD 与信息面板展示用：色域 · 传递函数，以及源位深与解码位深的区分。
    func testHUDDescriptionsForBaselineFixtures() throws {
        let fixtures = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Baseline")

        let hif = try DecodePipeline.decode(url: fixtures.appendingPathComponent("06-10bit-heif-srgb.hif"))
        XCTAssertEqual(hif.metadata.bitDepthDescription, "10-bit")
        XCTAssertEqual(hif.metadata.colorSpaceDisplayName, "sRGB")

        let pq = try DecodePipeline.decode(url: fixtures.appendingPathComponent("07-hdr-avif-pq-10bit.avif"))
        XCTAssertEqual(pq.metadata.colorSpaceDisplayName, "BT.2020 · PQ")

        let gain = try DecodePipeline.decode(url: fixtures.appendingPathComponent("05-hdr-heic-gainmap.heic"))
        XCTAssertEqual(gain.metadata.sourceBitDepth, 8)
        XCTAssertGreaterThanOrEqual(gain.metadata.bitDepth, 10, "HDR 解码或融合应高于 8-bit 源")
        XCTAssertEqual(gain.metadata.colorSpaceDisplayName, "Display P3 · sRGB")

        let jxl = try DecodePipeline.decode(url: fixtures.appendingPathComponent("22-sdr-lossless.jxl"))
        XCTAssertEqual(jxl.metadata.sourceBitDepth, 8)
        XCTAssertEqual(jxl.metadata.bitDepth, 16)
        XCTAssertEqual(jxl.metadata.colorSpaceDisplayName, "sRGB")

        let ultra = try DecodePipeline.decode(url: fixtures.appendingPathComponent("20-ultra-hdr-gainmap.jpg"))
        XCTAssertEqual(ultra.metadata.sourceBitDepth, 8)
        XCTAssertEqual(ultra.metadata.bitDepth, 16)
        XCTAssertEqual(ultra.metadata.colorSpaceDisplayName, "Display P3 · Linear")
    }

    // MARK: - ISO 21496-1 增益图容器（HEIC / AVIF）

    func testHEICGainMapEndToEnd() throws {
        try assertISO1961RoundTrip(ext: "heic", type: .heic)
    }

    func testAVIFGainMapEndToEnd() throws {
        try assertISO1961RoundTrip(ext: "avif", type: UTType("public.avif") ?? .heic)
    }

    /// 整条链路：ImageIO 写出的增益图 → 解析 `HDRToneMap` 元数据 → 取增益图像素 → GPU 融合，
    /// 再与 ImageIO 自己的 HDR 解码逐带对照。
    private func assertISO1961RoundTrip(ext: String, type: UTType) throws {
        let width = TestAssetFactory.hdrWidth
        let height = TestAssetFactory.hdrHeight
        let url = directory.appendingPathComponent("gainmap.\(ext)")
        guard TestAssetFactory.writeISO1961GainMap(
            linearBands: [0.5, 4.0],
            to: url,
            width: width,
            height: height,
            headroom: 4,
            type: type
        ) else {
            throw XCTSkip("当前系统无法写 \(ext) 增益图")
        }

        let fused = try DecodePipeline.decode(url: url, preferSelfFusion: true)
        let summary = try XCTUnwrap(fused.metadata.gainMap, "\(ext) 应解析出 ISO 21496-1 增益图")
        XCTAssertEqual(summary.metadata.baseHeadroom, 0, accuracy: 0.01)
        XCTAssertEqual(summary.metadata.alternateHeadroom, 2, accuracy: 0.01, "2 EV = 4× 提亮")
        XCTAssertEqual(fused.metadata.contentHeadroom, 4, accuracy: 0.05)

        let selfLeft = probe.sampleBand(fused.image, band: 0, bandCount: 2, width: CGFloat(width), height: CGFloat(height))
        let selfRight = probe.sampleBand(fused.image, band: 1, bandCount: 2, width: CGFloat(width), height: CGFloat(height))

        XCTAssertEqual(selfLeft.0, 0.5, accuracy: 0.03, "SDR 参考带应仍在 0.5 附近")
        XCTAssertGreaterThan(selfRight.0, selfLeft.0 * 4, "增益图应把高光提亮 4 倍以上")

        // 与 ImageIO 的 HDR 解码逐带对照：两条实现应落在同一亮度上
        let reference = try DecodePipeline.decode(url: url, preferSelfFusion: false)
        let refLeft = probe.sampleBand(reference.image, band: 0, bandCount: 2, width: CGFloat(width), height: CGFloat(height))
        let refRight = probe.sampleBand(reference.image, band: 1, bandCount: 2, width: CGFloat(width), height: CGFloat(height))

        XCTAssertEqual(reference.metadata.contentHeadroom, 4, accuracy: 0.05)
        XCTAssertEqual(selfLeft.0, refLeft.0, accuracy: 0.02, "SDR 带与 ImageIO 不一致")
        XCTAssertEqual(selfRight.0, refRight.0, accuracy: 0.06, "高光带与 ImageIO 不一致")
    }

    // MARK: - 渲染器纹理路径

    /// 渲染器把 CIImage 写进 `rgba16Float` 的 `.private` 纹理再交给 EDR，
    /// 这里复现同一条路径，确认 >1.0 的线性值不会被裁掉。
    func testRendererTexturePathPreservesExtendedRange() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("没有可用的 Metal 设备")
        }
        guard let queue = device.makeCommandQueue() else {
            throw XCTSkip("无法创建 command queue")
        }

        let values: [Float] = [0.25, 1.0, 4.0, 8.0]
        var pixels = [Float]()
        for value in values {
            pixels.append(contentsOf: [value, value, value, 1])
        }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        let source = CIImage(
            bitmapData: data,
            bytesPerRow: values.count * 4 * MemoryLayout<Float>.size,
            size: CGSize(width: values.count, height: 1),
            format: .RGBAf,
            colorSpace: TestColorSpaces.linearSRGB
        )

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: values.count,
            height: 1,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .private
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))

        let context = CIContext(mtlDevice: device, options: [
            .workingColorSpace: TestColorSpaces.bt2020Linear,
            .outputColorSpace: TestColorSpaces.bt2020Linear,
            .cacheIntermediates: false
        ])
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        context.render(
            source,
            to: texture,
            commandBuffer: commandBuffer,
            bounds: CGRect(x: 0, y: 0, width: values.count, height: 1),
            colorSpace: TestColorSpaces.bt2020Linear
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let rowBytes = values.count * 8
        let readback = try XCTUnwrap(device.makeBuffer(length: rowBytes, options: .storageModeShared))
        let blitBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let blit = try XCTUnwrap(blitBuffer.makeBlitCommandEncoder())
        blit.copy(
            from: texture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: values.count, height: 1, depth: 1),
            to: readback,
            destinationOffset: 0,
            destinationBytesPerRow: rowBytes,
            destinationBytesPerImage: rowBytes
        )
        blit.endEncoding()
        blitBuffer.commit()
        blitBuffer.waitUntilCompleted()

        let samples = readback.contents().bindMemory(to: Float16.self, capacity: values.count * 4)
        for (index, expected) in values.enumerated() {
            XCTAssertEqual(
                Float(samples[index * 4]),
                expected,
                accuracy: max(0.004, expected * 0.004),
                "rgba16Float 纹理第 \(index) 个像素"
            )
        }
    }

    // MARK: - 大图代理解码

    func testProxyFactorComputation() {
        XCTAssertEqual(JXLImageDecoder.proxyFactor(width: 4000, height: 3000, maxDimension: 8192), 1)
        XCTAssertEqual(JXLImageDecoder.proxyFactor(width: 10000, height: 7500, maxDimension: 8192), 2)
        XCTAssertEqual(JXLImageDecoder.proxyFactor(width: 20000, height: 100, maxDimension: 8192), 3)
        XCTAssertEqual(JXLImageDecoder.proxyFactor(width: 10000, height: 7500, maxDimension: 0), 1, "0 表示全尺寸")
    }

    func testJXLProxyDecodeKeepsColorAndReportsSourceSize() throws {
        let width = 1200
        let height = 800
        let url = directory.appendingPathComponent("large.jxl")
        try TestAssetFactory.writeJXL(sRGBColors: [.red, .white], to: url, width: width, height: height)

        let full = try DecodePipeline.decode(url: url, maxDimension: 0)
        XCTAssertEqual(full.metadata.proxyFactor, 1)
        XCTAssertEqual(full.image.extent.width, CGFloat(width))

        let proxied = try DecodePipeline.decode(url: url, maxDimension: 600)
        XCTAssertEqual(proxied.metadata.width, width, "HUD 仍报告源尺寸")
        XCTAssertEqual(proxied.metadata.height, height)
        XCTAssertEqual(proxied.metadata.proxyFactor, 2)
        XCTAssertEqual(proxied.image.extent.width, 600, "像素按 1/2 降采样")
        XCTAssertEqual(proxied.image.extent.height, 400)

        // 格点采样后两条色带的颜色不变
        let red = TransferMath.linearSRGBToBT2020((1, 0, 0))
        assertColor(
            probe.sampleBand(proxied.image, band: 0, bandCount: 2, width: 600, height: 400),
            red,
            accuracy: 5e-3,
            "代理图左带"
        )
        assertColor(
            probe.sampleBand(proxied.image, band: 1, bandCount: 2, width: 600, height: 400),
            (1, 1, 1),
            accuracy: 5e-3,
            "代理图右带"
        )
    }

    // MARK: - 真实素材回归（可选）

    /// 真实相机文件不做成仓库素材；设置 `HDRVIEWER_TEST_SAMPLES` 指向样本目录即可运行。
    func testRealRawSampleRegression() throws {
        guard let path = ProcessInfo.processInfo.environment["HDRVIEWER_TEST_SAMPLES"] else {
            throw XCTSkip("未设置 HDRVIEWER_TEST_SAMPLES，跳过真实素材回归")
        }
        let folder = URL(fileURLWithPath: path)
        let rawExtensions: Set<String> = ["dng", "arw", "cr3", "nef", "raf", "orf", "rw2"]
        let contents = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        guard let sample = contents.first(where: { rawExtensions.contains($0.pathExtension.lowercased()) }) else {
            throw XCTSkip("\(path) 下没有 RAW 样本")
        }

        let loaded = try DecodePipeline.decode(url: sample)

        XCTAssertGreaterThan(loaded.metadata.width, 0)
        XCTAssertGreaterThan(loaded.metadata.height, 0)
        XCTAssertGreaterThanOrEqual(loaded.metadata.contentHeadroom, 1)
        XCTAssertEqual(loaded.image.extent.width, CGFloat(loaded.metadata.width), accuracy: 1)
        XCTAssertEqual(loaded.image.extent.height, CGFloat(loaded.metadata.height), accuracy: 1)

        // EDR 0 关闭扩展动态范围，峰值应明显低于默认值；默认 1 才带回高光余量。
        // 不同机型的基线不同（ARW 恰好回到 1.0，RAF 约 1.07），只比较相对关系。
        let edrOff = try DecodePipeline.decode(url: sample, rawExtendedDynamicRangeAmount: 0)
        XCTAssertLessThan(edrOff.metadata.contentHeadroom, 1.2, "EDR=0 应基本回到 SDR 范围")
        XCTAssertLessThan(
            edrOff.metadata.contentHeadroom,
            loaded.metadata.contentHeadroom,
            "EDR=0 的峰值应低于默认值"
        )
        let edrMax = try DecodePipeline.decode(url: sample, rawExtendedDynamicRangeAmount: 2)
        XCTAssertGreaterThanOrEqual(
            edrMax.metadata.contentHeadroom,
            loaded.metadata.contentHeadroom - 1e-3,
            "EDR=2 的峰值不应低于默认值"
        )

        // RAW 输出是场景线性，中心像素应有内容（不是全黑/全白）
        let center = probe.sample(
            loaded.image,
            x: loaded.image.extent.midX,
            y: loaded.image.extent.midY
        )
        XCTAssertGreaterThan(center.0 + center.1 + center.2, 0.01)
    }

    // MARK: - 辅助

    private func assertColor(
        _ actual: (Float, Float, Float),
        _ expected: (Float, Float, Float),
        accuracy: Float,
        _ message: String
    ) {
        XCTAssertEqual(actual.0, expected.0, accuracy: accuracy, "\(message) R")
        XCTAssertEqual(actual.1, expected.1, accuracy: accuracy, "\(message) G")
        XCTAssertEqual(actual.2, expected.2, accuracy: accuracy, "\(message) B")
    }
}

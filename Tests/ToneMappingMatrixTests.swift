import XCTest
import Metal
import CoreGraphics

/// HDR 显示验证矩阵：用与实时渲染完全相同的 Metal pipeline 做离线渲染，
/// 覆盖「内容 headroom × 显示 headroom」的典型组合。
final class ToneMappingMatrixTests: XCTestCase {
    private var device: MTLDevice!
    private var queue: MTLCommandQueue!
    private var pipeline: ToneMapPipeline!

    override func setUpWithError() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("没有可用的 Metal 设备")
        }
        self.device = device
        self.queue = try XCTUnwrap(device.makeCommandQueue())
        self.pipeline = try XCTUnwrap(ToneMapPipeline(device: device))
    }

    // MARK: - 矩阵

    /// SDR 内容（headroom 1.0）在 SDR 屏上原样输出。
    func testSDRContentOnSDRDisplay() throws {
        let input: [(Float, Float, Float)] = [(0.05, 0.05, 0.05), (0.5, 0.5, 0.5), (1, 1, 1)]
        let output = try render(input, displayHeadroom: 1.0, contentHeadroom: 1.0)
        assertEqual(output, input, accuracy: 2e-3, "SDR 直通")
    }

    /// SDR 内容在 HDR 屏上不做 tone mapping，也不被提亮。
    func testSDRContentOnHDRDisplay() throws {
        let input: [(Float, Float, Float)] = [(0.1, 0.1, 0.1), (0.5, 0.5, 0.5), (1, 1, 1)]
        let output = try render(input, displayHeadroom: 4.0, contentHeadroom: 1.0)
        assertEqual(output, input, accuracy: 2e-3, "SDR 内容不因屏幕而改变")
    }

    /// HDR 内容（4×）在 SDR 屏上被压缩进 [0,1]，且低位保持不变。
    func testHDRContentOnSDRDisplay() throws {
        let input: [(Float, Float, Float)] = [(0.5, 0.5, 0.5), (1, 1, 1), (3, 3, 3), (4, 4, 4)]
        let output = try render(input, displayHeadroom: 1.0, contentHeadroom: 4.0)

        XCTAssertEqual(output[0].0, 0.5, accuracy: 5e-3, "膝盖以下（0.75）不应被改动")
        for (index, sample) in output.enumerated() {
            XCTAssertLessThanOrEqual(sample.0, 1.0 + 1e-3, "第 \(index) 个采样超出 SDR 上限")
            let expected = mapLuminance(input[index].0, displayHeadroom: 1.0)
            XCTAssertEqual(sample.0, expected, accuracy: 3e-3, "第 \(index) 个采样与解析曲线不一致")
        }
        XCTAssertEqual(output.last!.0, 1.0, accuracy: 5e-3, "最高光应压到显示上限")
    }

    /// 显示 headroom 2× 时，4× 内容只压到 2× 以内，且仍保持在解析曲线上。
    func testHDRContentOnHeadroom2Display() throws {
        let input: [(Float, Float, Float)] = [(1, 1, 1), (2, 2, 2), (4, 4, 4)]
        let output = try render(input, displayHeadroom: 2.0, contentHeadroom: 4.0)

        for (index, sample) in output.enumerated() {
            XCTAssertLessThanOrEqual(sample.0, 2.0 + 1e-3)
            let expected = mapLuminance(input[index].0, displayHeadroom: 2.0)
            XCTAssertEqual(sample.0, expected, accuracy: 5e-3, "第 \(index) 个采样与解析曲线不一致")
        }
        XCTAssertGreaterThan(output.last!.0, 1.9, "2× 屏应能显示接近 2× 的高光")
    }

    /// 内容 headroom 与显示 headroom 相等时仍按 0.75 膝点压缩，不越过显示上限。
    func testHDRContentOnMatchingDisplay() throws {
        let input: [(Float, Float, Float)] = [(1, 1, 1), (3, 3, 3), (4, 4, 4)]
        let output = try render(input, displayHeadroom: 4.0, contentHeadroom: 4.0)

        XCTAssertLessThanOrEqual(output.last!.0, 4.0 + 1e-3)
        XCTAssertEqual(output.last!.0, mapLuminance(4, displayHeadroom: 4.0), accuracy: 1e-2)
        XCTAssertGreaterThan(output.last!.0, 3.5, "4× 屏上 4× 内容应基本保留")
    }

    /// 极端内容（16×）在 4× 屏上压缩到 4× 以内。
    func testExtremeContentOnHDRDisplay() throws {
        let output = try render([(16, 16, 16)], displayHeadroom: 4.0, contentHeadroom: 16.0)
        XCTAssertLessThanOrEqual(output[0].0, 4.0 + 1e-3)
        XCTAssertGreaterThan(output[0].0, 3.9, "压缩曲线应渐近于显示上限")
    }

    /// 亮度域压缩必须保色相：RGB 比例不变。
    func testHueIsPreserved() throws {
        let input: [(Float, Float, Float)] = [(4, 2, 1)]
        let output = try render(input, displayHeadroom: 1.0, contentHeadroom: 4.0)

        let ratioRG = output[0].0 / output[0].1
        let ratioRB = output[0].0 / output[0].2
        XCTAssertEqual(ratioRG, 2.0, accuracy: 0.01, "R:G 比例应保持 2:1")
        XCTAssertEqual(ratioRB, 4.0, accuracy: 0.02, "R:B 比例应保持 4:1")
    }

    /// 曲线单调：更亮的内容不能压得比更暗的还暗，否则会出现「高光反转」。
    func testToneMapIsMonotonic() throws {
        let input = stride(from: Float(0), through: 8, by: 0.25).map { ($0, $0, $0) }
        let output = try render(input, displayHeadroom: 1.0, contentHeadroom: 8.0)
        for index in 1..<output.count {
            XCTAssertGreaterThanOrEqual(
                output[index].0,
                output[index - 1].0 - 1e-4,
                "第 \(index) 个采样出现反转"
            )
        }
    }

    /// GMNet gain map 在 tone mapping 之前乘到线性光上；strength=0 必须原样。
    func testGainMapScalesLinearLight() throws {
        let input: [(Float, Float, Float)] = [(0.25, 0.25, 0.25)]
        let gain = try makeGainTexture(value: 1)

        let noGain = try render(
            input,
            displayHeadroom: 1,
            contentHeadroom: 1,
            gainMap: gain,
            gainScale: 0
        )
        XCTAssertEqual(noGain[0].0, 0.25, accuracy: 2e-3, "strength=0 不应改变 SDR")

        let fullGain = try render(
            input,
            displayHeadroom: 4,
            contentHeadroom: 2,
            gainMap: gain,
            gainScale: 1
        )
        // 0.25 * 2^1 = 0.5；display headroom 4 时低于 knee，不压缩。
        XCTAssertEqual(fullGain[0].0, 0.5, accuracy: 2e-3, "gain map 应在线性域生效")
    }

    /// 源纹理来自 CIContext.render（row 0 = 图像底部），gain map 来自 CGImage
    /// （row 0 = 图像顶部），shader 必须再做一次 V 翻转才能对齐。
    func testGainMapVFlipMatchesCIContextTexture() throws {
        // source row 0 = bottom (0.25), row 1 = top (0.5)
        let source = try makeTexture(
            width: 1,
            height: 2,
            pixels: [
                Float16(0.25), 0, 0, 1,
                Float16(0.5), 0, 0, 1
            ]
        )
        // gain row 0 = top (1.0), row 1 = bottom (0)
        let gain = try makeGainTexture(
            width: 1,
            height: 2,
            values: [Float16(1.0), Float16(0)]
        )
        let output = try makeTexture(
            width: 1,
            height: 2,
            pixels: [Float16](repeating: 0, count: 8)
        )

        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        pipeline.encode(
            input: source,
            output: output,
            commandBuffer: commandBuffer,
            displayHeadroom: 1,
            contentHeadroom: 1,
            gainMap: gain,
            gainScale: 1
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        // Render target 的 row 0 在读取时对应画面顶部；顶部 source 0.5
        // 应拿 gain 顶行 1.0，底部 source 0.25 应拿 gain 底行 0。
        let rows = read2D(output, width: 1, height: 2)
        XCTAssertEqual(rows[0], 1.0, accuracy: 2e-3, "顶部应使用 gain map 顶行")
        XCTAssertEqual(rows[1], 0.25, accuracy: 2e-3, "底部应使用 gain map 底行")
    }

    /// 基础曝光/暗部调整走同一 shader。
    func testExposureAndShadowAdjustments() throws {
        let exposure = try render(
            [(0.25, 0.25, 0.25)],
            displayHeadroom: 4,
            contentHeadroom: 1,
            adjustments: ImageAdjustments(exposure: 1)
        )
        XCTAssertEqual(exposure[0].0, 0.5, accuracy: 2e-3)

        let shadow = try render(
            [(0.05, 0.05, 0.05)],
            displayHeadroom: 4,
            contentHeadroom: 1,
            adjustments: ImageAdjustments(shadows: 1)
        )
        XCTAssertGreaterThan(shadow[0].0, 0.05)

        let contrast = try render(
            [(0.5, 0.5, 0.5)],
            displayHeadroom: 4,
            contentHeadroom: 1,
            adjustments: ImageAdjustments(contrast: 1)
        )
        XCTAssertGreaterThan(contrast[0].0, 0.5)
    }

    /// 阈值判断与 shader 的 `params.w` 保持一致。
    func testToneMappingThreshold() {
        XCTAssertFalse(ToneMapPipeline.isToneMappingEnabled(contentHeadroom: 1.0))
        XCTAssertFalse(ToneMapPipeline.isToneMappingEnabled(contentHeadroom: 1.01))
        XCTAssertTrue(ToneMapPipeline.isToneMappingEnabled(contentHeadroom: 1.05))
        XCTAssertTrue(ToneMapPipeline.isToneMappingEnabled(contentHeadroom: 4.0))
    }

    // MARK: - 辅助

    /// 设计文档里的压缩曲线（亮度域）。
    private func mapLuminance(_ luminance: Float, displayHeadroom: Float) -> Float {
        let headroom = max(displayHeadroom, 1.0)
        let knee = ToneMapPipeline.kneeRatio * headroom
        guard luminance > knee else { return luminance }
        let t = tanhf((luminance - knee) / max(headroom - knee, 1e-4))
        return knee + (headroom - knee) * t
    }

    private func assertEqual(
        _ actual: [(Float, Float, Float)],
        _ expected: [(Float, Float, Float)],
        accuracy: Float,
        _ message: String
    ) {
        XCTAssertEqual(actual.count, expected.count)
        for index in 0..<actual.count {
            XCTAssertEqual(actual[index].0, expected[index].0, accuracy: accuracy, "\(message) 第 \(index) 个 R")
            XCTAssertEqual(actual[index].1, expected[index].1, accuracy: accuracy, "\(message) 第 \(index) 个 G")
            XCTAssertEqual(actual[index].2, expected[index].2, accuracy: accuracy, "\(message) 第 \(index) 个 B")
        }
    }

    private func render(
        _ colors: [(Float, Float, Float)],
        displayHeadroom: Float,
        contentHeadroom: Float,
        gainMap: MTLTexture? = nil,
        gainScale: Float = 0,
        adjustments: ImageAdjustments = .identity
    ) throws -> [(Float, Float, Float)] {
        let width = colors.count
        var pixels = [Float16]()
        pixels.reserveCapacity(width * 4)
        for color in colors {
            pixels.append(contentsOf: [Float16(color.0), Float16(color.1), Float16(color.2), 1])
        }

        let input = try makeTexture(width: width, pixels: pixels)
        let output = try makeTexture(width: width, pixels: [Float16](repeating: 0, count: width * 4))

        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        pipeline.encode(
            input: input,
            output: output,
            commandBuffer: commandBuffer,
            displayHeadroom: displayHeadroom,
            contentHeadroom: contentHeadroom,
            gainMap: gainMap,
            gainScale: gainScale,
            adjustments: adjustments
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let result = read(output, width: width)
        return result.map { ($0.r, $0.g, $0.b) }
    }

    private func makeGainTexture(value: Float) throws -> MTLTexture {
        try makeGainTexture(width: 1, height: 1, values: [Float16(value)])
    }

    private func makeGainTexture(width: Int, height: Int, values: [Float16]) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        values.withUnsafeBytes { buffer in
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: buffer.baseAddress!,
                bytesPerRow: width * MemoryLayout<Float16>.stride
            )
        }
        return texture
    }

    private func makeTexture(width: Int, pixels: [Float16]) throws -> MTLTexture {
        try makeTexture(width: width, height: 1, pixels: pixels)
    }

    private func makeTexture(width: Int, height: Int, pixels: [Float16]) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        pixels.withUnsafeBytes { buffer in
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: buffer.baseAddress!,
                bytesPerRow: width * 8
            )
        }
        return texture
    }

    private func read2D(_ texture: MTLTexture, width: Int, height: Int) -> [Float] {
        var storage = [Float16](repeating: 0, count: width * height * 4)
        storage.withUnsafeMutableBytes { buffer in
            texture.getBytes(
                buffer.baseAddress!,
                bytesPerRow: width * 8,
                from: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0
            )
        }
        return (0..<(width * height)).map { index in
            Float(storage[index * 4])
        }
    }

    private func read(_ texture: MTLTexture, width: Int) -> [(r: Float, g: Float, b: Float, a: Float)] {
        var storage = [Float16](repeating: 0, count: width * 4)
        storage.withUnsafeMutableBytes { buffer in
            texture.getBytes(
                buffer.baseAddress!,
                bytesPerRow: width * 8,
                from: MTLRegionMake2D(0, 0, width, 1),
                mipmapLevel: 0
            )
        }
        return (0..<width).map { index in
            let base = index * 4
            return (
                Float(storage[base]),
                Float(storage[base + 1]),
                Float(storage[base + 2]),
                Float(storage[base + 3])
            )
        }
    }
}

import XCTest
import Metal
import CoreGraphics

/// fit 模式构图数学：图像要完整放进「去掉底部悬浮胶片条后的可见区域」。
/// inset 为 0 时必须与旧的整窗适配公式完全一致。
final class ImageRendererFitMappingTests: XCTestCase {

    /// 16:9 窗口放 3:2 图（旧公式路径：imageAspect < viewAspect，宽度收缩）。
    func testInsetZeroMatchesFullWindowFit() {
        let mapping = ImageRenderer.fitMapping(
            imageSize: CGSize(width: 1920, height: 1280),
            drawableSize: CGSize(width: 1920, height: 1080),
            bottomInsetPixels: 0
        )
        XCTAssertEqual(mapping.scale.x, 0.84375, accuracy: 1e-6, "宽度收缩为 ai/va")
        XCTAssertEqual(mapping.scale.y, 1.0, accuracy: 1e-6, "高度铺满整窗")
        XCTAssertEqual(mapping.ndcShift, 0, accuracy: 1e-6, "无 inset 不偏移")
    }

    /// 16:9 窗口放 16:9 图：两个方向都铺满。
    func testInsetZeroSameAspectFills() {
        let mapping = ImageRenderer.fitMapping(
            imageSize: CGSize(width: 1920, height: 1080),
            drawableSize: CGSize(width: 1920, height: 1080),
            bottomInsetPixels: 0
        )
        XCTAssertEqual(mapping.scale.x, 1.0, accuracy: 1e-6)
        XCTAssertEqual(mapping.scale.y, 1.0, accuracy: 1e-6)
        XCTAssertEqual(mapping.ndcShift, 0, accuracy: 1e-6)
    }

    /// drawable 1000×1000、inset 200：可见区 800。宽图（1.6 > 1.25）宽度铺满，
    /// 绘制高 625 ≤ 800，中心上移 inset/2 = 100px（NDC 0.2）。
    func testWideImageWithInsetFillsWidth() {
        let mapping = ImageRenderer.fitMapping(
            imageSize: CGSize(width: 1600, height: 1000),
            drawableSize: CGSize(width: 1000, height: 1000),
            bottomInsetPixels: 200
        )
        XCTAssertEqual(mapping.scale.x, 1.0, accuracy: 1e-6)
        XCTAssertEqual(mapping.scale.y, 0.625, accuracy: 1e-6)
        XCTAssertEqual(mapping.ndcShift, 0.2, accuracy: 1e-6)
    }

    /// drawable 1000×1000、inset 200：竖图（0.5 ≤ 1.25）高度铺满可见区 800，
    /// 宽度收缩到 400，中心上移 NDC 0.2。
    func testPortraitImageWithInsetFillsVisibleHeight() {
        let mapping = ImageRenderer.fitMapping(
            imageSize: CGSize(width: 500, height: 1000),
            drawableSize: CGSize(width: 1000, height: 1000),
            bottomInsetPixels: 200
        )
        XCTAssertEqual(mapping.scale.x, 0.4, accuracy: 1e-6)
        XCTAssertEqual(mapping.scale.y, 0.8, accuracy: 1e-6)
        XCTAssertEqual(mapping.ndcShift, 0.2, accuracy: 1e-6)
    }

    /// 退化输入：零尺寸或 inset 覆盖整个高度时回退单位映射，不产生 NaN。
    func testDegenerateSizesFallBackToIdentity() {
        for (imageSize, drawableSize, inset) in [
            (CGSize.zero, CGSize(width: 100, height: 100), CGFloat(10)),
            (CGSize(width: 10, height: 10), CGSize.zero, CGFloat(10)),
            (CGSize(width: 10, height: 10), CGSize(width: 100, height: 100), CGFloat(100)),
            (CGSize(width: 10, height: 10), CGSize(width: 100, height: 100), CGFloat(150))
        ] {
            let mapping = ImageRenderer.fitMapping(
                imageSize: imageSize,
                drawableSize: drawableSize,
                bottomInsetPixels: Float(inset)
            )
            XCTAssertEqual(mapping.scale.x, 1.0, accuracy: 1e-6, "imageSize=\(imageSize)")
            XCTAssertEqual(mapping.scale.y, 1.0, accuracy: 1e-6, "imageSize=\(imageSize)")
            XCTAssertEqual(mapping.ndcShift, 0, accuracy: 1e-6, "imageSize=\(imageSize)")
        }
    }
}

/// 用与实时渲染完全相同的 Metal pipeline 做离线渲染，验证 fit 构图的几何行为：
/// 有 inset 时图像必须正好落在可见区域内，inset 区域保持 clear 色。
final class ImageRendererFitRenderTests: XCTestCase {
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

    /// 100×100 drawable、底部 inset 40：竖图（1:2）应正好放进上方 60 行——
    /// 行 60–99（inset 区）为 clear 红，图像下半绿、上半蓝，水平居中。
    func testFitShiftsImageAboveBottomInset() throws {
        let mapping = ImageRenderer.fitMapping(
            imageSize: CGSize(width: 50, height: 100),
            drawableSize: CGSize(width: 100, height: 100),
            bottomInsetPixels: 40
        )
        XCTAssertEqual(mapping.scale.x, 0.3, accuracy: 1e-5)
        XCTAssertEqual(mapping.scale.y, 0.6, accuracy: 1e-5)
        XCTAssertEqual(mapping.ndcShift, 0.4, accuracy: 1e-5)

        // 输入纹理 50×100：行 0–49 绿、行 50–99 蓝（行 0 = V0 = 图像底部）。
        let input = try makeTexture(width: 50, height: 100) { row, _ in
            row < 50 ? (0, 1, 0) : (0, 0, 1)
        }
        let output = try makeTexture(width: 100, height: 100) { _, _ in (0, 0, 0) }

        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        pipeline.encode(
            input: input,
            output: output,
            commandBuffer: commandBuffer,
            displayHeadroom: 1.0,
            contentHeadroom: 1.0,
            scale: mapping.scale,
            offset: SIMD2<Float>(0, mapping.ndcShift),
            // clear 用纯红，和图像内容（绿/蓝）与黑色区分开。
            clearColor: MTLClearColor(red: 1, green: 0, blue: 0, alpha: 1)
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let pixels = try read(output, width: 100, height: 100)

        // inset 区（底部 40 行）= clear 红
        assertColor(sample(atRow: 95, col: 50, pixels: pixels), (1, 0, 0), "inset 区应为 clear")
        assertColor(sample(atRow: 70, col: 50, pixels: pixels), (1, 0, 0), "inset 区应为 clear")
        // 可见区：图像下半绿（纹理行 0–49 → 输出行约 30–60）
        assertColor(sample(atRow: 50, col: 50, pixels: pixels), (0, 1, 0), "图像下半应为绿")
        // 图像上半蓝（纹理行 50–99 → 输出行约 0–30）；此行同时在 shift=0 时是 clear，
        // 用来证明图像确实被抬高了半个 inset。
        assertColor(sample(atRow: 10, col: 50, pixels: pixels), (0, 0, 1), "图像上半应为蓝")
        // 水平居中：图像宽 30px（列 35–64），列 5 在图像外
        assertColor(sample(atRow: 50, col: 5, pixels: pixels), (1, 0, 0), "图像左右应留边")
    }

    /// inset = 0：退化为整窗适配，竖图上下顶满（旧行为），底边落在窗口底。
    func testZeroInsetFillsFullHeight() throws {
        let mapping = ImageRenderer.fitMapping(
            imageSize: CGSize(width: 50, height: 100),
            drawableSize: CGSize(width: 100, height: 100),
            bottomInsetPixels: 0
        )
        XCTAssertEqual(mapping.scale.x, 0.5, accuracy: 1e-5)
        XCTAssertEqual(mapping.scale.y, 1.0, accuracy: 1e-5)
        XCTAssertEqual(mapping.ndcShift, 0, accuracy: 1e-5)

        let input = try makeTexture(width: 50, height: 100) { row, _ in
            row < 50 ? (0, 1, 0) : (0, 0, 1)
        }
        let output = try makeTexture(width: 100, height: 100) { _, _ in (0, 0, 0) }

        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        pipeline.encode(
            input: input,
            output: output,
            commandBuffer: commandBuffer,
            displayHeadroom: 1.0,
            contentHeadroom: 1.0,
            scale: mapping.scale,
            offset: SIMD2<Float>(0, 0),
            clearColor: MTLClearColor(red: 1, green: 0, blue: 0, alpha: 1)
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let pixels = try read(output, width: 100, height: 100)
        assertColor(sample(atRow: 5, col: 50, pixels: pixels), (0, 0, 1), "顶满时应触及窗口顶")
        assertColor(sample(atRow: 95, col: 50, pixels: pixels), (0, 1, 0), "顶满时应触及窗口底")
        assertColor(sample(atRow: 50, col: 5, pixels: pixels), (1, 0, 0), "左右应留边")
    }

    // MARK: - 辅助

    private func makeTexture(
        width: Int,
        height: Int,
        _ colorAt: (Int, Int) -> (Float, Float, Float)
    ) throws -> MTLTexture {
        var pixels = [Float16](repeating: 0, count: width * height * 4)
        for row in 0..<height {
            for col in 0..<width {
                let color = colorAt(row, col)
                let base = (row * width + col) * 4
                pixels[base] = Float16(color.0)
                pixels[base + 1] = Float16(color.1)
                pixels[base + 2] = Float16(color.2)
                pixels[base + 3] = 1
            }
        }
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

    private func read(_ texture: MTLTexture, width: Int, height: Int) throws -> [Float16] {
        var storage = [Float16](repeating: 0, count: width * height * 4)
        storage.withUnsafeMutableBytes { buffer in
            texture.getBytes(
                buffer.baseAddress!,
                bytesPerRow: width * 8,
                from: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0
            )
        }
        return storage
    }

    private func sample(atRow row: Int, col: Int, pixels: [Float16]) -> (Float, Float, Float) {
        let base = (row * 100 + col) * 4
        return (Float(pixels[base]), Float(pixels[base + 1]), Float(pixels[base + 2]))
    }

    private func assertColor(
        _ actual: (Float, Float, Float),
        _ expected: (Float, Float, Float),
        _ message: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(actual.0, expected.0, accuracy: 3e-2, "\(message) R", file: file, line: line)
        XCTAssertEqual(actual.1, expected.1, accuracy: 3e-2, "\(message) G", file: file, line: line)
        XCTAssertEqual(actual.2, expected.2, accuracy: 3e-2, "\(message) B", file: file, line: line)
    }
}

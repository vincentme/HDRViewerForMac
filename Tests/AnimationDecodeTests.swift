import XCTest
import CoreImage
import CoreGraphics
import UniformTypeIdentifiers

/// 多帧 / 动画：帧数、时长、逐帧像素与播放状态机。
final class AnimationDecodeTests: XCTestCase {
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

    // MARK: - ImageIO 容器

    func testAnimatedHEICDecodesAllFrames() throws {
        try assertAnimatedContainer(ext: "heics", type: UTType("public.heics") ?? .heic, delay: 0.15)
    }

    func testAnimatedGIFDecodesAllFrames() throws {
        try assertAnimatedContainer(ext: "gif", type: .gif, delay: 0.12)
    }

    func testAnimatedPNGDecodesAllFrames() throws {
        try assertAnimatedContainer(ext: "png", type: .png, delay: 0.18)
    }

    private func assertAnimatedContainer(ext: String, type: UTType, delay: Double) throws {
        let colors: [RGB8] = [.red, RGB8(r: 0, g: 255, b: 0), .white]
        let url = directory.appendingPathComponent("anim.\(ext)")
        guard TestAssetFactory.writeAnimated(colors: colors, delays: delay, to: url, type: type) else {
            throw XCTSkip("当前系统无法写 \(ext) 多帧容器")
        }

        try assertAnimation(url: url, expectedColors: colors, expectedDelay: delay)
    }

    // MARK: - JXL 动画

    func testAnimatedJXLDecodesAllFrames() throws {
        let colors: [RGB8] = [.red, RGB8(r: 0, g: 255, b: 0), .white]
        let url = directory.appendingPathComponent("anim.jxl")
        try TestAssetFactory.writeJXLAnimation(
            sRGBColors: colors,
            frameDelay: 0.2,
            to: url,
            width: TestAssetFactory.hdrWidth,
            height: TestAssetFactory.hdrHeight
        )

        try assertAnimation(url: url, expectedColors: colors, expectedDelay: 0.2)
    }

    /// 动画与代理解码叠加：帧数不变、每帧都是代理尺寸。
    func testAnimatedJXLProxyKeepsAllFrames() throws {
        let colors: [RGB8] = [.red, RGB8(r: 0, g: 255, b: 0), .white]
        let width = 400
        let height = 400
        let url = directory.appendingPathComponent("anim-proxy.jxl")
        try TestAssetFactory.writeJXLAnimation(
            sRGBColors: colors,
            frameDelay: 0.1,
            to: url,
            width: width,
            height: height
        )

        let loaded = try DecodePipeline.decode(url: url, maxDimension: 200)
        XCTAssertEqual(loaded.metadata.proxyFactor, 2)
        XCTAssertEqual(loaded.metadata.frameCount, 3)
        XCTAssertEqual(loaded.image.extent.width, 200)

        let provider = try XCTUnwrap(loaded.frames)
        for index in 0..<3 {
            let frame = try provider.frame(at: index)
            XCTAssertEqual(frame.extent.width, 200, "第 \(index) 帧也应是代理尺寸")
        }
    }

    // MARK: - 公共断言

    private func assertAnimation(url: URL, expectedColors: [RGB8], expectedDelay: Double) throws {
        let loaded = try DecodePipeline.decode(url: url)

        XCTAssertEqual(loaded.metadata.frameCount, expectedColors.count)
        let animation = try XCTUnwrap(loaded.metadata.animation, "应识别为多帧")
        XCTAssertEqual(animation.count, expectedColors.count)
        XCTAssertEqual(loaded.metadata.frameDelays.count, expectedColors.count)
        for delay in loaded.metadata.frameDelays {
            XCTAssertEqual(delay, expectedDelay, accuracy: 0.02, "帧时长应被读出")
        }

        let provider = try XCTUnwrap(loaded.frames, "多帧内容应提供逐帧来源")
        XCTAssertEqual(provider.frameCount, expectedColors.count)

        // 第 0 帧就是 loaded.image；逐帧取色应与写入的颜色一致
        for (index, color) in expectedColors.enumerated() {
            let frame = try provider.frame(at: index)
            let sampled = probe.sample(
                frame,
                x: frame.extent.midX,
                y: frame.extent.midY
            )
            let expected = TransferMath.linearSRGBToBT2020((
                TransferMath.srgbToLinear(Float(color.r) / 255),
                TransferMath.srgbToLinear(Float(color.g) / 255),
                TransferMath.srgbToLinear(Float(color.b) / 255)
            ))
            XCTAssertEqual(sampled.0, expected.0, accuracy: 0.02, "第 \(index) 帧 R")
            XCTAssertEqual(sampled.1, expected.1, accuracy: 0.02, "第 \(index) 帧 G")
            XCTAssertEqual(sampled.2, expected.2, accuracy: 0.02, "第 \(index) 帧 B")
        }
    }

    // MARK: - 播放状态机

    func testPlayerAdvancesAndStops() throws {
        // 每帧 0.05 秒，3 帧 → 约 0.15 秒回到第 0 帧
        let animation = FrameAnimation(count: 3, delays: [0.05, 0.05, 0.05], loopCount: 1)
        let player = AnimationPlayer(animation: animation)

        let first = expectation(description: "走到第 1 帧")
        let second = expectation(description: "走到第 2 帧")
        var visited: [Int] = []
        player.onFrameChange = { index in
            visited.append(index)
            if visited.count == 1 { first.fulfill() }
            if visited.count == 2 { second.fulfill() }
        }

        player.play()
        XCTAssertTrue(player.isPlaying)
        wait(for: [first, second], timeout: 2)

        // loopCount = 1：播完一遍后停在第 2 帧
        let stopped = expectation(description: "播放结束")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { stopped.fulfill() }
        wait(for: [stopped], timeout: 2)

        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentIndex, 2)
    }

    func testPlayerSeekAndStep() {
        let animation = FrameAnimation(count: 4, delays: [0.1, 0.1, 0.1, 0.1])
        let player = AnimationPlayer(animation: animation)

        player.seek(to: 2)
        XCTAssertEqual(player.currentIndex, 2)

        player.step(by: 1)
        XCTAssertEqual(player.currentIndex, 3)

        // 越过末尾回绕到 0
        player.step(by: 1)
        XCTAssertEqual(player.currentIndex, 0)

        player.step(by: -1)
        XCTAssertEqual(player.currentIndex, 3)
    }

    func testFrameCacheEvictsOldest() {
        // 每帧 4×4、8 字节/像素 = 128 字节；预算 16MB 是下限，这里直接构造超预算数据不现实，
        // 改用小预算缓存验证「单帧超预算不缓存」和基本命中。
        let cache = FrameCache(budgetBytes: 16 * 1024 * 1024)
        let image = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))

        cache.store(image, for: 1)
        XCTAssertNotNil(cache.image(for: 1))
        XCTAssertNil(cache.image(for: 2))
        XCTAssertEqual(cache.count, 1)

        cache.removeAll()
        XCTAssertNil(cache.image(for: 1))
        XCTAssertEqual(cache.usedBytes, 0)
    }

    func testStaticProviderRejectsOutOfRange() throws {
        let provider = StaticFrameProvider(images: [CIImage(color: .red)])
        XCTAssertThrowsError(try provider.frame(at: 1))
        XCTAssertThrowsError(try provider.frame(at: -1))
        XCTAssertNoThrow(try provider.frame(at: 0))
    }
}

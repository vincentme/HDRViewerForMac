import XCTest
import ImageIO

/// 侧边栏信息面板的键值组织。
final class MetadataSummaryTests: XCTestCase {
    private func rows(_ sections: [MetadataSection], at index: Int) -> [String: String] {
        Dictionary(uniqueKeysWithValues: sections[index].rows.map { ($0.label, $0.value) })
    }

    private func metadata(
        width: Int = 4000,
        height: Int = 3000,
        bitDepth: Int = 10,
        hasAlpha: Bool = false,
        frameCount: Int = 1,
        frameDelays: [Double] = [],
        proxyFactor: Int = 1,
        colorSpaceName: String = "kCGColorSpaceExtendedLinearSRGB",
        contentHeadroom: Float = 1,
        orientation: CGImagePropertyOrientation = .up
    ) -> ImageMetadata {
        ImageMetadata(
            width: width,
            height: height,
            bitDepth: bitDepth,
            hasAlpha: hasAlpha,
            frameCount: frameCount,
            frameDelays: frameDelays,
            loopCount: 0,
            proxyFactor: proxyFactor,
            colorSpaceName: colorSpaceName,
            contentHeadroom: contentHeadroom,
            orientation: orientation
        )
    }

    func testCoreFields() {
        let sections = MetadataSummary.sections(fileName: "sub/a.png", metadata: metadata())

        XCTAssertEqual(sections.map(\.title), ["图像", "文件"])
        XCTAssertEqual(sections[1].rows, [MetadataRow(label: "名称", value: "sub/a.png")])

        let imageRows = rows(sections, at: 0)
        XCTAssertEqual(imageRows["尺寸"], "4000 × 3000")
        XCTAssertEqual(imageRows["位深"], "10-bit")
        XCTAssertEqual(imageRows["帧"], "1 帧")
        XCTAssertEqual(imageRows["色彩空间"], "kCGColorSpaceExtendedLinearSRGB")
        XCTAssertEqual(imageRows["headroom"], "1.00×")
        XCTAssertNil(imageRows["方向"], "正向不需要单独显示")
        XCTAssertNil(imageRows["代理"], "全尺寸不显示代理")
    }

    func testAnimationOrientationAndProxy() {
        let sections = MetadataSummary.sections(
            fileName: "big.jxl",
            metadata: metadata(
                width: 10000,
                height: 5000,
                frameCount: 12,
                frameDelays: Array(repeating: 0.1, count: 12),
                proxyFactor: 2,
                contentHeadroom: 4.24,
                orientation: .right
            )
        )

        let imageRows = rows(sections, at: 0)
        XCTAssertEqual(imageRows["帧"], "12 帧 · 10.0 fps")
        XCTAssertEqual(imageRows["方向"], "→")
        XCTAssertEqual(imageRows["代理"], "1/2（5000 × 2500）")
        XCTAssertEqual(imageRows["headroom"], "4.24×")
    }

    func testCaptureSection() {
        var base = metadata()
        base.exif = ExifSummary(
            camera: "Canon EOS R5",
            lens: "RF50mm F1.2 L USM",
            aperture: "f/1.2",
            shutter: "1/250 s",
            iso: "800",
            focalLength: "50 mm",
            capturedAt: "2026-11-29 20:14:05"
        )
        let sections = MetadataSummary.sections(fileName: "a.jpg", metadata: base)

        XCTAssertEqual(sections.map(\.title), ["图像", "拍摄", "文件"])
        XCTAssertEqual(rows(sections, at: 1), [
            "机身": "Canon EOS R5",
            "镜头": "RF50mm F1.2 L USM",
            "焦段": "50 mm",
            "光圈": "f/1.2",
            "快门": "1/250 s",
            "ISO": "800",
            "拍摄时间": "2026-11-29 20:14:05"
        ])
    }

    func testNoCaptureSectionWithoutExif() {
        let sections = MetadataSummary.sections(fileName: "a.png", metadata: metadata())
        XCTAssertEqual(sections.map(\.title), ["图像", "文件"])
    }

    func testFileSectionDetails() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("photo.heic")
        try Data(repeating: 0, count: 2048).write(to: url)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sections = MetadataSummary.sections(
            fileName: "sub/photo.heic",
            metadata: metadata(),
            fileURL: url
        )
        let fileRows = rows(sections, at: sections.count - 1)

        XCTAssertEqual(fileRows["名称"], "photo.heic")
        XCTAssertEqual(fileRows["目录"], directory.lastPathComponent)
        XCTAssertNotNil(fileRows["大小"])
        XCTAssertNotNil(fileRows["修改时间"])
        XCTAssertEqual(fileRows["格式"], "HEIC")
    }

    func testMissingMetadataProducesNoSections() {
        XCTAssertTrue(MetadataSummary.sections(fileName: "a.png", metadata: nil).isEmpty)
    }
}

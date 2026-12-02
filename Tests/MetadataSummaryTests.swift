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

        XCTAssertEqual(sections.map(\.title), [L10n.t("图像", "Image"), L10n.t("文件", "File")])
        XCTAssertEqual(sections[1].rows, [MetadataRow(label: L10n.t("名称", "Name"), value: "sub/a.png")])

        let imageRows = rows(sections, at: 0)
        XCTAssertEqual(imageRows[L10n.t("尺寸", "Dimensions")], "4000 × 3000")
        XCTAssertEqual(imageRows[L10n.t("位深", "Bit depth")], "10-bit")
        XCTAssertEqual(imageRows[L10n.t("帧", "Frames")], L10n.t("1 帧", "1 frame"))
        XCTAssertEqual(imageRows[L10n.t("色彩空间", "Color space")], "kCGColorSpaceExtendedLinearSRGB")
        XCTAssertNil(imageRows[L10n.t("headroom", "Headroom")], "headroom 由顶部仪表展示，不重复列行")
        XCTAssertNil(imageRows[L10n.t("方向", "Orientation")], "正向不需要单独显示")
        XCTAssertNil(imageRows[L10n.t("代理", "Proxy")], "全尺寸不显示代理")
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
        XCTAssertEqual(imageRows[L10n.t("帧", "Frames")], L10n.frameSummary(count: 12, fps: 10))
        XCTAssertEqual(imageRows[L10n.t("方向", "Orientation")], "→")
        XCTAssertEqual(imageRows[L10n.t("代理", "Proxy")], L10n.proxy(width: 5000, height: 2500, factor: 2))
        XCTAssertNil(imageRows[L10n.t("headroom", "Headroom")])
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

        XCTAssertEqual(sections.map(\.title), [L10n.t("图像", "Image"), L10n.t("拍摄", "Capture"), L10n.t("文件", "File")])
        XCTAssertEqual(rows(sections, at: 1), [
            L10n.t("机身", "Camera"): "Canon EOS R5",
            L10n.t("镜头", "Lens"): "RF50mm F1.2 L USM",
            L10n.t("焦段", "Focal length"): "50 mm",
            L10n.t("光圈", "Aperture"): "f/1.2",
            L10n.t("快门", "Shutter"): "1/250 s",
            "ISO": "800",
            L10n.t("拍摄时间", "Captured"): "2026-11-29 20:14:05"
        ])
    }

    func testNoCaptureSectionWithoutExif() {
        let sections = MetadataSummary.sections(fileName: "a.png", metadata: metadata())
        XCTAssertEqual(sections.map(\.title), [L10n.t("图像", "Image"), L10n.t("文件", "File")])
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

        XCTAssertEqual(fileRows[L10n.t("名称", "Name")], "photo.heic")
        XCTAssertEqual(fileRows[L10n.t("所在目录", "Folder")], directory.lastPathComponent)
        XCTAssertNotNil(fileRows[L10n.t("大小", "Size")])
        XCTAssertNotNil(fileRows[L10n.t("修改时间", "Modified")])
        XCTAssertEqual(fileRows[L10n.t("格式", "Format")], "HEIC")
    }

    func testMissingMetadataProducesNoSections() {
        XCTAssertTrue(MetadataSummary.sections(fileName: "a.png", metadata: nil).isEmpty)
    }
}

import XCTest
import CoreGraphics
import UniformTypeIdentifiers

final class ImageLoaderTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try TestAssetFactory.makeWorkingDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @MainActor
    func testColdDecodeThenCacheHit() async throws {
        let url = directory.appendingPathComponent("loader.png")
        let pixels = TestAssetFactory.bandedPixels(
            colors: [.red, .white],
            width: TestAssetFactory.smallWidth,
            height: TestAssetFactory.smallHeight
        )
        let image = try XCTUnwrap(TestAssetFactory.makeCGImage(
            pixels: pixels,
            width: TestAssetFactory.smallWidth,
            height: TestAssetFactory.smallHeight,
            colorSpace: TestColorSpaces.srgb
        ))
        XCTAssertTrue(TestAssetFactory.write(cgImage: image, to: url, type: .png))

        let item = ImageItem(
            url: url,
            displayPath: "loader.png",
            modificationDate: nil,
            fileID: nil
        )
        let loader = ImageLoader()
        let decoded = expectation(description: "decoded")

        loader.load(item: item) { result in
            switch result {
            case .success(let loaded):
                XCTAssertEqual(loaded.metadata.width, TestAssetFactory.smallWidth)
            case .failure(let error):
                XCTFail("解码失败：\(error)")
            }
            decoded.fulfill()
        }
        await fulfillment(of: [decoded], timeout: 5)

        XCTAssertNotNil(loader.takeImmediate(item: item), "解码结果应进入内存缓存")
    }
}

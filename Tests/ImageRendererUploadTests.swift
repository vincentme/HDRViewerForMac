import XCTest
import Metal
import CoreImage

final class ImageRendererUploadTests: XCTestCase {
    @MainActor
    func testAsyncUploadSignalsTextureReady() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("没有可用的 Metal 设备")
        }
        let renderer = try XCTUnwrap(ImageRenderer(device: device))
        let image = CIImage(color: .red).cropped(
            to: CGRect(x: 0, y: 0, width: 64, height: 64)
        )
        let metadata = ImageMetadata(
            width: 64,
            height: 64,
            bitDepth: 8,
            hasAlpha: true,
            frameCount: 1,
            colorSpaceName: "sRGB",
            contentHeadroom: 1.0,
            orientation: .up
        )
        let ready = expectation(description: "texture ready")
        renderer.onTextureReady = { ready.fulfill() }

        renderer.setImage(image, metadata: metadata)
        await fulfillment(of: [ready], timeout: 5)
    }
}

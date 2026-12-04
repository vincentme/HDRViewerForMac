import XCTest
import CoreImage
import ImageIO
import UniformTypeIdentifiers

final class ImageExportRotationTests: XCTestCase {
    func testExportSwapsDimensionsForQuarterTurn() throws {
        let red = UInt8(255), zero = UInt8(0), alpha = UInt8(255)
        let pixels: [UInt8] = [
            red, zero, zero, alpha,
            zero, zero, red, alpha
        ]
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try XCTUnwrap(CGImage(
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: 8,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HDRViewerExportRotation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("rotated.png")

        let expectation = expectation(description: "export")
        ImageExportService.shared.export(
            image: CIImage(cgImage: image),
            orientation: .up,
            rotationQuarterTurns: 1,
            gainMap: nil,
            strength: 0,
            adjustments: .identity,
            format: .sdrPNG,
            to: url
        ) { result in
            if case .failure(let error) = result {
                XCTFail("export failed: \(error)")
            }
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5)

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let exported = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(exported.width, 1)
        XCTAssertEqual(exported.height, 2)

        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 8)
        defer { buffer.deallocate() }
        buffer.initialize(repeating: 0, count: 8)
        let context = try XCTUnwrap(CGContext(
            data: buffer,
            width: 1,
            height: 2,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(exported, in: CGRect(x: 0, y: 0, width: 1, height: 2))

        // CGContext 行 0 在底部。顺时针旋转后红色在上、蓝色在下。
        let bottom = (r: buffer[0], g: buffer[1], b: buffer[2])
        let top = (r: buffer[4], g: buffer[5], b: buffer[6])
        XCTAssertGreaterThan(
            top.r,
            top.b,
            "top must be red, got r=\(top.r) g=\(top.g) b=\(top.b)"
        )
        XCTAssertGreaterThan(
            bottom.b,
            bottom.r,
            "bottom must be blue, got r=\(bottom.r) g=\(bottom.g) b=\(bottom.b)"
        )
    }
}

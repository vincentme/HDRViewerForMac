import XCTest
import CoreImage
import CoreGraphics
import ImageIO

final class GainMapMetadataTests: XCTestCase {
    func testParseHeadroomFields() throws {
        let metadata = CGImageMetadataCreateMutable()
        let namespace = "http://ns.apple.com/HDRToneMap/1.0/" as CFString
        XCTAssertTrue(CGImageMetadataRegisterNamespaceForPrefix(metadata, namespace, "HDRToneMap" as CFString, nil))
        XCTAssertTrue(CGImageMetadataSetValueWithPath(
            metadata, nil, "HDRToneMap:BaseHeadroom" as CFString, "0.0" as CFString
        ))
        XCTAssertTrue(CGImageMetadataSetValueWithPath(
            metadata, nil, "HDRToneMap:AlternateHeadroom" as CFString, "2.77" as CFString
        ))

        let parsed = try XCTUnwrap(GainMapMetadata.parse(metadata))
        XCTAssertEqual(parsed.baseHeadroom, 0, accuracy: 1e-5)
        XCTAssertEqual(parsed.alternateHeadroom, 2.77, accuracy: 1e-5)
        // 没有 ChannelMetadata 时回退到 headroom、gamma 1、offset 0
        XCTAssertEqual(parsed.gainMapMin, 0, accuracy: 1e-5)
        XCTAssertEqual(parsed.gainMapMax, 2.77, accuracy: 1e-5)
        XCTAssertEqual(parsed.gamma, 1, accuracy: 1e-5)
        XCTAssertEqual(parsed.baseOffset, 0, accuracy: 1e-5)
        XCTAssertEqual(parsed.alternateOffset, 0, accuracy: 1e-5)
    }

    func testParseRejectsMissingHeadroom() {
        let metadata = CGImageMetadataCreateMutable()
        XCTAssertNil(GainMapMetadata.parse(metadata))
    }
}

final class GainMapMathTests: XCTestCase {
    private let metadata = GainMapMetadata(
        baseHeadroom: 0,
        alternateHeadroom: 2,
        gainMapMin: -1,
        gainMapMax: 2,
        gamma: 1,
        baseOffset: 0,
        alternateOffset: 0
    )

    func testRecoveryEndpoints() {
        XCTAssertEqual(GainMapFusion.recovery(gain: 0, metadata: metadata), 0.5, accuracy: 1e-5)
        XCTAssertEqual(GainMapFusion.recovery(gain: 1, metadata: metadata), 4, accuracy: 1e-5)
    }

    func testRecoveryIsLogLinear() {
        XCTAssertEqual(GainMapFusion.recovery(gain: 0.5, metadata: metadata), 1.4142135, accuracy: 1e-4)
    }

    func testGammaShapesGain() {
        var gammaTwo = metadata
        gammaTwo.gamma = 2
        // gain 0.25 -> 0.25^(1/2) = 0.5 -> 2^0.5
        XCTAssertEqual(GainMapFusion.recovery(gain: 0.25, metadata: gammaTwo), 1.4142135, accuracy: 1e-4)
    }

    func testOffsetsAndClamp() {
        var offsetMetadata = metadata
        offsetMetadata.gainMapMin = 1
        offsetMetadata.gainMapMax = 1
        offsetMetadata.baseOffset = 0.1
        offsetMetadata.alternateOffset = 0.05
        XCTAssertEqual(GainMapFusion.fusedValue(base: 1.0, gain: 1, metadata: offsetMetadata), 2.15, accuracy: 1e-5)

        offsetMetadata.baseOffset = 0
        offsetMetadata.alternateOffset = 0.5
        XCTAssertEqual(GainMapFusion.fusedValue(base: 0.1, gain: 1, metadata: offsetMetadata), 0, accuracy: 1e-6)
    }

    func testHeadroomConversion() {
        XCTAssertEqual(metadata.baseHeadroomLinear, 1, accuracy: 1e-5)
        XCTAssertEqual(metadata.alternateHeadroomLinear, 4, accuracy: 1e-5)
    }
}

final class GainMapFusionImageTests: XCTestCase {
    private let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    func testFusedPixelsMatchGoldenValues() throws {
        let metadata = GainMapMetadata(
            baseHeadroom: 0,
            alternateHeadroom: 2,
            gainMapMin: -1,
            gainMapMax: 2,
            gamma: 1,
            baseOffset: 0,
            alternateOffset: 0
        )

        let base = try makeImage(values: [
            0.5, 0.5, 0.5, 1,
            0.5, 0.5, 0.5, 1
        ], width: 2, height: 1)
        let gain = try makeImage(values: [
            0, 0, 0, 1,
            1, 1, 1, 1
        ], width: 2, height: 1)

        let fused = try XCTUnwrap(GainMapFusion.apply(base: base, gainMap: gain, metadata: metadata))
        let pixels = render(fused, width: 2, height: 1)

        XCTAssertEqual(pixels[0], 0.25, accuracy: 1e-3)
        XCTAssertEqual(pixels[1], 0.25, accuracy: 1e-3)
        XCTAssertEqual(pixels[4], 2.0, accuracy: 1e-3)
        XCTAssertEqual(pixels[5], 2.0, accuracy: 1e-3)
    }

    func testGainMapIsScaledToBaseExtent() throws {
        let metadata = GainMapMetadata(
            baseHeadroom: 0,
            alternateHeadroom: 2,
            gainMapMin: -1,
            gainMapMax: 2,
            gamma: 1,
            baseOffset: 0,
            alternateOffset: 0
        )

        // 2×2 基础图，1×1 增益图为 0（0.5×）
        let base = try makeImage(values: [
            0.5, 0.5, 0.5, 1,
            0.5, 0.5, 0.5, 1,
            0.5, 0.5, 0.5, 1,
            0.5, 0.5, 0.5, 1
        ], width: 2, height: 2)
        let gain = try makeImage(values: [0, 0, 0, 1], width: 1, height: 1)

        let fused = try XCTUnwrap(GainMapFusion.apply(base: base, gainMap: gain, metadata: metadata))
        let pixels = render(fused, width: 2, height: 2)

        for index in stride(from: 0, to: pixels.count, by: 4) {
            XCTAssertEqual(pixels[index], 0.25, accuracy: 1e-3)
        }
    }

    private func makeImage(values: [Float], width: Int, height: Int) throws -> CIImage {
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        return try XCTUnwrap(CIImage(
            bitmapData: data,
            bytesPerRow: width * 4 * MemoryLayout<Float>.size,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: colorSpace
        ))
    }

    private func render(_ image: CIImage, width: Int, height: Int) -> [Float] {
        let context = CIContext(options: [
            .workingColorSpace: colorSpace,
            .outputColorSpace: colorSpace
        ])
        var buffer = [Float](repeating: 0, count: width * height * 4)
        context.render(
            image,
            toBitmap: &buffer,
            rowBytes: width * 4 * MemoryLayout<Float>.size,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBAf,
            colorSpace: colorSpace
        )
        return buffer
    }
}

import XCTest
import CoreImage
import ImageIO

final class ImageExportServiceTests: XCTestCase {
    func testHDRPNGAndSDRJPEGExport() {
        let image = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HDRViewerExport-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let hdrURL = directory.appendingPathComponent("test-hdr.png")
        let gainHDRURL = directory.appendingPathComponent("test-hdr-gain.png")
        let sdrURL = directory.appendingPathComponent("test-sdr.jpg")
        let hdrDone = expectation(description: "HDR export")
        let gainHDRDone = expectation(description: "HDR gain map export")
        let sdrDone = expectation(description: "SDR export")

        ImageExportService.shared.export(
            image: image,
            orientation: .up,
            gainMap: nil,
            strength: 0,
            adjustments: .identity,
            format: .hdrPNG,
            to: hdrURL
        ) { result in
            if case .failure(let error) = result { XCTFail("HDR export failed: \(error)") }
            hdrDone.fulfill()
        }

        let gainValues = [UInt16](
            repeating: Float16(0.5).bitPattern,
            count: 32 * 32
        )
        let gainMap = SDRToHDRGainMap(
            width: 32,
            height: 32,
            data: gainValues.withUnsafeBufferPointer { Data(buffer: $0) },
            qmax: SDRToHDRInference.qmax
        )
        ImageExportService.shared.export(
            image: image,
            orientation: .up,
            gainMap: gainMap,
            strength: 0.5,
            adjustments: ImageAdjustments(
                exposure: 1,
                contrast: 0.2,
                highlights: -0.1,
                shadows: 0.2,
                whites: 0.1,
                blacks: -0.1
            ),
            format: .hdrPNG,
            to: gainHDRURL
        ) { result in
            if case .failure(let error) = result { XCTFail("HDR gain export failed: \(error)") }
            gainHDRDone.fulfill()
        }
        ImageExportService.shared.export(
            image: image,
            orientation: .up,
            gainMap: nil,
            strength: 0,
            adjustments: .identity,
            format: .sdrJPEG,
            to: sdrURL
        ) { result in
            if case .failure(let error) = result { XCTFail("SDR export failed: \(error)") }
            sdrDone.fulfill()
        }

        wait(for: [hdrDone, gainHDRDone, sdrDone], timeout: 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: hdrURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: gainHDRURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sdrURL.path))

        guard let source = CGImageSourceCreateWithURL(hdrURL as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let depth = properties[kCGImagePropertyDepth] as? Int
        else {
            return XCTFail("Could not read exported HDR PNG")
        }
        XCTAssertGreaterThanOrEqual(depth, 16, "HDR PNG 应为 16-bit")
        guard let exported = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return XCTFail("Could not decode exported HDR PNG")
        }
        XCTAssertGreaterThan(exported.contentHeadroom, 1, "HDR PNG 应保留 HDR headroom")
    }
}

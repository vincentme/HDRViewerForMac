import XCTest
import ImageIO

final class ExifSummaryTests: XCTestCase {
    private func properties(
        tiff: [CFString: Any]? = nil,
        exif: [CFString: Any]? = nil,
        aux: [CFString: Any]? = nil
    ) -> [CFString: Any] {
        var result: [CFString: Any] = [:]
        if let tiff { result[kCGImagePropertyTIFFDictionary] = tiff }
        if let exif { result[kCGImagePropertyExifDictionary] = exif }
        if let aux { result[kCGImagePropertyExifAuxDictionary] = aux }
        return result
    }

    func testFullCameraMetadata() {
        let result = ExifSummary.parse(properties(
            tiff: [
                kCGImagePropertyTIFFMake: "Canon",
                kCGImagePropertyTIFFModel: "EOS R5"
            ],
            exif: [
                kCGImagePropertyExifLensModel: "RF50mm F1.2 L USM",
                kCGImagePropertyExifFNumber: 1.2,
                kCGImagePropertyExifExposureTime: 0.004,
                kCGImagePropertyExifISOSpeedRatings: [800],
                kCGImagePropertyExifFocalLength: 50,
                kCGImagePropertyExifFocalLenIn35mmFilm: 50,
                kCGImagePropertyExifDateTimeOriginal: "2026:11:29 20:14:05"
            ]
        ))

        XCTAssertEqual(result?.camera, "Canon EOS R5")
        XCTAssertEqual(result?.lens, "RF50mm F1.2 L USM")
        XCTAssertEqual(result?.aperture, "f/1.2")
        XCTAssertEqual(result?.shutter, "1/250 s")
        XCTAssertEqual(result?.iso, "800")
        XCTAssertEqual(result?.focalLength, "50 mm")
        XCTAssertEqual(result?.capturedAt, "2026-11-29 20:14:05")
    }

    func testLongExposureAnd35mmEquivalent() {
        let result = ExifSummary.parse(properties(
            exif: [
                kCGImagePropertyExifExposureTime: 2.5,
                kCGImagePropertyExifFocalLength: 12,
                kCGImagePropertyExifFocalLenIn35mmFilm: 24
            ]
        ))

        XCTAssertEqual(result?.shutter, "2.5 s")
        XCTAssertEqual(result?.focalLength, "12 mm" + L10n.equivalentFocal("24"))
        XCTAssertNil(result?.camera)
    }

    func testLensFallbackAndModelAlreadyContainsMake() {
        let withAux = ExifSummary.parse(properties(
            tiff: [kCGImagePropertyTIFFModel: "Canon EOS R6"],
            exif: [kCGImagePropertyExifLensMake: "Canon"],
            aux: [kCGImagePropertyExifAuxLensID: "RF 24-70 IS"]
        ))
        XCTAssertEqual(withAux?.camera, "Canon EOS R6")
        XCTAssertEqual(withAux?.lens, "RF 24-70 IS")

        let withModel = ExifSummary.parse(properties(
            tiff: [kCGImagePropertyTIFFModel: "ILCE-7RM5"]
        ))
        XCTAssertEqual(withModel?.camera, "ILCE-7RM5")
    }

    func testTIFFDateTimeFallback() {
        let result = ExifSummary.parse(properties(
            tiff: [kCGImagePropertyTIFFDateTime: "2025:01:02 03:04:05"]
        ))
        XCTAssertEqual(result?.capturedAt, "2025-01-02 03:04:05")
        XCTAssertEqual(result?.iso, nil)
    }

    func testEmptyAndInvalidProperties() {
        XCTAssertNil(ExifSummary.parse(nil))
        XCTAssertNil(ExifSummary.parse(properties()))
        XCTAssertNil(ExifSummary.parse(properties(exif: [
            kCGImagePropertyExifFNumber: 0,
            kCGImagePropertyExifExposureTime: -1,
            kCGImagePropertyExifISOSpeedRatings: [] as [Any],
            kCGImagePropertyExifDateTimeOriginal: "bad"
        ])))
        XCTAssertTrue(ExifSummary(camera: nil, lens: nil, aperture: nil, shutter: nil).isEmpty)
    }
}

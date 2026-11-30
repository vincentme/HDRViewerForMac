import XCTest

/// Baseline smoke test: every tracked fixture must still decode through the
/// current `DecodePipeline` without throwing. Detailed format/HDR assertions can
/// be added on top of this as the baseline grows.
final class BaselineFixturesTests: XCTestCase {
    func testAllBaselineFixturesDecode() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Tests/Fixtures/Baseline", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil
        )
        .filter { !$0.hasDirectoryPath && FormatRegistry.isSupported(url: $0) }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }

        XCTAssertGreaterThanOrEqual(files.count, 20, "Baseline fixtures are missing")
        for url in files {
            do {
                let loaded = try DecodePipeline.decode(url: url)
                let metadata = loaded.metadata
                XCTAssertGreaterThan(metadata.width, 0, url.lastPathComponent)
                XCTAssertGreaterThan(metadata.height, 0, url.lastPathComponent)
                XCTAssertGreaterThanOrEqual(metadata.frameCount, 1, url.lastPathComponent)
            } catch {
                XCTFail("\(url.lastPathComponent): \(error)")
            }
        }
    }
}

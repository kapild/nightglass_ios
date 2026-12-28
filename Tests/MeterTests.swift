import XCTest

@testable import NightCore

final class MeterTests: XCTestCase {
    func testFullLocalFileWhenProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["METER_FILE"] else {
            throw XCTSkip("Optional local monitor data")
        }
        let result = try FileImport().read(URL(fileURLWithPath: path))
        let rows = result.rows
        XCTAssertTrue(result.warnings.isEmpty)
        XCTAssertFalse(rows.isEmpty)
        XCTAssertTrue(rows.contains { $0.kind == .temperature })
        XCTAssertTrue(rows.contains { $0.kind == .co2 })
        XCTAssertTrue(rows.allSatisfy { $0.source == "Meter Pro" && $0.value?.isFinite == true })
        XCTAssertTrue(zip(rows, rows.dropFirst()).allSatisfy { $0.start <= $1.start })
    }
}

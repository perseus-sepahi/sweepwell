import XCTest
@testable import SweepwellKit

final class FormatTests: XCTestCase {
    /// 18 GB of RAM is 18 × 1024³ bytes. In the decimal units Finder uses for files that would
    /// read "19.33 GB", more RAM than the Mac has.
    func testMemoryUsesBinaryUnits() {
        let eighteenGB: Int64 = 18 << 30
        XCTAssertEqual(eighteenGB, 19_327_352_832)
        XCTAssertTrue(Format.memory(eighteenGB).hasPrefix("18 GB"), Format.memory(eighteenGB))
        XCTAssertTrue(Format.bytes(eighteenGB).hasPrefix("19.33 GB"), Format.bytes(eighteenGB))
    }

    func testZeroStaysNumeric() {
        XCTAssertEqual(Format.bytes(0), "0 bytes")
        XCTAssertEqual(Format.memory(0), "0 bytes")
    }
}

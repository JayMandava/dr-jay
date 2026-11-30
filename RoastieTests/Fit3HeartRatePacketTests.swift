import XCTest
@testable import Roastie

final class Fit3HeartRatePacketTests: XCTestCase {
    func testDecodesEightAndSixteenBitMeasurements() {
        XCTAssertEqual(Fit3HeartRatePacket.beatsPerMinute(from: Data([0x06, 0x54])), 84)
        XCTAssertEqual(Fit3HeartRatePacket.beatsPerMinute(from: Data([0x01, 0x01, 0x01])), 257)
    }

    func testRejectsNoContactZeroAndTruncatedMeasurements() {
        for packet: [UInt8] in [[], [0], [4, 84], [0, 0], [1, 84], [8, 84, 0], [16, 84], [16, 84, 0, 0, 0]] {
            XCTAssertNil(Fit3HeartRatePacket.beatsPerMinute(from: Data(packet)))
        }
    }

    func testAcceptsMeasurementsWithOptionalFields() {
        XCTAssertEqual(Fit3HeartRatePacket.beatsPerMinute(from: Data([0x18, 84, 9, 0, 0, 4, 0, 4])), 84)
    }

    func testDoesNotOfferUnrelatedBluetoothDevices() {
        XCTAssertTrue(Fit3HeartRatePacket.isFit3Name("Galaxy Fit3 (ABCD)"))
        XCTAssertTrue(Fit3HeartRatePacket.isFit3Name(" Galaxy Fit3 "))
        XCTAssertFalse(Fit3HeartRatePacket.isFit3Name("Galaxy Fit2"))
        XCTAssertFalse(Fit3HeartRatePacket.isFit3Name("Galaxy Fit30"))
        XCTAssertFalse(Fit3HeartRatePacket.isFit3Name("Heart Rate Monitor"))
    }
}

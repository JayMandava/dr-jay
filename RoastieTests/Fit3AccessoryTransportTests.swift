import XCTest
@testable import Roastie

final class Fit3AccessoryTransportTests: XCTestCase {
    func testCapabilityReplyOnlyChangesOpcode() throws {
        var request = Data(repeating: 0, count: 105)
        request[0] = 104
        request[1] = 0x14
        request[44] = 1
        request[45] = 244
        let capability = try XCTUnwrap(Fit3AccessoryTransport.Capability(request: request))
        XCTAssertEqual(capability.maximumFrameSize, 500)
        request[1] = 0x15
        XCTAssertEqual(capability.response, request)
        XCTAssertNil(Fit3AccessoryTransport.Capability(request: request))
        XCTAssertNil(Fit3AccessoryTransport.Capability(request: request.dropLast()))
    }

    func testDecodesPublishedVectorAndRejectsCorruption() {
        // The public Galaxy Fit3 protocol reference documents this MTU-500 frame.
        let wire: [UInt8] = [0, 13, 0xC5, 0xC1, 0, 0x40, 1, 1, 1, 4, 2, 0, 0, 0, 5, 0, 14, 0x60, 0xEA]
        var transport = Fit3AccessoryTransport(maximumFrameSize: 500)
        XCTAssertEqual(transport.receive(Data(wire)), .init(service: 1, payload: Data(wire[8..<17])))
        for index in wire.indices {
            var corrupt = wire
            corrupt[index] ^= 1
            XCTAssertNil(transport.receive(Data(corrupt)))
        }
    }

    func testRequiresOrderedFragmentsAndDoesNotLeakAPartialMessage() {
        var transport = Fit3AccessoryTransport(maximumFrameSize: 200)
        let first = frame([2, 0x40, 10, 10, 0x82])
        let middle = frame([4, 0x41, 0x01, 0xE0])
        let last = frame([6, 0x42, 0xAA])
        XCTAssertNil(transport.receive(first))
        XCTAssertNil(transport.receive(last))
        XCTAssertNil(transport.receive(middle))
        XCTAssertNil(transport.receive(first))
        XCTAssertNil(transport.receive(middle))
        XCTAssertEqual(transport.receive(last), .init(service: 10, payload: Data([0x82, 1, 0xE0, 0xAA])))
        XCTAssertNil(transport.receive(last))
    }

    private func frame(_ body: [UInt8]) -> Data {
        let checksum = Fit3AccessoryTransport.checksum(body)
        return Data([UInt8(body.count), UInt8(body.count)] + body + [
            UInt8(checksum >> 8), UInt8(truncatingIfNeeded: checksum),
        ])
    }
}

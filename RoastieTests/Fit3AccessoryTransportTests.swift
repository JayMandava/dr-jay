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

    func testEncodesPublishedFrameAndRejectsOversizedMessages() {
        let payload = Data([1, 4, 2, 0, 0, 0, 5, 0, 14])
        let known = Data([0, 13, 0xC5, 0xC1, 0, 0x40, 1, 1, 1, 4, 2, 0, 0, 0, 5, 0, 14, 0x60, 0xEA])
        let transport = Fit3AccessoryTransport(maximumFrameSize: 500)
        XCTAssertEqual(transport.singleFrame(.init(service: 1, payload: payload)), known)
        XCTAssertNil(transport.singleFrame(.init(service: 10, payload: Data(repeating: 0, count: 491))))
    }

    func testBuildsHistoryReadAndMatchesOnlyItsResponse() throws {
        let at = Date(timeIntervalSince1970: 631_152_000 + 0x1234_5678)
        let request = try XCTUnwrap(Fit3HistoryRequest.read(sequence: 0xA1B2, through: at))
        XCTAssertEqual(request, Data([
            3, 0xE0, 0xB2, 0xA1, 5, 25, 1, 0, 2, 0, 0, 3, 4, 51,
            4, 0, 0, 0, 0, 5, 0, 0, 0, 0, 6, 0x78, 0x56, 0x34, 0x12, 7, 1,
        ]))
        let answer = Data([0x43, 0xE0, 0xB2, 0xA1, 4, 2, 1, 1])
        XCTAssertTrue(Fit3HistoryRequest.accepted(answer, sequence: 0xA1B2))
        XCTAssertFalse(Fit3HistoryRequest.accepted(answer, sequence: 0xA1B3))
        XCTAssertFalse(Fit3HistoryRequest.accepted(answer.dropLast(), sequence: 0xA1B2))
        XCTAssertNil(Fit3HistoryRequest.read(sequence: 0, through: at))
    }

    func testAssemblesHealthTransferOnlyAfterItsLastChunk() {
        var transfer = Fit3HistoryChunks()
        let first = Data([0x3F, 0, 0, 0, 0, 0, 0x82])
        let middle = Data([0x3F, 1, 1, 0, 0, 0, 0x07])
        let last = Data([0x3F, 2, 2, 0, 0, 0, 0xAA])
        XCTAssertNil(transfer.receive(last))
        XCTAssertNil(transfer.receive(first))
        XCTAssertNil(transfer.receive(last))
        XCTAssertNil(transfer.receive(middle))
        XCTAssertNil(transfer.receive(first))
        XCTAssertNil(transfer.receive(middle))
        XCTAssertEqual(transfer.receive(last), Data([0x82, 0x07, 0xAA]))
        XCTAssertNil(transfer.receive(last))
    }

    func testSeparatesCapabilityRequestsFromHistoryAndTruncatedMessages() {
        typealias Event = Fit3HistoryRequest.CapabilityEvent
        let framework = Data([0xA2, 2, 0xE0, 0, 1, 0xE1, 2, 0])
        XCTAssertEqual(Event(payload: framework), .frameworkRequested)
        XCTAssertNil(Event(payload: framework.dropLast()))
        XCTAssertNil(Event(payload: Data([0xA2, 2, 0xE0, 0, 1, 0xE0, 2, 0])))
        XCTAssertEqual(Event(payload: Data([0xA0, 1, 0xE0, 1, 0])), .wearableRequested)
        XCTAssertEqual(Event(payload: Data([0x74])), .inquiryAnswered)
        XCTAssertNil(Event(payload: Data([0x43, 0xE0, 1, 0, 4, 2, 1, 1])))
    }

    func testAdvertisesOnlyRecordProtocolInWearableCapabilityReply() {
        let request = Data([0xA0, 1, 0xE0, 0x34, 0x12])
        XCTAssertEqual(Fit3HistoryRequest.wearableResponse(to: request),
                       Data([0xE0, 2, 0xE0, 0x34, 0x12, 0xA1, 4, 0x51]))
        XCTAssertNil(Fit3HistoryRequest.wearableResponse(to: request.dropLast()))
        XCTAssertNil(Fit3HistoryRequest.wearableResponse(to: Data([0x43, 0xE0, 1, 0, 4, 2, 1, 1])))
    }

    func testRecognizesDeviceInfoOnlyWithTheCompleteKnownEnvelope() throws {
        let date = Date(timeIntervalSince1970: 631_152_500)
        let read = try XCTUnwrap(Fit3HistoryRequest.read(sequence: 42, through: date))
        let envelope = Data([0x82, 2, 0xE0, 42, 0]) + read.dropFirst(4)
        XCTAssertTrue(Fit3HistoryRequest.isDeviceInfoEnvelope(envelope))
        XCTAssertNil(Fit3HealthRecords.decode(envelope, now: date))
        XCTAssertFalse(Fit3HistoryRequest.isDeviceInfoEnvelope(envelope.dropLast()))
        XCTAssertFalse(Fit3HistoryRequest.isDeviceInfoEnvelope(envelope + [0]))
        for index in [0, 1, 2, 5, 6, 7, 9, 12, 15, 20, 25, 30] {
            var malformed = envelope
            malformed[index] ^= 0x80
            XCTAssertFalse(Fit3HistoryRequest.isDeviceInfoEnvelope(malformed))
        }
    }

    func testFragmentsCapabilitySizedMessageAtActualWriteLimit() throws {
        let message = Fit3AccessoryTransport.Message(service: 10, payload: Data((0..<530).map {
            UInt8(truncatingIfNeeded: $0)
        }))
        var transport = Fit3AccessoryTransport(maximumFrameSize: 500)
        let frames = try XCTUnwrap(transport.encodedFrames(message, writeLimit: 182))
        XCTAssertEqual(frames.map(\.count), [182, 182, 182, 18])
        XCTAssertEqual(Array(frames[0][4..<8]), [2, 0, 10, 10])
        XCTAssertEqual(Array(frames[1][4..<6]), [4, 1])
        XCTAssertEqual(Array(frames[3][4..<6]), [6, 3])
        XCTAssertEqual(frames.compactMap { transport.receive($0) }, [message])
        XCTAssertNil(transport.encodedFrames(message, writeLimit: 16))
    }

    private func frame(_ body: [UInt8]) -> Data {
        let checksum = Fit3AccessoryTransport.checksum(body)
        return Data([UInt8(body.count), UInt8(body.count)] + body + [
            UInt8(checksum >> 8), UInt8(truncatingIfNeeded: checksum),
        ])
    }
}

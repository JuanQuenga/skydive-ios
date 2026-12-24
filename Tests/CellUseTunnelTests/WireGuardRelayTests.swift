import XCTest
@testable import CellUseTunnel

final class WireGuardRelayTests: XCTestCase {
    private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    func testBlake2sVectors() {
        XCTAssertEqual(hex(Blake2s.hash(Array("abc".utf8))),
                       "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982")
        XCTAssertEqual(hex(Blake2s.hash([])),
                       "69217a3079908094e11121d042354a7c1f55b6482ca1a51e1b250dfd1ed0eef9")
    }

#if canImport(CryptoKit)
    func testReplayWindow() {
        var window = ReplayWindow()
        for counter: UInt64 in [0, 2, 1, 2000] {
            XCTAssertTrue(window.allows(counter)); window.record(counter)
            XCTAssertFalse(window.allows(counter))
        }
        XCTAssertFalse(window.allows(3))
        XCTAssertTrue(window.allows(1999))
        XCTAssertFalse(window.allows(.max))
    }

    func testKeysRoundTripAndConfigurationRoutesOnlyThePeer() throws {
        let keys = WireGuardKeys()
        XCTAssertEqual(try WireGuardKeys(rawRepresentation: keys.rawRepresentation).rawRepresentation, keys.rawRepresentation)
        XCTAssertThrowsError(try WireGuardKeys(rawRepresentation: Data(count: 40)))
        let text = keys.clientConfiguration()
        XCTAssertTrue(text.contains("AllowedIPs = 10.7.0.1/32\nEndpoint = 127.0.0.1:51820"))
        XCTAssertFalse(text.contains(keys.relay.rawRepresentation.base64EncodedString()))
    }

    func testGarbageIsIgnored() {
        let keys = WireGuardKeys()
        var responder = WireGuardResponder(privateKey: keys.relay, peer: keys.client.publicKey, configuration: .standard)
        for size in [0, 4, 31, 32, 148, 1500] {
            for type: UInt8 in 0...5 {
                var message = [UInt8](repeating: 0, count: size)
                if size > 0 { message[0] = type }
                XCTAssertNil(responder.handle(message))
            }
        }
    }
#endif
}

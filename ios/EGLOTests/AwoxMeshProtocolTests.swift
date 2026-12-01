import XCTest
@testable import EGLO

final class AwoxMeshProtocolTests: XCTestCase {
    func testLoginPacketAndSessionKeyMatchKnownVectors() throws {
        let name = Array("meshname".utf8)
        let password = Array("meshpass".utf8)
        let random = Array(UInt8(0)...UInt8(7))
        let reply = bytes("0d08090a0b0c0d0e0f")

        XCTAssertEqual(
            try AwoxMeshProtocol.makeLoginPacket(name: name, password: password, random: random),
            bytes("0c00010203040506077f4e2d01cbd9af89")
        )
        XCTAssertEqual(
            try AwoxMeshProtocol.makeSessionKey(name: name, password: password, random: random, reply: reply),
            bytes("03a53246e89ea73e0a5d38ae66d370d6")
        )
    }

    func testClassicTelinkPowerPacketsMatchKnownVectors() throws {
        let target = try AwoxMeshProtocol.makeTarget(
            service: .mesh,
            mac: "11:22:33:44:55:66",
            meshID: "4660"
        )
        let key = Array(UInt8(0)...UInt8(15))

        XCTAssertEqual(
            try AwoxMeshProtocol.makePowerPacket(key: key, target: target, isOn: false, sequence: 0x030201),
            bytes("0102038bb502661669cbcef0debc630574f13609")
        )
        XCTAssertEqual(
            try AwoxMeshProtocol.makePowerPacket(key: key, target: target, isOn: true, sequence: 0x030201),
            bytes("010203c44c02661669cbcff0debc630574f13609")
        )
    }

    func testConnectZPowerPacketsMatchKnownVectors() throws {
        let target = try AwoxMeshProtocol.makeTarget(
            service: .zigbee,
            mac: "11:22:33:44:55:66",
            meshID: "4660"
        )
        let key = Array(UInt8(0)...UInt8(15))

        XCTAssertEqual(
            try AwoxMeshProtocol.makePowerPacket(key: key, target: target, isOn: false, sequence: 1),
            bytes("007e0498bae8c450aa04e95803dfacae7e")
        )
        XCTAssertEqual(
            try AwoxMeshProtocol.makePowerPacket(key: key, target: target, isOn: true, sequence: 1),
            bytes("0062f715879663a746ea351f0617bae508")
        )
    }

    func testCredentialAndTargetValidation() throws {
        XCTAssertThrowsError(try AwoxMeshProtocol.credentialBytes("", label: "Mesh heslo"))
        XCTAssertThrowsError(try AwoxMeshProtocol.credentialBytes(String(repeating: "é", count: 9), label: "Mesh heslo"))
        XCTAssertEqual(try AwoxMeshProtocol.credentialBytes(String(repeating: "é", count: 8), label: "Mesh heslo").count, 16)
        XCTAssertThrowsError(try AwoxMeshProtocol.makeTarget(service: .mesh, mac: "not-a-mac", meshID: "1"))
        XCTAssertThrowsError(try AwoxMeshProtocol.makeTarget(service: .mesh, mac: "11:22:33:44:55:66", meshID: "65535"))
    }

    private func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).compactMap { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            let end = hex.index(start, offsetBy: 2)
            return UInt8(hex[start..<end], radix: 16)
        }
    }
}

import Foundation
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

    func testLightSettingsMatchKnownVectors() throws {
        let key = Array(UInt8(0)...UInt8(15))
        let vectors: [(AwoxService, AwoxLightSetting, String)] = [
            (.mesh, .whiteBrightness(1), "010203156302663769cbcff0debc630574f13609"),
            (.mesh, .whiteBrightness(50), "010203a96402663769cb8ef0debc630574f13609"),
            (.mesh, .whiteTemperature(100), "0102038f3b02663669cbb1f0debc630574f13609"),
            (.mesh, .colorBrightness(10), "010203025b02663469cbc4f0debc630574f13609"),
            (.mesh, .rgb(0x12, 0x34, 0x56), "010203702302662469cbcae2eaea630574f13609"),
            (.zigbee, .whiteBrightness(50), "00b551759cdb5685dd335ce598f2c4c7ab"),
            (.zigbee, .colorBrightness(50), "00b551759cdb5685dd335ce598f2c4c7ab"),
            (.zigbee, .whiteTemperature(50), "00357f20bae4847e872b6ef997774b2a39"),
            (.zigbee, .rgb(0xff, 0, 0), "00e39d7c8859755a87c1781cd2439179ad"),
            (.zigbee, .rgb(0x12, 0x34, 0x56), "00453de02575716584c851b382d787d8c4"),
            (.zigbee, .rgb(0x80, 0x80, 0x80), "00b8be39a7e4071bb9d2dad485a281a9fa")
        ]
        for (service, setting, expected) in vectors {
            let target = try AwoxMeshProtocol.makeTarget(service: service, mac: "11:22:33:44:55:66", meshID: "4660")
            XCTAssertEqual(
                try AwoxMeshProtocol.makeSettingPacket(key: key, target: target, setting: setting, sequence: 0x030201),
                bytes(expected)
            )
        }
    }

    func testInvalidLightSettingsAreRejected() throws {
        let target = try AwoxMeshProtocol.makeTarget(service: .mesh, mac: "11:22:33:44:55:66", meshID: "4660")
        let key = Array(UInt8(0)...UInt8(15))
        for setting in [AwoxLightSetting.whiteBrightness(0), .whiteTemperature(101), .colorBrightness(9)] {
            XCTAssertThrowsError(try AwoxMeshProtocol.makeSettingPacket(key: key, target: target, setting: setting, sequence: 1))
        }
    }

    func testColorSpectrumConvertsHueAndSaturationToRGB() throws {
        let vectors: [(Double, Double, [UInt8])] = [
            (0, 1, [255, 0, 0]), (1.0 / 3, 1, [0, 255, 0]),
            (2.0 / 3, 1, [0, 0, 255]), (1, 1, [255, 0, 0]),
            (0, 0.5, [255, 128, 128]), (0.25, 0, [255, 255, 255])
        ]
        for (hue, saturation, expected) in vectors {
            guard case .rgb(let red, let green, let blue) = try AwoxMeshProtocol.color(hue: hue, saturation: saturation) else {
                return XCTFail("Expected RGB setting")
            }
            XCTAssertEqual([red, green, blue], expected)
        }
        XCTAssertThrowsError(try AwoxMeshProtocol.color(hue: .nan, saturation: 1))
        XCTAssertThrowsError(try AwoxMeshProtocol.color(hue: 0, saturation: 1.1))
    }

    func testCloudMappingPreservesServicesAndSignedAddresses() throws {
        let result = try AwoxCloud.map(credentials: [
            ["service": "mesh", "client_id": "network", "access_token": "secret"],
            ["service": "zigbee", "client_id": "network", "access_token": "other"]
        ], devices: [
            ["displayName": "Lamp", "macAddress": "11:22:33:44:55:66",
             "address": -27546, "type": "vendor.zigbee.light"],
            ["displayName": "Other", "macAddress": "11:22:33:44:55:67",
             "address": "123", "type": "vendor.tlmesh.light"]
        ])
        XCTAssertEqual(result.credentials.map(\.service), [.mesh, .zigbee])
        XCTAssertEqual(result.lights.map(\.meshID), [37990, 123])
        XCTAssertEqual(result.lights.map(\.service), [.zigbee, .mesh])
    }

    func testCloudMappingRejectsInvalidAddressesAndDuplicateCredentials() throws {
        let credential: [String: Any] = ["service": "mesh", "client_id": "network", "access_token": "secret"]
        XCTAssertThrowsError(try AwoxCloud.map(credentials: [credential], devices: [
            ["macAddress": "11:22:33:44:55:66", "address": true]
        ]))
        XCTAssertThrowsError(try AwoxCloud.map(credentials: [credential, credential], devices: [
            ["macAddress": "11:22:33:44:55:66", "address": 1]
        ]))
    }

    func testReimportKeepsExistingGroupsAndAssociationsForRemainingLights() {
        let credential = ImportedCredential(service: .mesh, name: "network", password: "secret")
        let remaining = ImportedLight(name: "One", mac: "11:22:33:44:55:66", meshID: 1, type: "a.tlmesh.b")
        let removed = ImportedLight(name: "Two", mac: "11:22:33:44:55:67", meshID: 2, type: "a.tlmesh.b")
        let peripheral = UUID()
        var library = LightLibrary()
        library.credentials = [credential]
        library.lights = [remaining, removed]
        library.groups = [LightGroup(id: UUID(), name: "Room", lightIDs: [remaining.id, removed.id])]
        library.peripheralIDs = [remaining.id: peripheral, removed.id: UUID()]
        library.credentialIDs = [remaining.id: credential.id, removed.id: credential.id]

        let updated = library.replacingImport(credentials: [credential], lights: [remaining])
        XCTAssertEqual(updated.groups[0].lightIDs, [remaining.id])
        XCTAssertEqual(updated.peripheralIDs, [remaining.id: peripheral])
        XCTAssertEqual(updated.credentialIDs, [remaining.id: credential.id])
    }

    func testCloudImportUsesSessionAndFetchesEveryPage() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudMockProtocol.self]
        let session = URLSession(configuration: configuration)
        let finished = expectation(description: "cloud import")
        var deviceSkips: [Int] = []
        CloudMockProtocol.handler = { request in
            XCTAssertEqual(request.url?.host, "l4hparse-prod.awox.cloud")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            switch request.url?.path {
            case "/parse/login":
                XCTAssertEqual(json["username"] as? String, "user@example.com")
                XCTAssertEqual(json["password"] as? String, "account-password")
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Parse-Session-Token"))
                return ["objectId": "user", "sessionToken": "token"]
            case "/parse/classes/Credential":
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Parse-Session-Token"), "token")
                return ["results": [["service": "mesh", "client_id": "network", "access_token": "secret"]]]
            case "/parse/classes/Device":
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Parse-Session-Token"), "token")
                let skip = try XCTUnwrap(json["skip"] as? Int)
                deviceSkips.append(skip)
                let range = skip == 0 ? 0..<100 : 100..<101
                let rows = range.map { index in
                    ["macAddress": String(format: "11:22:33:44:55:%02X", index),
                     "address": index + 1, "type": "x.tlmesh.y"] as [String: Any]
                }
                return ["results": rows]
            default:
                throw LibraryError.invalidResponse("Unexpected mock request")
            }
        }
        Task {
            do {
                let result = try await AwoxCloud.importLights(email: " user@example.com ", password: "account-password",
                                                               endpoint: .control, session: session)
                XCTAssertEqual(result.lights.count, 101)
                XCTAssertEqual(deviceSkips, [0, 100])
                XCTAssertEqual(result.credentials.first?.name, "network")
            } catch {
                XCTFail("Import failed: \(error)")
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 10)
        session.invalidateAndCancel()
        CloudMockProtocol.handler = nil
    }

    @MainActor
    func testCommandConnectsOnceAndReusesAuthenticatedSession() async throws {
        let session = FakeLightCommandSession()
        try await LightCommandRunner.send(.power(true), using: session, pairing: testPairing())
        try await LightCommandRunner.send(.setting(.whiteTemperature(50)), using: session, pairing: testPairing())
        XCTAssertEqual(session.events, ["connect", "on", "setting"])
    }

    @MainActor
    func testCommandIsNotSentIfConnectionFailsOrPairingIsMissing() async {
        let session = FakeLightCommandSession()
        session.failConnection = true
        do {
            try await LightCommandRunner.send(.power(false), using: session, pairing: testPairing())
            XCTFail("Connection failure must be propagated")
        } catch {
            XCTAssertEqual(session.events, ["connect"])
        }
        do {
            try await LightCommandRunner.send(.power(false), using: session, pairing: nil)
            XCTFail("A missing pairing must be rejected")
        } catch {
            XCTAssertEqual(session.events, ["connect"])
        }
    }

    private func testPairing() -> PairedLight {
        PairedLight(
            light: ImportedLight(name: "Light", mac: "11:22:33:44:55:66", meshID: 1, type: "a.tlmesh.b"),
            credential: ImportedCredential(service: .mesh, name: "network", password: "secret"),
            peripheralID: UUID()
        )
    }

    func testCredentialAndTargetValidation() throws {
        XCTAssertThrowsError(try AwoxMeshProtocol.credentialBytes("", label: "Mesh heslo"))
        XCTAssertThrowsError(try AwoxMeshProtocol.credentialBytes(String(repeating: "é", count: 9), label: "Mesh heslo"))
        XCTAssertEqual(try AwoxMeshProtocol.credentialBytes(String(repeating: "é", count: 8), label: "Mesh heslo").count, 16)
        XCTAssertThrowsError(try AwoxMeshProtocol.makeTarget(service: .mesh, mac: "not-a-mac", meshID: "1"))
        XCTAssertThrowsError(try AwoxMeshProtocol.makeTarget(service: .mesh, mac: "11:22:33:44:55:66", meshID: "65535"))
    }

    @MainActor
    private final class FakeLightCommandSession: LightCommandSession {
        var isAuthenticated = false
        var failConnection = false
        var events: [String] = []

        func connectRemembered(_ pairing: PairedLight) async throws {
            events.append("connect")
            if failConnection { throw Failure.connection }
            isAuthenticated = true
        }

        func setPower(_ isOn: Bool) async throws { events.append(isOn ? "on" : "off") }
        func setLight(_ setting: AwoxLightSetting) async throws { events.append("setting") }

        private enum Failure: Error { case connection }
    }

    private final class CloudMockProtocol: URLProtocol {
        static var handler: ((URLRequest) throws -> [String: Any])?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            do {
                let handler = try XCTUnwrap(Self.handler)
                let json = try handler(request)
                let data = try JSONSerialization.data(withJSONObject: json)
                let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                                                           httpVersion: nil, headerFields: nil))
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    private func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).compactMap { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            let end = hex.index(start, offsetBy: 2)
            return UInt8(hex[start..<end], radix: 16)
        }
    }
}

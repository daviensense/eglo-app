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
            (.zigbee, .whiteTemperature(50), "006bd92ef7029a101cda3c565ae0a7dc17"),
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

    func testConnectZTemperatureUsesFullSupportedRangeInBothDirections() throws {
        let key = Array(UInt8(0)...UInt8(15))
        let target = try AwoxMeshProtocol.makeTarget(
            service: .zigbee, mac: "11:22:33:44:55:66", meshID: "4660"
        )
        let vectors: [(Int, Int, String, String)] = [
            (0, 153, "00e95987db472b063364aa1b5862788fe3", "8028a00c5fbb11ac407a805947d813ba41"),
            (50, 261, "006bd92ef7029a101cda3c565ae0a7dc17", "8091f75841d2068b96ca402b8a50e1002a"),
            (100, 370, "0028ea839b2c8486b1b81b73019c2343a2", "807c19bbb377c4e68a300ddcb6ede410a8")
        ]
        for (percent, mired, command, packet) in vectors {
            XCTAssertEqual(try AwoxMeshProtocol.makeSettingPacket(
                key: key, target: target, setting: .whiteTemperature(percent), sequence: 1
            ), bytes(command))
            let state = try AwoxMeshProtocol.decodeConnectZStatus(key: key, target: target, packet: bytes(packet))
            XCTAssertEqual(state.mired, mired)
            XCTAssertEqual(state.whiteTemperature, percent)
        }
    }

    func testSharedBrightnessUsesSelectedModeForBothProtocols() throws {
        let key = Array(UInt8(0)...UInt8(15))
        for service in [AwoxService.mesh, .zigbee] {
            let target = try AwoxMeshProtocol.makeTarget(
                service: service, mac: "11:22:33:44:55:66", meshID: "4660"
            )
            for value in [10, 50, 100] {
                let white = try AwoxMeshProtocol.makeSettingPacket(
                    key: key, target: target, setting: LightColorMode.white.brightnessSetting(value), sequence: 1
                )
                let color = try AwoxMeshProtocol.makeSettingPacket(
                    key: key, target: target, setting: LightColorMode.color.brightnessSetting(value), sequence: 1
                )
                XCTAssertEqual(white, try AwoxMeshProtocol.makeSettingPacket(
                    key: key, target: target, setting: .whiteBrightness(value), sequence: 1
                ))
                XCTAssertEqual(color, try AwoxMeshProtocol.makeSettingPacket(
                    key: key, target: target, setting: .colorBrightness(value), sequence: 1
                ))
                if service == .zigbee {
                    XCTAssertEqual(white, color)
                } else {
                    XCTAssertNotEqual(white, color)
                }
            }
        }
    }

    func testTelinkStatusDecryptsAndValidatesChecksum() throws {
        let target = try AwoxMeshProtocol.makeTarget(
            service: .mesh, mac: "11:22:33:44:55:66", meshID: "4660"
        )
        let key = Array(UInt8(0)...UInt8(15))
        XCTAssertEqual(
            try AwoxMeshProtocol.makeTelinkStatusQueryPacket(key: key, target: target, sequence: 0x030201),
            bytes("010203934802661c69cbdef0debc630574f13609")
        )
        XCTAssertEqual(
            try AwoxMeshProtocol.makeTelinkStatusQueryPacket(
                key: key, target: target, sequence: 0x030201, destination: 0xffff
            ),
            bytes("010203800ac98b1c69cbdef0debc630574f13609")
        )
        let packet = bytes("0102030004644b353f6ea9c5983a353c11d457c4")
        let time = Date(timeIntervalSince1970: 1234)
        let state = try AwoxMeshProtocol.decodeTelinkStatus(key: key, target: target, packet: packet, readAt: time)
        XCTAssertTrue(state.isOn)
        XCTAssertEqual(state.mode, 3)
        XCTAssertEqual(state.whiteBrightness, 50)
        XCTAssertEqual(state.whiteTemperature, 100)
        XCTAssertEqual(state.colorBrightness, 45)
        XCTAssertEqual([state.red, state.green, state.blue], [0x12, 0x34, 0x56])
        XCTAssertEqual(state.readAt, time)
        XCTAssertEqual(state.colorMode, .color)
        XCTAssertEqual(state.brightness(for: .white), 50)
        XCTAssertEqual(state.brightness(for: .color), 45)
        let report = try AwoxMeshProtocol.decodeTelinkStatus(
            key: key, target: target, packet: bytes("0102033412220971f7b5df50d31c0fccfe9eb757")
        )
        XCTAssertTrue(report.isOn)
        XCTAssertEqual(report.whiteBrightness, 50)
        XCTAssertEqual([report.red, report.green, report.blue], [0x12, 0x34, 0x56])
        let otherTarget = try AwoxMeshProtocol.makeTarget(
            service: .mesh, mac: "11:22:33:44:55:66", meshID: "4661"
        )
        XCTAssertThrowsError(try AwoxMeshProtocol.decodeTelinkStatus(key: key, target: otherTarget, packet: packet))
        XCTAssertThrowsError(try AwoxMeshProtocol.decodeTelinkStatus(
            key: key, target: target, packet: bytes("0102030004d869353f6ea9c4983a353c11d457c4")
        ))
        XCTAssertThrowsError(try AwoxMeshProtocol.decodeTelinkStatus(
            key: key, target: target, packet: bytes("0102030004f558e95f6f9dc4983a353c11d457d6")
        ))

        var corrupted = packet
        corrupted[12] ^= 1
        XCTAssertThrowsError(try AwoxMeshProtocol.decodeTelinkStatus(key: key, target: target, packet: corrupted))
        XCTAssertThrowsError(try AwoxMeshProtocol.decodeTelinkStatus(key: key, target: target, packet: Array(packet.dropLast())))
        XCTAssertThrowsError(try AwoxMeshProtocol.decodeTelinkStatus(key: Array(repeating: 0, count: 16),
                                                                    target: target, packet: packet))
        let connectZ = try AwoxMeshProtocol.makeTarget(
            service: .zigbee, mac: "11:22:33:44:55:66", meshID: "4660"
        )
        XCTAssertThrowsError(try AwoxMeshProtocol.decodeTelinkStatus(key: key, target: connectZ, packet: packet))
    }

    func testTelinkReadbackModeAndColorHue() throws {
        let white = TelinkLightState(isOn: true, mode: 5, whiteBrightness: 5, whiteTemperature: 40,
                                     colorBrightness: 80, red: 255, green: 0, blue: 0, readAt: Date())
        XCTAssertEqual(white.colorMode, .white)
        XCTAssertEqual(white.brightness(for: .white), 5)
        let transition = TelinkLightState(isOn: true, mode: 7, whiteBrightness: 5, whiteTemperature: 40,
                                          colorBrightness: 80, red: 255, green: 0, blue: 0, readAt: Date())
        XCTAssertNil(transition.colorMode)
        XCTAssertEqual(try XCTUnwrap(AwoxMeshProtocol.hue(red: 255, green: 0, blue: 0)), 0, accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(AwoxMeshProtocol.hue(red: 0, green: 255, blue: 0)), 1.0 / 3, accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(AwoxMeshProtocol.hue(red: 0, green: 0, blue: 255)), 2.0 / 3, accuracy: 0.000001)
        XCTAssertNil(AwoxMeshProtocol.hue(red: 40, green: 40, blue: 40))
    }

    func testConnectZStatusQueryPacketAndReadback() throws {
        let target = try AwoxMeshProtocol.makeTarget(
            service: .zigbee, mac: "11:22:33:44:55:66", meshID: "4660"
        )
        let key = Array(UInt8(0)...UInt8(15))
        XCTAssertEqual(
            try AwoxMeshProtocol.makeConnectZStatusQueryPacket(key: key),
            bytes("02ea999f3d2ffaf6e0bd7f112907c7cc37")
        )

        let readAt = Date(timeIntervalSince1970: 1234)
        let state = try AwoxMeshProtocol.decodeConnectZStatus(
            key: key, target: target,
            packet: bytes("8001e0a8915a722ee8ce6db4aa84d7be59"), readAt: readAt
        )
        XCTAssertTrue(state.isOn)
        XCTAssertEqual(state.mode, 1)
        XCTAssertEqual(state.mired, 153)
        XCTAssertEqual(state.whiteBrightness, 100)
        XCTAssertEqual(state.colorBrightness, 100)
        XCTAssertEqual(state.whiteTemperature, 0)
        XCTAssertEqual(state.colorMode, .white)
        XCTAssertEqual(state.readAt, readAt)

        let colorState = try AwoxMeshProtocol.decodeConnectZStatus(
            key: key, target: target, packet: bytes("80c4ff872aad0d3ecbb81d073614983d9f")
        )
        XCTAssertEqual(colorState.colorMode, .color)
        XCTAssertEqual(colorState.colorBrightness, 50)
        XCTAssertEqual(colorState.whiteBrightness, 50)
        XCTAssertEqual([try XCTUnwrap(colorState.red), try XCTUnwrap(colorState.green),
                        try XCTUnwrap(colorState.blue)], [0, 255, 255])

        let sequenceState = try AwoxMeshProtocol.decodeConnectZStatus(
            key: key, target: target, packet: bytes("800004d84f53a44f6eeb7c9317ea68e01efc")
        )
        XCTAssertTrue(sequenceState.isOn)
        XCTAssertEqual(sequenceState.mode, 3)
        XCTAssertEqual(sequenceState.colorMode, .color)

        XCTAssertThrowsError(try AwoxMeshProtocol.decodeConnectZStatus(
            key: key, target: target, packet: bytes("0001e0a8915a722ee8ce6db4aa84d7be59")
        ))
        XCTAssertThrowsError(try AwoxMeshProtocol.makeConnectZStatusQueryPacket(key: [1, 2]))
        XCTAssertEqual(
            try AwoxMeshProtocol.makeConnectZStatusQueryPacket(key: key, meshID: target.meshID),
            bytes("029ae3ef3ac0e4a808939c49300a300668")
        )
        let longer = try AwoxMeshProtocol.decodeConnectZStatus(
            key: key, target: target, packet: bytes("8001e0a8915a722ee8ce6db4aa84d7be5900ff"), readAt: readAt
        )
        XCTAssertEqual(longer, state)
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
        library.scenes = [LightScene(id: UUID(), name: "Evening", brightness: 40,
                                    colorSettings: .white(temperature: 100))]

        let updated = library.replacingImport(credentials: [credential], lights: [remaining])
        XCTAssertEqual(updated.groups[0].lightIDs, [remaining.id])
        XCTAssertEqual(updated.peripheralIDs, [remaining.id: peripheral])
        XCTAssertEqual(updated.credentialIDs, [remaining.id: credential.id])
        XCTAssertEqual(updated.scenes, library.scenes)
    }

    func testScenePersistenceAndExistingLibraryMigration() throws {
        var library = LightLibrary()
        library.groups = [LightGroup(id: UUID(), name: "Room", lightIDs: ["Light"])]
        library.scenes = [
            LightScene(id: UUID(), name: "Warm", brightness: 20, colorSettings: .white(temperature: 100)),
            LightScene(id: UUID(), name: "Blue", brightness: 80, colorSettings: .color(red: 0, green: 0, blue: 255))
        ]
        let data = try JSONEncoder().encode(library)
        let restored = try JSONDecoder().decode(LightLibrary.self, from: data)
        XCTAssertEqual(restored.scenes, library.scenes)
        XCTAssertEqual(restored.groups.first?.id, library.groups.first?.id)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "scenes")
        let migrated = try JSONDecoder().decode(
            LightLibrary.self, from: JSONSerialization.data(withJSONObject: legacy)
        )
        XCTAssertTrue(migrated.scenes.isEmpty)
        XCTAssertEqual(migrated.groups.first?.id, library.groups.first?.id)

        legacy["scenes"] = "invalid"
        XCTAssertThrowsError(try JSONDecoder().decode(
            LightLibrary.self, from: JSONSerialization.data(withJSONObject: legacy)
        ))
    }

    @MainActor
    func testScenesApplyBothSettingsWithoutPowerCommandsOnBothProtocols() async throws {
        for service in [AwoxService.mesh, .zigbee] {
            let session = FakeLightCommandSession()
            let white = LightScene(id: UUID(), name: "Warm", brightness: 30,
                                   colorSettings: .white(temperature: 100))
            try await LightCommandRunner.send(.scene(white), using: session, pairing: testPairing(service: service))
            XCTAssertEqual(session.events, ["connect", "white:30", "temperature:100"])
            XCTAssertEqual(session.commandedColorMode, .white)
            session.events.removeAll()
            let color = LightScene(id: UUID(), name: "Blue", brightness: 70,
                                   colorSettings: .color(red: 0, green: 0, blue: 255))
            var settings: [String] = []
            session.onSetting = { setting in
                switch setting {
                case .rgb(let red, let green, let blue): settings.append("rgb:\(red),\(green),\(blue)")
                case .colorBrightness(let value): settings.append("brightness:\(value)")
                default: XCTFail("Unexpected scene setting")
                }
            }
            try await LightCommandRunner.send(.scene(color), using: session, pairing: testPairing(service: service))
            XCTAssertEqual(settings, ["rgb:0,0,255", "brightness:70"])
            XCTAssertEqual(session.commandedColorMode, .color)
        }
    }

    @MainActor
    func testInvalidOrInterruptedScenesDoNotSendRemainingSettings() async throws {
        let session = FakeLightCommandSession()
        for scene in [
            LightScene(id: UUID(), name: " ", brightness: 50, colorSettings: .white(temperature: 50)),
            LightScene(id: UUID(), name: "Invalid", brightness: 50, colorSettings: .white(temperature: 101)),
            LightScene(id: UUID(), name: "Invalid", brightness: 9, colorSettings: .color(red: 1, green: 2, blue: 3))
        ] {
            do {
                try await LightCommandRunner.send(.scene(scene), using: session, pairing: testPairing())
                XCTFail("Invalid scene must be rejected")
            } catch {
                XCTAssertEqual(session.events, ["connect"])
            }
        }
        session.events.removeAll()
        let scene = LightScene(id: UUID(), name: "Warm", brightness: 50, colorSettings: .white(temperature: 100))
        session.failSetting = true
        do {
            try await LightCommandRunner.send(.scene(scene), using: session, pairing: testPairing())
            XCTFail("A failed setting must stop the scene")
        } catch {
            XCTAssertEqual(session.events, ["white:50"])
        }
        session.events.removeAll()
        session.failSetting = false
        session.onSetting = { _ in session.commandGeneration += 1 }
        do {
            try await LightCommandRunner.send(.scene(scene), using: session, pairing: testPairing())
            XCTFail("Background transition must stop the scene")
        } catch {
            XCTAssertEqual(session.events, ["white:50"])
        }
    }

    @MainActor
    func testSharedSceneReachesConnectedGroupMembersDespiteOfflineMember() async {
        let telink = FakeLightCommandSession()
        let zigbee = FakeLightCommandSession()
        let offline = FakeLightCommandSession()
        telink.isAuthenticated = true
        zigbee.isAuthenticated = true
        let scene = LightScene(id: UUID(), name: "Warm", brightness: 40, colorSettings: .white(temperature: 100))
        let outcomes = await LightCommandRunner.sendToAll(.scene(scene), targets: [
            ("Telink", testPairing(service: .mesh), telink),
            ("Connect.Z", testPairing(service: .zigbee), zigbee),
            ("Offline", testPairing(), offline)
        ], allowReconnect: false)
        XCTAssertEqual(telink.events, ["white:40", "temperature:100"])
        XCTAssertEqual(zigbee.events, ["white:40", "temperature:100"])
        XCTAssertTrue(offline.events.isEmpty)
        XCTAssertEqual(outcomes.filter { $0.error == nil }.count, 2)
        XCTAssertNotNil(outcomes.first { $0.lightName == "Offline" }?.error)
    }

    func testCloudImportBuildsRequestsAndFetchesEveryPage() async throws {
        var deviceSkips: [Int] = []
        let result = try await AwoxCloud.importLights(
            email: " user@example.com ", password: "account-password", endpoint: .control
        ) { request in
            XCTAssertEqual(request.url?.host, "l4hparse-prod.awox.cloud")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let responseBody: [String: Any]
            switch request.url?.path {
            case "/parse/login":
                XCTAssertEqual(json["username"] as? String, "user@example.com")
                XCTAssertEqual(json["password"] as? String, "account-password")
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Parse-Session-Token"))
                responseBody = ["objectId": "user", "sessionToken": "token"]
            case "/parse/classes/Credential":
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Parse-Session-Token"), "token")
                responseBody = ["results": [["service": "mesh", "client_id": "network", "access_token": "secret"]]]
            case "/parse/classes/Device":
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Parse-Session-Token"), "token")
                let skip = try XCTUnwrap(json["skip"] as? Int)
                deviceSkips.append(skip)
                let range = skip == 0 ? 0..<100 : 100..<101
                let rows = range.map { index in
                    ["macAddress": String(format: "11:22:33:44:55:%02X", index),
                     "address": index + 1, "type": "x.tlmesh.y"] as [String: Any]
                }
                responseBody = ["results": rows]
            default:
                throw LibraryError.invalidResponse("Unexpected mock request")
            }
            let data = try JSONSerialization.data(withJSONObject: responseBody)
            let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                                                       httpVersion: nil, headerFields: nil))
            return (data, response)
        }
        XCTAssertEqual(result.lights.count, 101)
        XCTAssertEqual(deviceSkips, [0, 100])
        XCTAssertEqual(result.credentials.first?.name, "network")
    }

    func testCloudImportPropagatesHTTPFailure() async throws {
        do {
            _ = try await AwoxCloud.importLights(email: "user@example.com", password: "account-password",
                                                 endpoint: .control) { request in
                let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 401,
                                                           httpVersion: nil, headerFields: nil))
                return (Data(), response)
            }
            XCTFail("Import must reject an HTTP error")
        } catch LibraryError.http(let status) {
            XCTAssertEqual(status, 401)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    func testCommandConnectsOnceAndReusesAuthenticatedSession() async throws {
        let session = FakeLightCommandSession()
        try await LightCommandRunner.send(.power(true), using: session, pairing: testPairing())
        try await LightCommandRunner.send(.setting(.whiteTemperature(50)), using: session, pairing: testPairing())
        XCTAssertEqual(session.events, ["connect", "on", "temperature:50"])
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

    @MainActor
    func testGroupCommandContinuesForLightsThatConnectedSuccessfully() async {
        let available = FakeLightCommandSession()
        let unavailable = FakeLightCommandSession()
        unavailable.failConnection = true

        let outcomes = await LightCommandRunner.sendToAll(.power(true), targets: [
            (name: "Available", pairing: testPairing(), session: available),
            (name: "Unavailable", pairing: testPairing(), session: unavailable)
        ])

        XCTAssertEqual(outcomes.count, 2)
        XCTAssertNil(outcomes.first(where: { $0.lightName == "Available" })?.error)
        XCTAssertNotNil(outcomes.first(where: { $0.lightName == "Unavailable" })?.error)
        XCTAssertEqual(available.events, ["connect", "on"])
        XCTAssertEqual(unavailable.events, ["connect"])
    }

    @MainActor
    func testLightsReadyWithinGatherWindowStartTogetherAndStragglersAreGivenUpOn() async throws {
        let fast = FakeLightCommandSession()
        let near = FakeLightCommandSession()
        near.connectDelay = 200_000_000
        let late = FakeLightCommandSession()
        late.connectDelay = 800_000_000
        let off = FakeLightCommandSession()
        off.hangConnection = true

        let started = Date()
        let outcomes = await LightCommandRunner.sendToAll(.power(true), targets: [
            (name: "Fast", pairing: testPairing(), session: fast),
            (name: "Near", pairing: testPairing(), session: near),
            (name: "Late", pairing: testPairing(), session: late),
            (name: "Off", pairing: testPairing(), session: off)
        ], synchronizedStart: (gather: 0.5, stragglers: 1))

        let fastAt = try XCTUnwrap(fast.powerAt)
        let nearAt = try XCTUnwrap(near.powerAt)
        let lateAt = try XCTUnwrap(late.powerAt)
        XCTAssertGreaterThanOrEqual(fastAt.timeIntervalSince(started), 0.4)
        XCTAssertLessThan(abs(fastAt.timeIntervalSince(nearAt)), 0.1)
        XCTAssertGreaterThanOrEqual(lateAt.timeIntervalSince(fastAt), 0.2)
        XCTAssertNil(off.powerAt)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertNotNil(outcomes.first(where: { $0.lightName == "Off" })?.error)
        XCTAssertNil(outcomes.first(where: { $0.lightName == "Late" })?.error)
    }

    @MainActor
    func testStartIsNotDelayedWhenAllLightsAreReadyBeforeGatherWindowEnds() async {
        let first = FakeLightCommandSession()
        let second = FakeLightCommandSession()

        let started = Date()
        let outcomes = await LightCommandRunner.sendToAll(.power(true), targets: [
            (name: "First", pairing: testPairing(), session: first),
            (name: "Second", pairing: testPairing(), session: second)
        ], synchronizedStart: (gather: 2, stragglers: 4))

        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        XCTAssertTrue(outcomes.allSatisfy { $0.error == nil })
    }

    @MainActor
    func testGroupSettingsSkipOfflineLightsAndIncludeThemAfterReconnect() async {
        let first = FakeLightCommandSession()
        let second = FakeLightCommandSession()
        let offline = FakeLightCommandSession()
        first.isAuthenticated = true
        second.isAuthenticated = true
        let targets: [(name: String, pairing: PairedLight, session: LightCommandSession)] = [
            ("First", testPairing(), first),
            ("Second", testPairing(service: .zigbee), second),
            ("Offline", testPairing(), offline)
        ]

        for command in [LightCommand.whiteBrightness(65, temperature: 42),
                        .setting(.whiteTemperature(30)), .setting(.rgb(255, 0, 0))] {
            let outcomes = await LightCommandRunner.sendToAll(command, targets: targets, allowReconnect: false)
            XCTAssertEqual(outcomes.filter { $0.error == nil }.count, 2)
            XCTAssertNotNil(outcomes.first(where: { $0.lightName == "Offline" })?.error)
        }
        XCTAssertEqual(first.events, ["white:65", "temperature:42", "temperature:30", "setting"])
        XCTAssertEqual(second.events, ["white:65", "temperature:42", "temperature:30", "setting"])
        XCTAssertTrue(offline.events.isEmpty)

        offline.isAuthenticated = true
        let outcomes = await LightCommandRunner.sendToAll(.setting(.colorBrightness(50)),
                                                           targets: targets, allowReconnect: false)
        XCTAssertTrue(outcomes.allSatisfy { $0.error == nil })
        XCTAssertEqual(offline.events, ["setting"])
    }

    func testBLEPairingFilterKeepsUnknownDevicesButExcludesPairedIdentifiers() {
        let pairedID = UUID()
        let discoveredID = UUID()
        XCTAssertTrue(AwoXBLEPairingFilter.accepts(identifier: discoveredID, pairedPeripheralIDs: [pairedID]))
        XCTAssertFalse(AwoXBLEPairingFilter.accepts(identifier: pairedID, pairedPeripheralIDs: [pairedID]))
    }

    @MainActor
    func testWhiteBrightnessRestoresTemperatureWhenSwitchingToWhite() async throws {
        let zigbee = FakeLightCommandSession()
        try await LightCommandRunner.send(.whiteBrightness(65, temperature: 42),
                                          using: zigbee, pairing: testPairing(service: .zigbee))
        XCTAssertEqual(zigbee.events, ["connect", "white:65", "temperature:42"])

        try await LightCommandRunner.send(.whiteBrightness(70, temperature: 42, ensureWhite: false),
                                          using: zigbee, pairing: testPairing(service: .zigbee))
        XCTAssertEqual(zigbee.events, ["connect", "white:65", "temperature:42", "white:70"])

        try await LightCommandRunner.send(.whiteBrightness(72, temperature: 42, ensureWhite: true),
                                          using: zigbee, pairing: testPairing(service: .zigbee))
        XCTAssertEqual(Array(zigbee.events.suffix(2)), ["white:72", "temperature:42"])

        try await LightCommandRunner.send(.setting(.rgb(255, 0, 0)),
                                          using: zigbee, pairing: testPairing(service: .zigbee))
        try await LightCommandRunner.send(.whiteBrightness(75, temperature: 42, ensureWhite: false),
                                          using: zigbee, pairing: testPairing(service: .zigbee))
        XCTAssertEqual(Array(zigbee.events.suffix(3)), ["setting", "white:75", "temperature:42"])

        let telink = FakeLightCommandSession()
        try await LightCommandRunner.send(.setting(.rgb(255, 0, 0)),
                                          using: telink, pairing: testPairing())
        try await LightCommandRunner.send(.whiteBrightness(65, temperature: 42),
                                          using: telink, pairing: testPairing())
        XCTAssertEqual(telink.events, ["connect", "setting", "white:65", "temperature:42"])
        try await LightCommandRunner.send(.whiteBrightness(70, temperature: 42, ensureWhite: false),
                                          using: telink, pairing: testPairing())
        try await LightCommandRunner.send(.whiteBrightness(75, temperature: 42, ensureWhite: true),
                                          using: telink, pairing: testPairing())
        XCTAssertEqual(Array(telink.events.suffix(2)), ["white:70", "white:75"])
        try await LightCommandRunner.send(.setting(.rgb(255, 0, 0)),
                                          using: telink, pairing: testPairing())
        try await LightCommandRunner.send(.whiteBrightness(80, temperature: 42, ensureWhite: false),
                                          using: telink, pairing: testPairing())
        XCTAssertEqual(Array(telink.events.suffix(3)), ["setting", "white:80", "temperature:42"])

        let unknownTelink = FakeLightCommandSession()
        try await LightCommandRunner.send(.whiteBrightness(65, temperature: 42),
                                          using: unknownTelink, pairing: testPairing())
        XCTAssertEqual(unknownTelink.events, ["connect", "white:65", "temperature:42"])
    }

    @MainActor
    func testGroupBrightnessReachesBothProtocolsBeforeConnectZTemperatureCompletes() async {
        let telink = FakeLightCommandSession()
        let zigbee = FakeLightCommandSession()
        telink.isAuthenticated = true
        zigbee.isAuthenticated = true
        let brightnessSent = expectation(description: "Telink brightness")
        let temperatureStarted = expectation(description: "Connect.Z temperature started")
        var releaseTemperature: CheckedContinuation<Void, Never>?
        telink.onSetting = { setting in
            if case .whiteBrightness = setting { brightnessSent.fulfill() }
        }
        zigbee.onSetting = { setting in
            if case .whiteTemperature = setting {
                await withCheckedContinuation { continuation in
                    releaseTemperature = continuation
                    temperatureStarted.fulfill()
                }
            }
        }
        let task = Task {
            await LightCommandRunner.sendToAll(.whiteBrightness(65, temperature: 42), targets: [
                (name: "Telink", pairing: testPairing(), session: telink),
                (name: "Connect.Z", pairing: testPairing(service: .zigbee), session: zigbee)
            ], allowReconnect: false)
        }
        await fulfillment(of: [brightnessSent, temperatureStarted], timeout: 1)
        XCTAssertEqual(zigbee.events, ["white:65", "temperature:42"])
        guard let releaseTemperature else {
            task.cancel()
            return XCTFail("Connect.Z temperature did not start")
        }
        releaseTemperature.resume()
        let outcomes = await task.value
        XCTAssertTrue(outcomes.allSatisfy { $0.error == nil })
        XCTAssertEqual(telink.events, ["white:65", "temperature:42"])
    }

    @MainActor
    func testWhiteBrightnessStopsIfBrightnessFails() async {
        let session = FakeLightCommandSession()
        session.failSetting = true
        do {
            try await LightCommandRunner.send(.whiteBrightness(65, temperature: 42),
                                              using: session, pairing: testPairing(service: .zigbee))
            XCTFail("Temperature failure must be propagated")
        } catch {
            XCTAssertEqual(session.events, ["connect", "white:65"])
        }
    }

    @MainActor
    func testWhiteBrightnessReportsTemperatureFailure() async {
        let session = FakeLightCommandSession()
        session.failTemperature = true
        do {
            try await LightCommandRunner.send(.whiteBrightness(65, temperature: 42),
                                              using: session, pairing: testPairing(service: .zigbee))
            XCTFail("Temperature failure must be propagated")
        } catch {
            XCTAssertEqual(session.events, ["connect", "white:65", "temperature:42"])
            XCTAssertNil(session.commandedColorMode)
        }
    }

    @MainActor
    func testWhiteBrightnessDoesNotContinueAfterBackgroundTransition() async {
        let session = FakeLightCommandSession()
        session.onSetting = { setting in
            if case .whiteBrightness = setting { session.commandGeneration += 1 }
        }
        do {
            try await LightCommandRunner.send(.whiteBrightness(65, temperature: 42),
                                              using: session, pairing: testPairing(service: .zigbee))
            XCTFail("A command interrupted by the background must not continue")
        } catch {
            XCTAssertEqual(session.events, ["connect", "white:65"])
        }
    }

    @MainActor
    func testTelinkWhiteTransitionStopsOnTemperatureFailure() async {
        let session = FakeLightCommandSession()
        session.commandedColorMode = .color
        session.failTemperature = true
        do {
            try await LightCommandRunner.send(.whiteBrightness(65, temperature: 42, ensureWhite: false),
                                              using: session, pairing: testPairing())
            XCTFail("Temperature failure must be propagated")
        } catch {
            XCTAssertEqual(session.events, ["connect", "white:65", "temperature:42"])
            XCTAssertEqual(session.commandedColorMode, .color)
        }
        session.failTemperature = false
        do {
            try await LightCommandRunner.send(.whiteBrightness(70, temperature: 42, ensureWhite: false),
                                              using: session, pairing: testPairing())
            XCTAssertEqual(Array(session.events.suffix(2)), ["white:70", "temperature:42"])
        } catch {
            XCTFail("The white transition must be retried: \(error)")
        }
    }

    @MainActor
    func testCommandScheduledBeforeBackgroundIsNotReplayed() async {
        let session = FakeLightCommandSession()
        session.commandGeneration = 1
        do {
            try await LightCommandRunner.send(.power(true), using: session, pairing: testPairing(),
                                              expectedGeneration: 0)
            XCTFail("An outdated command must not reconnect or send")
        } catch {
            XCTAssertTrue(session.events.isEmpty)
        }
    }

    @MainActor
    func testBrightnessQueueCoalescesLatestValueWithoutDroppingWhiteSwitch() async {
        let queue = LightCommandQueue()
        let started = expectation(description: "first command started")
        let finished = expectation(description: "remaining commands sent")
        var received: [String] = []
        let action: @MainActor (LightCommand) async -> Void = { command in
            switch command {
            case .whiteBrightness(let value, _, let ensureWhite):
                received.append("\(value):\(ensureWhite)")
            case .power: received.append("power")
            default: XCTFail("Unexpected command")
            }
            if received.count == 1 {
                started.fulfill()
                try? await Task.sleep(nanoseconds: 150_000_000)
            } else if received.count == 4 {
                finished.fulfill()
            }
        }
        queue.submit(.whiteBrightness(10, temperature: 50, ensureWhite: true), action: action)
        await fulfillment(of: [started], timeout: 1)
        queue.submit(.whiteBrightness(20, temperature: 50, ensureWhite: true), action: action)
        queue.submit(.whiteBrightness(80, temperature: 50, ensureWhite: false), action: action)
        queue.submit(.power(false), action: action)
        queue.submit(.whiteBrightness(90, temperature: 50, ensureWhite: false), action: action)
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(received, ["10:true", "80:true", "power", "90:false"])
    }

    func testStatusPolicyAcceptsPassiveReportsButProtectsPendingCommandsAndSettling() {
        var policy = LightStatusPolicy()
        let queueID = UUID()
        let commandID = UUID()
        XCTAssertTrue(policy.acceptsReports(at: 0))
        policy.beginCommandBatch(queueID)
        policy.beginCommandBatch(queueID)
        policy.beginCommandBatch(commandID)
        XCTAssertFalse(policy.acceptsReports(at: 100))
        XCTAssertFalse(policy.endCommandBatch(commandID, at: 10))
        XCTAssertFalse(policy.acceptsReports(at: 100))
        XCTAssertTrue(policy.endCommandBatch(queueID, at: 20))
        XCTAssertFalse(policy.acceptsReports(at: 20.999))
        XCTAssertTrue(policy.acceptsReports(at: 21))
        XCTAssertFalse(policy.endCommandBatch(queueID, at: 30))
        XCTAssertTrue(policy.acceptsReports(at: 30))
    }

    func testNewCommandRestartsSettlingAndDisconnectDiscardsOldBatches() {
        var policy = LightStatusPolicy()
        let first = UUID()
        let second = UUID()
        policy.beginCommandBatch(first)
        XCTAssertTrue(policy.endCommandBatch(first, at: 10))
        policy.beginCommandBatch(second)
        XCTAssertFalse(policy.acceptsReports(at: 11))
        XCTAssertTrue(policy.endCommandBatch(second, at: 12))
        XCTAssertFalse(policy.acceptsReports(at: 12.999))
        XCTAssertTrue(policy.acceptsReports(at: 13))
        policy.beginCommandBatch(first)
        policy.reset()
        XCTAssertFalse(policy.endCommandBatch(first, at: 14))
        XCTAssertTrue(policy.acceptsReports(at: 14))
    }

    @MainActor
    func testSceneSuppressesReportsUntilBothSettingsFinishAndReleasesOnFailure() async throws {
        let session = FakeLightCommandSession()
        let scene = LightScene(id: UUID(), name: "Warm", brightness: 40, colorSettings: .white(temperature: 100))
        var completedSnapshots = 0
        session.onConnection = {
            XCTAssertFalse(session.statusPolicy.acceptsReports(at: 100))
            XCTAssertEqual(session.statusRefreshesScheduled, completedSnapshots)
        }
        session.onSetting = { _ in
            XCTAssertFalse(session.statusPolicy.acceptsReports(at: 100))
            XCTAssertEqual(session.statusRefreshesScheduled, completedSnapshots)
        }
        try await LightCommandRunner.send(.scene(scene), using: session, pairing: testPairing(service: .zigbee))
        XCTAssertEqual(session.events, ["connect", "white:40", "temperature:100"])
        XCTAssertEqual(session.statusRefreshesScheduled, 1)
        XCTAssertFalse(session.statusPolicy.acceptsReports(at: 0.999))
        XCTAssertTrue(session.statusPolicy.acceptsReports(at: 1))

        completedSnapshots = 1
        session.failSetting = true
        do {
            try await LightCommandRunner.send(.scene(scene), using: session, pairing: testPairing())
            XCTFail("Failed setting must stop the scene")
        } catch {
            XCTAssertEqual(session.statusRefreshesScheduled, 2)
            XCTAssertTrue(session.statusPolicy.acceptsReports(at: 1))
        }
    }

    @MainActor
    func testQueueSchedulesOnlyOneSnapshotAfterAllCommandsIncludingCoalescedValues() async {
        let queue = LightCommandQueue()
        let session = FakeLightCommandSession()
        session.isAuthenticated = true
        let idle = expectation(description: "all commands finished")
        session.beginCommandBatch(queue.id)
        let action: @MainActor (LightCommand) async -> Void = { command in
            do {
                try await LightCommandRunner.send(command, using: session, pairing: self.testPairing())
            } catch {
                XCTFail("Unexpected command failure: \(error)")
            }
            XCTAssertFalse(session.statusPolicy.acceptsReports(at: 100))
            XCTAssertEqual(session.statusRefreshesScheduled, 0)
        }
        queue.submit(.whiteBrightness(20, temperature: 50), onIdle: {
            session.endCommandBatch(queue.id)
        }, action: action)
        queue.submit(.whiteBrightness(80, temperature: 50), onIdle: {
            session.endCommandBatch(queue.id)
        }, action: action)
        queue.submit(.power(false), onIdle: {
            session.endCommandBatch(queue.id)
            idle.fulfill()
        }, action: action)
        await fulfillment(of: [idle], timeout: 2)
        XCTAssertEqual(session.events, ["white:80", "temperature:50", "off"])
        XCTAssertEqual(session.statusRefreshesScheduled, 1)
        XCTAssertFalse(session.statusPolicy.acceptsReports(at: 0.999))
        XCTAssertTrue(session.statusPolicy.acceptsReports(at: 1))
    }

    @MainActor
    func testCancellingPendingCommandsStillReleasesStatusProtectionAfterCurrentCommand() async {
        let queue = LightCommandQueue()
        let session = FakeLightCommandSession()
        session.isAuthenticated = true
        session.beginCommandBatch(queue.id)
        let started = expectation(description: "current command started")
        let idle = expectation(description: "cancelled queue drained")
        var resume: CheckedContinuation<Void, Never>?
        queue.submit(.power(true), onIdle: {
            session.endCommandBatch(queue.id)
            idle.fulfill()
        }) { _ in
            await withCheckedContinuation { continuation in
                resume = continuation
                started.fulfill()
            }
        }
        await fulfillment(of: [started], timeout: 1)
        queue.submit(.power(false), onIdle: {
            session.endCommandBatch(queue.id)
        }) { _ in
            XCTFail("Cancelled command must not run")
        }
        queue.cancelPending()
        XCTAssertFalse(session.statusPolicy.acceptsReports(at: 100))
        resume?.resume()
        await fulfillment(of: [idle], timeout: 1)
        XCTAssertEqual(session.statusRefreshesScheduled, 1)
        XCTAssertTrue(session.statusPolicy.acceptsReports(at: 1))
    }

    @MainActor
    func testBrightnessQueueKeepsLatestValueUntilSafeWrite() async throws {
        for color in [false, true] {
            let queue = LightCommandQueue()
            let started = expectation(description: "first brightness sent")
            let finished = expectation(description: "latest brightness sent")
            var received: [Int] = []
            var sentAt: [TimeInterval] = []
            let action: @MainActor (LightCommand) async -> Void = { command in
                switch command {
                case .whiteBrightness(let value, _, _), .setting(.colorBrightness(let value)):
                    received.append(value)
                    sentAt.append(ProcessInfo.processInfo.systemUptime)
                default: XCTFail("Unexpected command")
                }
                if received.count == 1 { started.fulfill() }
                if received.count == 2 { finished.fulfill() }
            }
            func brightness(_ value: Int) -> LightCommand {
                color ? .setting(.colorBrightness(value)) : .whiteBrightness(value, temperature: 50)
            }
            queue.submit(brightness(10), action: action)
            await fulfillment(of: [started], timeout: 1)
            queue.submit(brightness(20), action: action)
            try await Task.sleep(nanoseconds: 50_000_000)
            queue.submit(brightness(80), action: action)
            await fulfillment(of: [finished], timeout: 2)
            XCTAssertEqual(received, [10, 80])
            if sentAt.count >= 2 {
                XCTAssertGreaterThanOrEqual(sentAt[1] - sentAt[0], 0.335)
            }
        }
    }

    @MainActor
    func testBackgroundRejectsScanningAndConnectionAttempts() async {
        let scanner = BluetoothScanner()
        scanner.setInBackground(true)
        scanner.remember(testPairing())
        scanner.startScanning()
        XCTAssertTrue(scanner.isInBackground)
        XCTAssertFalse(scanner.isScanning)
        XCTAssertFalse(scanner.isAuthenticated)
        do {
            try await scanner.ensureConnected(testPairing(), allowReconnect: true)
            XCTFail("Connection must not start in the background")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("pozadí"))
        }
        scanner.disconnect()
        scanner.setInBackground(false)
        XCTAssertFalse(scanner.isInBackground)
    }

    @MainActor
    func testSessionsCreatedInBackgroundRemainSuspended() throws {
        let pairing = testPairing()
        let manager = LightSessionManager()
        manager.setInBackground(true)
        let library = LightLibrary(
            credentials: [pairing.credential], lights: [pairing.light],
            peripheralIDs: [pairing.light.id: pairing.peripheralID],
            credentialIDs: [pairing.light.id: pairing.credential.id]
        )
        manager.synchronize(with: library)
        let scanner = try XCTUnwrap(manager.scanner(for: pairing.light.id))
        XCTAssertTrue(scanner.isInBackground)
        XCTAssertFalse(scanner.isScanning)
        manager.synchronize(with: LightLibrary())
        manager.setInBackground(false)
    }

    @MainActor
    func testSynchronizeOnlyCreatesSessionsForRequestedLights() throws {
        let pairing = testPairing()
        let other = ImportedLight(name: "Other", mac: "11:22:33:44:55:99", meshID: 9, type: "a.tlmesh.b")
        let manager = LightSessionManager()
        manager.setInBackground(true)
        let library = LightLibrary(
            credentials: [pairing.credential], lights: [pairing.light, other],
            peripheralIDs: [pairing.light.id: pairing.peripheralID, other.id: UUID()],
            credentialIDs: [pairing.light.id: pairing.credential.id, other.id: pairing.credential.id]
        )
        manager.synchronize(with: library, only: [pairing.light.id])
        XCTAssertNotNil(manager.scanner(for: pairing.light.id))
        XCTAssertNil(manager.scanner(for: other.id))
        manager.synchronize(with: LightLibrary())
    }

    @MainActor
    func testBackgroundCancelsPendingCommandsWithoutBlockingNewOnes() async throws {
        let queue = LightCommandQueue()
        let started = expectation(description: "first command started")
        let finished = expectation(description: "new command sent")
        var resumeFirst: CheckedContinuation<Void, Never>?
        var received: [Bool] = []
        let action: @MainActor (LightCommand) async -> Void = { command in
            guard case .power(let on) = command else { return XCTFail("Unexpected command") }
            received.append(on)
            if received.count == 1 {
                await withCheckedContinuation { continuation in
                    resumeFirst = continuation
                    started.fulfill()
                }
            } else {
                finished.fulfill()
            }
        }
        queue.submit(.power(true), action: action)
        await fulfillment(of: [started], timeout: 1)
        queue.submit(.power(false), action: action)
        queue.cancelPending()
        try XCTUnwrap(resumeFirst).resume()
        try await Task.sleep(nanoseconds: 50_000_000)
        queue.submit(.power(true), action: action)
        await fulfillment(of: [finished], timeout: 1)
        XCTAssertEqual(received, [true, true])
    }

    @MainActor
    func testInvalidWhiteBrightnessDoesNotSendTemperature() async {
        let session = FakeLightCommandSession()
        do {
            try await LightCommandRunner.send(.whiteBrightness(0, temperature: 42),
                                              using: session, pairing: testPairing(service: .zigbee))
            XCTFail("Invalid brightness must be rejected")
        } catch {
            XCTAssertEqual(session.events, ["connect"])
        }
    }

    private func testPairing(service: AwoxService = .mesh) -> PairedLight {
        PairedLight(
            light: ImportedLight(name: "Light", mac: "11:22:33:44:55:66", meshID: 1, type: "a.tlmesh.b"),
            credential: ImportedCredential(service: service, name: "network", password: "secret"),
            peripheralID: UUID()
        )
    }

    func testAutomationPlanValidationAndActiveStage() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 1, day: day, hour: hour, minute: minute))!
        }
        let evening = AutomationStage(id: UUID(), minuteOfDay: 20 * 60, brightness: 70, temperature: 100, transitionMinutes: 5)
        let night = AutomationStage(id: UUID(), minuteOfDay: 22 * 60, brightness: 40, temperature: 100, transitionMinutes: 5)
        let plan = AutomationPlan(id: UUID(), name: "Večer", isEnabled: true, targetIDs: ["light:A"], stages: [night, evening])
        try plan.validate()

        XCTAssertEqual(AutomationEngine.activeStage(of: plan, at: date(10, 21), calendar: calendar)?.stage, evening)
        XCTAssertEqual(AutomationEngine.activeStage(of: plan, at: date(10, 23), calendar: calendar)?.stage, night)
        let early = try XCTUnwrap(AutomationEngine.activeStage(of: plan, at: date(10, 1), calendar: calendar))
        XCTAssertEqual(early.stage, night)
        XCTAssertEqual(early.start, date(9, 22))

        var invalid = plan
        invalid.stages[0].brightness = 0
        XCTAssertThrowsError(try invalid.validate())
        invalid = plan
        invalid.stages[0].minuteOfDay = invalid.stages[1].minuteOfDay
        XCTAssertThrowsError(try invalid.validate())
    }

    func testEditedAutomationStageInvalidatesCompletedRamp() {
        let stage = AutomationStage(id: UUID(), minuteOfDay: 20 * 60, brightness: 70, temperature: 100,
                                    transitionMinutes: 5)
        let start = Date(timeIntervalSince1970: 1_000)
        let original = ActiveStage(stage: stage, start: start)
        var changed = stage
        changed.brightness = 60
        XCTAssertNotEqual(original.key, ActiveStage(stage: changed, start: start).key)
        changed = stage
        changed.temperature = 80
        XCTAssertNotEqual(original.key, ActiveStage(stage: changed, start: start).key)
        changed = stage
        changed.transitionMinutes = 10
        XCTAssertNotEqual(original.key, ActiveStage(stage: changed, start: start).key)
    }

    func testBackgroundRefreshContinuesRampWithoutSkippingNextStage() {
        let now = Date(timeIntervalSince1970: 1_000)
        let nextStage = now.addingTimeInterval(2 * 60 * 60)
        XCTAssertEqual(AutomationEngine.nextRefresh(at: now, nextStage: nextStage, hasUnfinishedRamp: true),
                       now.addingTimeInterval(60))
        let imminentStage = now.addingTimeInterval(20)
        XCTAssertEqual(AutomationEngine.nextRefresh(at: now, nextStage: imminentStage, hasUnfinishedRamp: true),
                       imminentStage)
        XCTAssertEqual(AutomationEngine.nextRefresh(at: now, nextStage: nextStage, hasUnfinishedRamp: false),
                       now.addingTimeInterval(15 * 60))
    }

    @MainActor
    func testActivationPowersOnBeforeApplyingSceneAndStopsIfPowerFails() async throws {
        let session = FakeLightCommandSession()
        let scene = LightScene(id: UUID(), name: "Večer", brightness: 70, colorSettings: .white(temperature: 80))
        try await LightCommandRunner.send(.activateScene(scene), using: session, pairing: testPairing())
        XCTAssertEqual(session.events, ["connect", "on", "white:70", "temperature:80"])

        session.failPower = true
        session.events = []
        do {
            try await LightCommandRunner.send(.activateScene(scene), using: session, pairing: testPairing())
            XCTFail("Power failure must stop scene activation")
        } catch {
            XCTAssertEqual(session.events, ["on"])
        }
    }

    func testAutomationRampInterpolatesByWallClock() {
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(AutomationEngine.progress(startedAt: start, minutes: 5, now: start.addingTimeInterval(150)), 0.5)
        XCTAssertEqual(AutomationEngine.progress(startedAt: start, minutes: 5, now: start.addingTimeInterval(900)), 1)
        XCTAssertEqual(AutomationEngine.progress(startedAt: start, minutes: 0, now: start), 1)
        XCTAssertEqual(AutomationEngine.interpolate(from: 100, to: 70, progress: 0.5), 85)
        XCTAssertEqual(AutomationEngine.interpolate(from: 20, to: 100, progress: 1), 100)
    }

    func testColorAutomationStageValidationKeyAndInterpolation() throws {
        var stage = AutomationStage(id: UUID(), minuteOfDay: 20 * 60, brightness: 50, temperature: 100,
                                    transitionMinutes: 5, color: StageColor(red: 255, green: 0, blue: 0))
        var plan = AutomationPlan(id: UUID(), name: "Barva", isEnabled: true, targetIDs: ["light:A"], stages: [stage])
        try plan.validate()

        let start = Date(timeIntervalSince1970: 1_000)
        let white = AutomationStage(id: stage.id, minuteOfDay: stage.minuteOfDay, brightness: 50, temperature: 100,
                                    transitionMinutes: 5)
        XCTAssertNotEqual(ActiveStage(stage: stage, start: start).key, ActiveStage(stage: white, start: start).key)

        plan.stages[0].brightness = 5
        XCTAssertThrowsError(try plan.validate())
        stage.color = StageColor(red: 256, green: 0, blue: 0)
        plan.stages = [stage]
        XCTAssertThrowsError(try plan.validate())

        XCTAssertEqual(AutomationEngine.interpolate(from: StageColor(red: 0, green: 100, blue: 255),
                                                    to: StageColor(red: 100, green: 0, blue: 255), progress: 0.5),
                       StageColor(red: 50, green: 50, blue: 255))

        let legacy = try JSONEncoder().encode(white)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        json.removeValue(forKey: "color")
        let decoded = try JSONDecoder().decode(AutomationStage.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.color)
    }

    func testLibraryResolvesAutomationTargetsAndMigratesOldData() throws {
        let first = ImportedLight(name: "A", mac: "11:22:33:44:55:66", meshID: 1, type: "a.tlmesh.b")
        let second = ImportedLight(name: "B", mac: "11:22:33:44:55:77", meshID: 2, type: "a.zigbee.b")
        let group = LightGroup(id: UUID(), name: "G", lightIDs: [second.id, first.id])
        var library = LightLibrary()
        library.lights = [first, second]
        library.groups = [group]
        XCTAssertEqual(library.lightIDs(forTargets: [AutomationTarget.light(first.id), AutomationTarget.group(group.id),
                                                      "light:missing"]), [first.id, second.id])

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(library)) as? [String: Any])
        json.removeValue(forKey: "automations")
        let restored = try JSONDecoder().decode(LightLibrary.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(restored.automations.isEmpty)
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
        var commandedColorMode: LightColorMode?
        var commandGeneration = 0
        var failConnection = false
        var failPower = false
        var failSetting = false
        var failTemperature = false
        var onSetting: (@MainActor (AwoxLightSetting) async -> Void)?
        var onConnection: (@MainActor () -> Void)?
        var events: [String] = []
        var hangConnection = false
        var connectDelay: UInt64 = 0
        var powerAt: Date?
        var abandoned = false
        var statusPolicy = LightStatusPolicy()
        var statusRefreshesScheduled = 0

        func abandonPendingConnection() {
            if !isAuthenticated { abandoned = true }
        }

        func beginCommandBatch(_ id: UUID) {
            statusPolicy.beginCommandBatch(id)
        }

        func endCommandBatch(_ id: UUID) {
            if statusPolicy.endCommandBatch(id, at: 0), isAuthenticated { statusRefreshesScheduled += 1 }
        }

        func ensureConnected(_ pairing: PairedLight, allowReconnect: Bool) async throws {
            onConnection?()
            guard !isAuthenticated else { return }
            guard allowReconnect else { throw Failure.connection }
            while hangConnection && !abandoned { try await Task.sleep(nanoseconds: 10_000_000) }
            if connectDelay > 0 { try await Task.sleep(nanoseconds: connectDelay) }
            if abandoned { throw Failure.connection }
            events.append("connect")
            if failConnection { throw Failure.connection }
            isAuthenticated = true
        }

        func setPower(_ isOn: Bool) async throws {
            powerAt = Date()
            events.append(isOn ? "on" : "off")
            if failPower { throw Failure.connection }
        }
        func setLight(_ setting: AwoxLightSetting) async throws {
            switch setting {
            case .whiteTemperature(let value): events.append("temperature:\(value)")
            case .whiteBrightness(let value): events.append("white:\(value)")
            default: events.append("setting")
            }
            await onSetting?(setting)
            if failSetting { throw Failure.connection }
            if case .whiteTemperature = setting, failTemperature { throw Failure.connection }
            switch setting {
            case .whiteTemperature: commandedColorMode = .white
            case .rgb: commandedColorMode = .color
            default: break
            }
        }

        private enum Failure: Error { case connection }
    }

    private func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).compactMap { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            let end = hex.index(start, offsetBy: 2)
            return UInt8(hex[start..<end], radix: 16)
        }
    }
}

import CommonCrypto
import Foundation

enum AwoxService: String, CaseIterable, Identifiable, Hashable, Codable {
    case mesh
    case zigbee

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mesh: "mesh / Telink"
        case .zigbee: "zigbee / Connect.Z"
        }
    }
}

struct AwoxTarget {
    let service: AwoxService
    let mac: [UInt8]
    let meshID: UInt16
}

struct TelinkLightState: Equatable {
    let isOn: Bool
    let mode: UInt8
    let whiteBrightness: Int?
    let whiteTemperature: Int?
    let colorBrightness: Int?
    let red: UInt8
    let green: UInt8
    let blue: UInt8
    let readAt: Date

    var colorMode: LightColorMode? {
        guard isOn else { return nil }
        switch mode {
        case 1, 5: return .white
        case 3: return .color
        default: return nil
        }
    }

    func brightness(for mode: LightColorMode) -> Int? {
        switch mode {
        case .white: return whiteBrightness
        case .color: return colorBrightness
        }
    }

}

struct ConnectZLightState: Equatable {
    let isOn: Bool
    let mode: UInt8
    let colorMode: LightColorMode
    let whiteBrightness: Int?
    let whiteTemperature: Int?
    let colorBrightness: Int?
    let red: UInt8?
    let green: UInt8?
    let blue: UInt8?
    let mired: Int?
    let readAt: Date
}

enum AwoxLightSetting {
    case whiteBrightness(Int)
    case whiteTemperature(Int)
    case colorBrightness(Int)
    case rgb(UInt8, UInt8, UInt8)
}

enum LightColorMode: Equatable {
    case white
    case color

    func brightnessSetting(_ value: Int) -> AwoxLightSetting {
        switch self {
        case .white: return .whiteBrightness(value)
        case .color: return .colorBrightness(value)
        }
    }
}

struct LightReading: Equatable {
    static let unknown = LightReading(isOn: false, colorMode: nil, whiteBrightness: nil,
                                     whiteTemperature: nil, colorBrightness: nil,
                                     red: nil, green: nil, blue: nil, readAt: .distantPast)

    let isOn: Bool
    let colorMode: LightColorMode?
    let whiteBrightness: Int?
    let whiteTemperature: Int?
    let colorBrightness: Int?
    let red: UInt8?
    let green: UInt8?
    let blue: UInt8?
    let readAt: Date

    func brightness(for mode: LightColorMode) -> Int? {
        switch mode {
        case .white: return whiteBrightness
        case .color: return colorBrightness
        }
    }

    func hasSameSettings(as other: LightReading) -> Bool {
        colorMode == other.colorMode &&
            whiteBrightness == other.whiteBrightness &&
            whiteTemperature == other.whiteTemperature &&
            colorBrightness == other.colorBrightness &&
            red == other.red && green == other.green && blue == other.blue
    }
}

extension TelinkLightState {
    var reading: LightReading {
        LightReading(isOn: isOn, colorMode: colorMode, whiteBrightness: whiteBrightness,
                     whiteTemperature: whiteTemperature, colorBrightness: colorBrightness,
                     red: red, green: green, blue: blue, readAt: readAt)
    }
}

extension ConnectZLightState {
    var reading: LightReading {
        LightReading(isOn: isOn, colorMode: colorMode, whiteBrightness: whiteBrightness,
                     whiteTemperature: whiteTemperature, colorBrightness: colorBrightness,
                     red: red, green: green, blue: blue, readAt: readAt)
    }
}

enum AwoxMeshProtocol {
    private static let maximumCredentialBytes = 16
    private static let connectZMiredRange = 153...370

    static func hue(red: UInt8, green: UInt8, blue: UInt8) -> Double? {
        let r = Double(red) / 255, g = Double(green) / 255, b = Double(blue) / 255
        let maximum = max(r, g, b), minimum = min(r, g, b), delta = maximum - minimum
        guard delta > 0 else { return nil }
        let hue: Double
        if maximum == r { hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
        else if maximum == g { hue = (b - r) / delta + 2 }
        else { hue = (r - g) / delta + 4 }
        return (hue + 6).truncatingRemainder(dividingBy: 6) / 6
    }

    static func color(hue: Double, saturation: Double) throws -> AwoxLightSetting {
        guard hue.isFinite, saturation.isFinite, (0...1).contains(hue), (0...1).contains(saturation) else {
            throw ProtocolError.invalid("Odstín i sytost musí být v rozsahu 0–100 %.")
        }
        let scaledHue = (hue == 1 ? 0 : hue) * 6
        let chroma = saturation
        let x = chroma * (1 - abs(scaledHue.truncatingRemainder(dividingBy: 2) - 1))
        let channels: (Double, Double, Double)
        switch Int(scaledHue) {
        case 0: channels = (chroma, x, 0)
        case 1: channels = (x, chroma, 0)
        case 2: channels = (0, chroma, x)
        case 3: channels = (0, x, chroma)
        case 4: channels = (x, 0, chroma)
        default: channels = (chroma, 0, x)
        }
        let offset = 1 - chroma
        return .rgb(UInt8(((channels.0 + offset) * 255).rounded()),
                    UInt8(((channels.1 + offset) * 255).rounded()),
                    UInt8(((channels.2 + offset) * 255).rounded()))
    }

    static func credentialBytes(_ value: String, label: String) throws -> [UInt8] {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty, bytes.count <= maximumCredentialBytes else {
            throw ProtocolError.invalid("\(label) musí mít 1–16 bajtů UTF-8.")
        }
        return bytes
    }

    static func makeTarget(service: AwoxService, mac: String, meshID: String) throws -> AwoxTarget {
        let macParts = mac.split(separator: ":")
        guard macParts.count == 6,
              macParts.allSatisfy({ $0.count == 2 && UInt8($0, radix: 16) != nil }) else {
            throw ProtocolError.invalid("MAC musí mít formát AA:BB:CC:DD:EE:FF.")
        }
        guard !meshID.isEmpty, meshID.allSatisfy(\.isNumber),
              let address = UInt32(meshID), (1...65534).contains(address) else {
            throw ProtocolError.invalid("Mesh ID musí být celé číslo od 1 do 65534.")
        }
        return AwoxTarget(
            service: service,
            mac: macParts.compactMap { UInt8($0, radix: 16) },
            meshID: UInt16(address)
        )
    }

    static func makeLoginPacket(name: [UInt8], password: [UInt8], random: [UInt8]) throws -> [UInt8] {
        guard random.count == 8 else {
            throw ProtocolError.invalid("Přihlášení vyžaduje 8 náhodných bajtů.")
        }
        var combined = try combine(name: name, password: password)
        var loginKey = random + [UInt8](repeating: 0, count: 8)
        defer {
            wipe(&combined)
            wipe(&loginKey)
        }
        var proof = try encryptBlock(key: loginKey, block: combined)
        defer { wipe(&proof) }
        return [0x0c] + random + Array(proof.prefix(8))
    }

    static func makeSessionKey(
        name: [UInt8],
        password: [UInt8],
        random: [UInt8],
        reply: [UInt8]
    ) throws -> [UInt8] {
        if reply.first == 0x0e {
            throw ProtocolError.invalid("Světlo odmítlo přihlášení. Ověř mesh název, heslo a službu.")
        }
        guard random.count == 8, reply.count >= 9, reply.first == 0x0d else {
            throw ProtocolError.invalid("Světlo vrátilo neplatnou odpověď na přihlášení.")
        }
        var combined = try combine(name: name, password: password)
        var randoms = random + Array(reply[1..<9])
        defer {
            wipe(&combined)
            wipe(&randoms)
        }
        return try encryptBlock(key: combined, block: randoms)
    }

    static func makePowerPacket(
        key: [UInt8],
        target: AwoxTarget,
        isOn: Bool,
        sequence: UInt32
    ) throws -> [UInt8] {
        guard key.count == 16 else {
            throw ProtocolError.invalid("Chybí platný session klíč.")
        }
        if target.service == .zigbee {
            return try makeConnectZPacket(key: key, target: target, high: 6, low: 0, data: [isOn ? 1 : 0])
        }
        return try makeClassicPacket(key: key, target: target, opcode: 0xd0, data: [isOn ? 1 : 0], sequence: sequence)
    }

    static func decodeTelinkStatus(
        key: [UInt8], target: AwoxTarget, packet: [UInt8], readAt: Date = Date()
    ) throws -> TelinkLightState {
        guard target.service == .mesh, key.count == 16, target.mac.count == 6 else {
            throw ProtocolError.invalid("Odpověď stavu nemá očekávaný formát Telink.")
        }
        let (payload, checksumValid) = try decryptTelinkPayload(key: key, target: target, packet: packet)
        guard checksumValid else {
            throw ProtocolError.invalid("Kontrolní součet odpovědi stavu nesouhlasí.")
        }
        let address: UInt16
        let offset: Int
        switch payload[0] {
        case 0xdb:
            address = UInt16(packet[3]) | UInt16(packet[4]) << 8
            offset = 3
        case 0xdc:
            address = UInt16(payload[3]) | UInt16(payload[12]) << 8
            offset = 5
        default:
            throw ProtocolError.invalid("Odpověď Telink není stav světla.")
        }
        guard address == target.meshID else {
            throw ProtocolError.otherDevice(address)
        }
        if payload[0] == 0xdc && payload[4] == 0 {
            throw ProtocolError.offline
        }
        let mode = payload[offset]
        let white = payload[offset + 1]
        let temperature = payload[offset + 2]
        let color = payload[offset + 3]
        return TelinkLightState(
            isOn: mode & 1 == 1,
            mode: mode,
            whiteBrightness: white <= 127 ? Int((Double(white) * 100 / 127).rounded()) : nil,
            whiteTemperature: temperature <= 127 ? Int((Double(temperature) * 100 / 127).rounded()) : nil,
            colorBrightness: color <= 100 ? Int(color) : nil,
            red: payload[offset + 4], green: payload[offset + 5], blue: payload[offset + 6], readAt: readAt
        )
    }

    /// Decrypts a 20-byte Telink notification without interpreting it.
    static func decryptTelinkPayload(
        key: [UInt8], target: AwoxTarget, packet: [UInt8]
    ) throws -> (payload: [UInt8], checksumValid: Bool) {
        guard key.count == 16, target.mac.count == 6, packet.count == 20 else {
            throw ProtocolError.invalid("Odpověď stavu nemá očekávaný formát Telink (\(packet.count) B).")
        }
        let nonce = Array(target.mac.reversed().prefix(3)) + Array(packet.prefix(5))
        var counter = [UInt8](repeating: 0, count: 16)
        counter.replaceSubrange(1..<9, with: nonce)
        let stream = try encryptBlock(key: key, block: counter)
        let payload = zip(packet[7...], stream).map { $0.0 ^ $0.1 }

        var checkBase = [UInt8](repeating: 0, count: 16)
        checkBase.replaceSubrange(0..<8, with: nonce)
        checkBase[8] = UInt8(payload.count)
        var checkInput = try encryptBlock(key: key, block: checkBase)
        for index in payload.indices { checkInput[index] ^= payload[index] }
        let check = try encryptBlock(key: key, block: checkInput)
        return (payload, packet[5] == check[0] && packet[6] == check[1])
    }

    /// Without a destination the query goes to the target; ESPHome's AwoX hub uses broadcast 0xFFFF.
    static func makeTelinkStatusQueryPacket(
        key: [UInt8], target: AwoxTarget, sequence: UInt32, destination: UInt16? = nil
    ) throws -> [UInt8] {
        guard target.service == .mesh else {
            throw ProtocolError.invalid("Dotaz na stav vyžaduje Telink.")
        }
        let addressed = AwoxTarget(service: target.service, mac: target.mac, meshID: destination ?? target.meshID)
        return try makeClassicPacket(key: key, target: addressed, opcode: 0xda, data: [16], sequence: sequence)
    }

    /// Hex dump of a status packet after decryption, for on-device diagnostics.
    static func describeStatusPacket(key: [UInt8], target: AwoxTarget, packet: [UInt8]) -> String {
        let raw = hex(packet)
        do {
            if target.service == .mesh {
                let (payload, valid) = try decryptTelinkPayload(key: key, target: target, packet: packet)
                return "raw \(raw) | dešifr. \(hex(payload)) | MIC \(valid ? "OK" : "chyba")"
            }
            guard packet.count >= 17 else { return "raw \(raw)" }
            let block = try decryptBlock(key: key, block: Array(packet[1..<17]))
            return "raw \(raw) | dešifr. \(hex(block))"
        } catch {
            return "raw \(raw)"
        }
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func makeConnectZStatusQueryPacket(key: [UInt8], meshID: UInt16 = 0xffff) throws -> [UInt8] {
        guard key.count == 16 else {
            throw ProtocolError.invalid("Chybí platný session klíč.")
        }
        let body: [UInt8] = [3, 0x0a, UInt8(meshID & 0xff), UInt8(meshID >> 8)]
        var block = [UInt8](repeating: 0, count: 16)
        block[0] = crc8(body)
        block.replaceSubrange(1..<(body.count + 1), with: body)
        return [0x02] + (try encryptBlock(key: key, block: block))
    }

    static func decodeConnectZStatus(
        key: [UInt8], target: AwoxTarget, packet: [UInt8], readAt: Date = Date()
    ) throws -> ConnectZLightState {
        guard target.service == .zigbee, key.count == 16, packet.count >= 17,
              packet[0] == 0x80 || packet[0] == 0x82 else {
            throw ProtocolError.invalid("Odpověď stavu nemá očekávaný formát Connect.Z (\(packet.count) B).")
        }
        var block = try decryptBlock(key: key, block: Array(packet[1..<17]))
        var meshID = UInt16(block[1]) << 8 | UInt16(block[0])
        if meshID != target.meshID, packet.count >= 18 {
            // Tolerate one extra header byte before the encrypted block.
            let shifted = try decryptBlock(key: key, block: Array(packet[2..<18]))
            let shiftedID = UInt16(shifted[1]) << 8 | UInt16(shifted[0])
            if shiftedID == target.meshID {
                block = shifted
                meshID = shiftedID
            }
        }
        guard meshID == target.meshID else {
            throw ProtocolError.otherDevice(meshID)
        }
        let mode = block[12]
        let isColor = mode & 0x02 != 0
        let rawBrightness = Int(block[13])
        let brightness = (2...254).contains(rawBrightness)
            ? Int((Double(rawBrightness - 2) * 100 / 252).rounded()) : nil
        let rawMired = Int(block[14]) | (Int(block[15]) << 8)
        let mired = !isColor && connectZMiredRange.contains(rawMired) ? rawMired : nil
        let whiteTemperature = mired.map {
            Int((Double($0 - connectZMiredRange.lowerBound) * 100 /
                 Double(connectZMiredRange.upperBound - connectZMiredRange.lowerBound)).rounded())
        }
        let rgb: (UInt8, UInt8, UInt8)?
        if isColor {
            guard case .rgb(let red, let green, let blue) = try color(
                hue: Double(block[14]) / 254,
                saturation: Double(block[15]) / 254
            ) else {
                throw ProtocolError.invalid("Odpověď Connect.Z obsahuje neplatnou barvu.")
            }
            rgb = (red, green, blue)
        } else {
            rgb = nil
        }
        return ConnectZLightState(
            isOn: mode & 1 == 1,
            mode: mode,
            colorMode: isColor ? .color : .white,
            whiteBrightness: brightness,
            whiteTemperature: whiteTemperature,
            colorBrightness: brightness,
            red: rgb?.0,
            green: rgb?.1,
            blue: rgb?.2,
            mired: mired,
            readAt: readAt
        )
    }

    static func makeSettingPacket(
        key: [UInt8],
        target: AwoxTarget,
        setting: AwoxLightSetting,
        sequence: UInt32
    ) throws -> [UInt8] {
        guard key.count == 16 else {
            throw ProtocolError.invalid("Chybí platný session klíč.")
        }
        let opcode: UInt8
        let data: [UInt8]
        switch setting {
        case .whiteBrightness(let value):
            guard (1...100).contains(value) else { throw ProtocolError.invalid("Jas bílé musí být 1–100 %.") }
            opcode = 0xf1
            data = [UInt8((Double(value) * 127 / 100).rounded())]
        case .whiteTemperature(let value):
            guard (0...100).contains(value) else { throw ProtocolError.invalid("Teplota bílé musí být 0–100 %.") }
            opcode = 0xf0
            data = [UInt8((Double(value) * 127 / 100).rounded())]
        case .colorBrightness(let value):
            guard (10...100).contains(value) else { throw ProtocolError.invalid("Jas barvy musí být 10–100 %.") }
            opcode = 0xf2
            data = [UInt8(value)]
        case .rgb(let red, let green, let blue):
            opcode = 0xe2
            data = [4, red, green, blue]
        }
        if target.service == .mesh {
            return try makeClassicPacket(key: key, target: target, opcode: opcode, data: data, sequence: sequence)
        }
        switch setting {
        case .whiteBrightness(let value), .colorBrightness(let value):
            let brightness = UInt8(2 + (Double(value) * 252 / 100).rounded())
            return try makeConnectZPacket(key: key, target: target, high: 8, low: 0, data: [4, brightness, 2, 0, 0, 0, 0])
        case .whiteTemperature(let value):
            let mired = connectZMiredRange.lowerBound + Int(
                (Double(value) * Double(connectZMiredRange.upperBound - connectZMiredRange.lowerBound) / 100)
                    .rounded(.toNearestOrEven)
            )
            return try makeConnectZPacket(key: key, target: target, high: 0, low: 3, data: [
                10, UInt8(mired & 0xff), UInt8(mired >> 8), 2, 0
            ])
        case .rgb(let red, let green, let blue):
            let r = Double(red) / 255, g = Double(green) / 255, b = Double(blue) / 255
            let maximum = max(r, g, b), minimum = min(r, g, b), delta = maximum - minimum
            let lightness = (maximum + minimum) / 2
            let saturation = delta == 0 ? 0 : delta / (1 - abs(2 * lightness - 1))
            var hue: Double = 0
            if delta != 0 {
                if maximum == r { hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
                else if maximum == g { hue = (b - r) / delta + 2 }
                else { hue = (r - g) / delta + 4 }
                hue = (hue + 6).truncatingRemainder(dividingBy: 6)
            }
            return try makeConnectZPacket(key: key, target: target, high: 0, low: 3, data: [
                6, UInt8((hue * 254 / 6).rounded(.down)), UInt8((saturation * 254).rounded(.down)), 2, 0
            ])
        }
    }

    private static func makeConnectZPacket(
        key: [UInt8], target: AwoxTarget, high: UInt8, low: UInt8, data: [UInt8]
    ) throws -> [UInt8] {
        let body = [UInt8(data.count + 5), UInt8(target.meshID >> 8), UInt8(target.meshID & 0xff), 1, high, low] + data
        var plain = [UInt8](repeating: 0, count: 16)
        plain[0] = crc8(body)
        plain.replaceSubrange(1..<(body.count + 1), with: body)
        return [target.meshID >> 8 == 0x80 ? 1 : 0] + (try encryptBlock(key: key, block: plain))
    }

    private static func makeClassicPacket(
        key: [UInt8],
        target: AwoxTarget,
        opcode: UInt8,
        data: [UInt8],
        sequence: UInt32
    ) throws -> [UInt8] {
        guard (1...0x00ff_ffff).contains(sequence) else {
            throw ProtocolError.invalid("Pořadové číslo příkazu je mimo rozsah.")
        }
        let serial: [UInt8] = [
            UInt8(sequence & 0xff),
            UInt8((sequence >> 8) & 0xff),
            UInt8((sequence >> 16) & 0xff)
        ]
        let reversedMAC = Array(target.mac.reversed())
        var nonce = [UInt8](repeating: 0, count: 8)
        nonce.replaceSubrange(0..<4, with: reversedMAC.prefix(4))
        nonce[4] = 1
        nonce.replaceSubrange(5..<8, with: serial)

        var payload = [UInt8](repeating: 0, count: 15)
        payload.replaceSubrange(0..<5, with: [
            UInt8(target.meshID & 0xff),
            UInt8(target.meshID >> 8),
            opcode,
            0x60,
            1
        ])
        payload.replaceSubrange(5..<(5 + data.count), with: data)

        var checkBase = [UInt8](repeating: 0, count: 16)
        checkBase.replaceSubrange(0..<8, with: nonce)
        checkBase[8] = UInt8(payload.count)
        let firstCheck = try encryptBlock(key: key, block: checkBase)
        var checkInput = firstCheck
        for index in payload.indices { checkInput[index] ^= payload[index] }
        let check = try encryptBlock(key: key, block: checkInput)

        var counter = [UInt8](repeating: 0, count: 16)
        counter.replaceSubrange(1..<9, with: nonce)
        let stream = try encryptBlock(key: key, block: counter)
        var packet = serial + Array(check.prefix(2)) + [UInt8](repeating: 0, count: 15)
        for index in payload.indices { packet[5 + index] = payload[index] ^ stream[index] }
        return packet
    }

    private static func combine(name: [UInt8], password: [UInt8]) throws -> [UInt8] {
        guard name.count <= maximumCredentialBytes, password.count <= maximumCredentialBytes else {
            throw ProtocolError.invalid("Mesh název i heslo mohou mít nejvýše 16 bajtů.")
        }
        var combined = [UInt8](repeating: 0, count: 16)
        for index in 0..<name.count { combined[index] = name[index] }
        for index in 0..<password.count { combined[index] ^= password[index] }
        return combined
    }

    private static func crc8(_ bytes: [UInt8]) -> UInt8 {
        var crc: UInt8 = 0
        for byte in bytes {
            crc ^= byte
            for _ in 0..<8 {
                crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0x6c : 0)
            }
        }
        return crc
    }

    private static func wipe(_ bytes: inout [UInt8]) {
        for index in bytes.indices { bytes[index] = 0 }
    }

    private static func encryptBlock(key: [UInt8], block: [UInt8]) throws -> [UInt8] {
        try cryptBlock(operation: CCOperation(kCCEncrypt), key: key, block: block)
    }

    private static func decryptBlock(key: [UInt8], block: [UInt8]) throws -> [UInt8] {
        try cryptBlock(operation: CCOperation(kCCDecrypt), key: key, block: block)
    }

    private static func cryptBlock(
        operation: CCOperation, key: [UInt8], block: [UInt8]
    ) throws -> [UInt8] {
        guard key.count == 16, block.count == 16 else {
            throw ProtocolError.invalid("AES vyžaduje blok a klíč o délce 16 bajtů.")
        }
        var reversedKey = Array(key.reversed())
        var reversedBlock = Array(block.reversed())
        var output = [UInt8](repeating: 0, count: 32)
        defer {
            wipe(&reversedKey)
            wipe(&reversedBlock)
            wipe(&output)
        }
        var outputLength = 0
        let outputCapacity = output.count
        let inputLength = reversedBlock.count

        let status = reversedKey.withUnsafeBytes { keyBytes in
            reversedBlock.withUnsafeBytes { inputBytes in
                output.withUnsafeMutableBytes { outputBytes in
                    CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyBytes.baseAddress,
                        kCCKeySizeAES128,
                        nil,
                        inputBytes.baseAddress,
                        inputLength,
                        outputBytes.baseAddress,
                        outputCapacity,
                        &outputLength
                    )
                }
            }
        }
        guard status == kCCSuccess, outputLength == 16 else {
            throw ProtocolError.crypto(status)
        }
        return Array(output.prefix(16).reversed())
    }

    enum ProtocolError: LocalizedError {
        case invalid(String)
        case crypto(CCCryptorStatus)
        case offline
        case otherDevice(UInt16)

        var errorDescription: String? {
            switch self {
            case .invalid(let message):
                message
            case .crypto(let status):
                "Kryptografická operace mesh protokolu selhala (CommonCrypto \(status))."
            case .offline:
                "Světlo je v mesh odpovědi nedostupné."
            case .otherDevice(let address):
                "Odpověď stavu patří jinému mesh zařízení (adresa \(address))."
            }
        }
    }
}

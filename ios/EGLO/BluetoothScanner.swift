import Combine
@preconcurrency import CoreBluetooth
import Foundation

struct DiscoveredDevice: Identifiable {
    let identifier: UUID
    let peripheral: CBPeripheral
    var name: String
    var rssi: Int

    var id: UUID { identifier }
}

struct PairedLight {
    let light: ImportedLight
    let credential: ImportedCredential
    let peripheralID: UUID
}

enum LightCommand {
    case power(Bool)
    case setting(AwoxLightSetting)
}

@MainActor
protocol LightCommandSession: AnyObject {
    var isAuthenticated: Bool { get }
    func connectRemembered(_ pairing: PairedLight) async throws
    func setPower(_ isOn: Bool) async throws
    func setLight(_ setting: AwoxLightSetting) async throws
}

@MainActor
enum LightCommandRunner {
    static func send(_ command: LightCommand, using session: LightCommandSession, pairing: PairedLight?) async throws {
        if !session.isAuthenticated {
            guard let pairing else { throw BluetoothError.notAuthenticated }
            try await session.connectRemembered(pairing)
        }
        guard session.isAuthenticated else { throw BluetoothError.notAuthenticated }
        switch command {
        case .power(let isOn): try await session.setPower(isOn)
        case .setting(let setting): try await session.setLight(setting)
        }
    }
}

@MainActor
final class BluetoothScanner: NSObject, ObservableObject, LightCommandSession,
                              @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    @Published private(set) var devices: [DiscoveredDevice] = []
    @Published private(set) var status = "Kontroluji Bluetooth…"
    @Published private(set) var isScanning = false
    @Published private(set) var canScan = false
    @Published private(set) var isBusy = false
    @Published private(set) var isAuthenticated = false

    private let awoxService = CBUUID(string: "00010203-0405-0607-0809-0a0b0c0d1910")
    private let authUUID = CBUUID(string: "00010203-0405-0607-0809-0a0b0c0d1914")
    private let commandUUID = CBUUID(string: "00010203-0405-0607-0809-0a0b0c0d1912")
    private var central: CBCentralManager!
    private var selectedPeripheral: CBPeripheral?
    private var authCharacteristic: CBCharacteristic?
    private var commandCharacteristic: CBCharacteristic?
    private var target: AwoxTarget?
    private var sessionKey: [UInt8]?
    private var sequence: UInt32 = 0
    private var lastCommandTime: Date?

    private var connectionContinuation: CheckedContinuation<Void, Error>?
    private var serviceContinuation: CheckedContinuation<CBService, Error>?
    private var characteristicsContinuation: CheckedContinuation<(CBCharacteristic, CBCharacteristic), Error>?
    private var writeContinuation: CheckedContinuation<Void, Error>?
    private var readContinuation: CheckedContinuation<[UInt8], Error>?
    private var timeoutWorkItem: DispatchWorkItem?

    var iconName: String {
        canScan ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash"
    }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func startScanning() {
        guard central.state == .poweredOn else {
            status = "Zapni Bluetooth v Nastavení iPhonu."
            return
        }
        guard !isBusy, !isAuthenticated else {
            status = "Nejprve odpoj aktuální světlo."
            return
        }
        devices = []
        isScanning = true
        status = "Hledám blízká BLE zařízení…"
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false
        ])
    }

    func stopScanning() {
        central.stopScan()
        isScanning = false
        if central.state == .poweredOn {
            status = "Hledání zastaveno."
        }
    }

    func restoreDevice(_ identifier: UUID) -> Bool {
        guard central.state == .poweredOn,
              let peripheral = central.retrievePeripherals(withIdentifiers: [identifier]).first else { return false }
        if !devices.contains(where: { $0.id == identifier }) {
            devices.append(DiscoveredDevice(identifier: identifier, peripheral: peripheral,
                                            name: peripheral.name ?? "Uložené BLE zařízení", rssi: 0))
        }
        return true
    }

    func connectRemembered(_ pairing: PairedLight) async throws {
        guard !isBusy, !isAuthenticated else { throw BluetoothError.operationInProgress }
        let deadline = Date().addingTimeInterval(5)
        while central.state == .unknown || central.state == .resetting {
            guard Date() < deadline else { throw BluetoothError.bluetoothUnavailable }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard central.state == .poweredOn else { throw BluetoothError.bluetoothUnavailable }
        guard restoreDevice(pairing.peripheralID),
              let device = devices.first(where: { $0.id == pairing.peripheralID }) else {
            throw BluetoothError.rememberedDeviceUnavailable
        }
        try await connectAndAuthenticate(
            device: device, service: pairing.credential.service, mac: pairing.light.mac,
            meshID: String(pairing.light.meshID), meshName: pairing.credential.name,
            meshPassword: pairing.credential.password
        )
    }

    func connectAndAuthenticate(
        device: DiscoveredDevice,
        service: AwoxService,
        mac: String,
        meshID: String,
        meshName: String,
        meshPassword: String
    ) async throws {
        guard !isBusy, !isAuthenticated else {
            throw BluetoothError.operationInProgress
        }
        guard central.state == .poweredOn else {
            throw BluetoothError.bluetoothUnavailable
        }

        let destination = try AwoxMeshProtocol.makeTarget(service: service, mac: mac, meshID: meshID)
        var nameBytes = try AwoxMeshProtocol.credentialBytes(meshName, label: "Mesh název")
        var passwordBytes = try AwoxMeshProtocol.credentialBytes(meshPassword, label: "Mesh heslo")
        defer {
            for index in nameBytes.indices { nameBytes[index] = 0 }
            for index in passwordBytes.indices { passwordBytes[index] = 0 }
        }

        isBusy = true
        defer { isBusy = false }
        isScanning = false
        central.stopScan()
        status = "Připojuji se k \(device.name)…"
        selectedPeripheral = device.peripheral
        target = destination
        device.peripheral.delegate = self

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connectionContinuation = continuation
                armTimeout()
                central.connect(device.peripheral, options: nil)
            }

            let service = try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<CBService, Error>) in
                serviceContinuation = continuation
                armTimeout()
                device.peripheral.discoverServices([awoxService])
            }

            let characteristics = try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<(CBCharacteristic, CBCharacteristic), Error>) in
                characteristicsContinuation = continuation
                armTimeout()
                device.peripheral.discoverCharacteristics([authUUID, commandUUID], for: service)
            }
            authCharacteristic = characteristics.0
            commandCharacteristic = characteristics.1

            var random = (0..<8).map { _ in UInt8.random(in: .min ... .max) }
            let loginPacket = try AwoxMeshProtocol.makeLoginPacket(
                name: nameBytes,
                password: passwordBytes,
                random: random
            )
            _ = try await write(loginPacket, to: characteristics.0)

            var reply: [UInt8]?
            for _ in 0..<60 {
                let value = try await read(from: characteristics.0)
                if value.first == 0x0e || (value.first == 0x0d && value.count >= 9) {
                    reply = value
                    break
                }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            guard let reply else {
                throw BluetoothError.loginTimedOut
            }
            var key = try AwoxMeshProtocol.makeSessionKey(
                name: nameBytes,
                password: passwordBytes,
                random: random,
                reply: reply
            )
            for index in random.indices { random[index] = 0 }

            sessionKey = key
            for index in key.indices { key[index] = 0 }
            sequence = UInt32.random(in: 1...0x00ff_fffe)
            lastCommandTime = nil
            isAuthenticated = true
            status = "Mesh přihlášení přijato. Světlo připraveno; jeho stav není načten."
        } catch {
            tearDown()
            status = "Připojení nebo mesh přihlášení selhalo: \(error.localizedDescription)"
            throw error
        }
    }

    func setPower(_ isOn: Bool) async throws {
        try await sendCommand(label: isOn ? "Zapnutí" : "Vypnutí") { key, destination, sequence in
            try AwoxMeshProtocol.makePowerPacket(key: key, target: destination, isOn: isOn, sequence: sequence)
        }
    }

    func setLight(_ setting: AwoxLightSetting) async throws {
        try await sendCommand(label: "Nastavení světla") { key, destination, sequence in
            try AwoxMeshProtocol.makeSettingPacket(key: key, target: destination, setting: setting, sequence: sequence)
        }
    }

    private func sendCommand(
        label: String,
        makePacket: ([UInt8], AwoxTarget, UInt32) throws -> [UInt8]
    ) async throws {
        guard !isBusy, isAuthenticated, let key = sessionKey,
              let destination = target,
              let peripheral = selectedPeripheral,
              let characteristic = commandCharacteristic else {
            throw BluetoothError.notAuthenticated
        }
        guard sequence < 0x00ff_ffff else {
            throw BluetoothError.sequenceExhausted
        }
        let nextSequence = sequence + 1
        let packet = try makePacket(key, destination, nextSequence)

        isBusy = true
        defer { isBusy = false }
        do {
            if let lastCommandTime {
                let elapsed = Date().timeIntervalSince(lastCommandTime)
                if elapsed < 0.34 {
                    try await Task.sleep(nanoseconds: UInt64((0.34 - elapsed) * 1_000_000_000))
                }
            }
            guard isAuthenticated, peripheral.state == .connected else {
                throw BluetoothError.notAuthenticated
            }
            sequence = nextSequence
            let acknowledged = try await write(packet, to: characteristic)
            lastCommandTime = Date()
            let writeStatus = acknowledged ? "BLE zápis dokončen" : "odesláno bez BLE potvrzení"
            status = "\(label): \(writeStatus). Reakci zkontroluj pohledem."
        } catch {
            tearDown()
            status = "Příkaz selhal; mesh session byla ukončena: \(error.localizedDescription)"
            throw error
        }
    }

    func disconnect() {
        failPending(BluetoothError.disconnected)
        tearDown()
        status = "Odpojeno. Mesh session klíč byl odstraněn."
    }

    func showError(_ error: Error) {
        status = "Chyba: \(error.localizedDescription)"
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        canScan = central.state == .poweredOn
        switch central.state {
        case .poweredOn:
            status = "Bluetooth připraveno."
        case .poweredOff:
            isScanning = false
            status = "Bluetooth je vypnutý."
        case .unauthorized:
            isScanning = false
            status = "Povol Bluetooth aplikaci v Nastavení."
        case .unsupported:
            isScanning = false
            status = "Toto zařízení nepodporuje Bluetooth LE."
        case .resetting:
            isScanning = false
            status = "Bluetooth se obnovuje…"
        case .unknown:
            isScanning = false
            status = "Čekám na stav Bluetooth…"
        @unknown default:
            isScanning = false
            status = "Neznámý stav Bluetooth."
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let name = peripheral.name
            ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
            ?? "Neznámé BLE zařízení"
        let device = DiscoveredDevice(
            identifier: peripheral.identifier,
            peripheral: peripheral,
            name: name,
            rssi: RSSI.intValue
        )

        if let index = devices.firstIndex(where: { $0.identifier == peripheral.identifier }) {
            devices[index] = device
        } else {
            devices.append(device)
        }
        devices.sort { $0.rssi > $1.rssi }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == selectedPeripheral?.identifier else { return }
        complete(&connectionContinuation, with: .success(()))
        status = "BLE spojení navázáno; hledám AwoX GATT službu…"
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        guard peripheral.identifier == selectedPeripheral?.identifier else { return }
        complete(&connectionContinuation, with: .failure(error ?? BluetoothError.connectionFailed))
        tearDown()
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard peripheral.identifier == selectedPeripheral?.identifier else { return }
        failPending(error ?? BluetoothError.disconnected)
        tearDown()
        status = error.map { "BLE odpojeno: \($0.localizedDescription)" } ?? "BLE spojení bylo odpojeno."
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            complete(&serviceContinuation, with: .failure(error))
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == awoxService }) else {
            complete(&serviceContinuation, with: .failure(BluetoothError.serviceNotFound))
            return
        }
        complete(&serviceContinuation, with: .success(service))
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error {
            complete(&characteristicsContinuation, with: .failure(error))
            return
        }
        guard let auth = service.characteristics?.first(where: { $0.uuid == authUUID }),
              let command = service.characteristics?.first(where: { $0.uuid == commandUUID }),
              auth.properties.contains(.read),
              auth.properties.contains(.write) || auth.properties.contains(.writeWithoutResponse),
              command.properties.contains(.write) || command.properties.contains(.writeWithoutResponse) else {
            complete(&characteristicsContinuation, with: .failure(BluetoothError.characteristicsUnavailable))
            return
        }
        complete(&characteristicsContinuation, with: .success((auth, command)))
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            complete(&writeContinuation, with: .failure(error))
        } else {
            complete(&writeContinuation, with: .success(()))
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            complete(&readContinuation, with: .failure(error))
        } else if let value = characteristic.value {
            complete(&readContinuation, with: .success(Array(value)))
        } else {
            complete(&readContinuation, with: .failure(BluetoothError.emptyResponse))
        }
    }

    private func write(_ bytes: [UInt8], to characteristic: CBCharacteristic) async throws -> Bool {
        guard let peripheral = selectedPeripheral else { throw BluetoothError.disconnected }
        let data = Data(bytes)
        if characteristic.properties.contains(.write) {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                writeContinuation = continuation
                armTimeout()
                peripheral.writeValue(data, for: characteristic, type: .withResponse)
            }
            return true
        } else if characteristic.properties.contains(.writeWithoutResponse) {
            peripheral.writeValue(data, for: characteristic, type: .withoutResponse)
            return false
        } else {
            throw BluetoothError.characteristicsUnavailable
        }
    }

    private func read(from characteristic: CBCharacteristic) async throws -> [UInt8] {
        guard let peripheral = selectedPeripheral else { throw BluetoothError.disconnected }
        return try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<[UInt8], Error>) in
            readContinuation = continuation
            armTimeout()
            peripheral.readValue(for: characteristic)
        }
    }

    private func armTimeout() {
        timeoutWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.failPending(BluetoothError.operationTimedOut)
            self.tearDown()
            self.status = "Bluetooth operace překročila časový limit."
        }
        timeoutWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: item)
    }

    private func complete<T>(
        _ continuation: inout CheckedContinuation<T, Error>?,
        with result: Result<T, Error>
    ) {
        guard let pending = continuation else { return }
        continuation = nil
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        pending.resume(with: result)
    }

    private func failPending(_ error: Error) {
        complete(&connectionContinuation, with: .failure(error))
        complete(&serviceContinuation, with: .failure(error))
        complete(&characteristicsContinuation, with: .failure(error))
        complete(&writeContinuation, with: .failure(error))
        complete(&readContinuation, with: .failure(error))
    }

    private func tearDown() {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        if let peripheral = selectedPeripheral, peripheral.state != .disconnected {
            central.cancelPeripheralConnection(peripheral)
        }
        if var key = sessionKey {
            for index in key.indices { key[index] = 0 }
        }
        sessionKey = nil
        selectedPeripheral?.delegate = nil
        selectedPeripheral = nil
        authCharacteristic = nil
        commandCharacteristic = nil
        target = nil
        sequence = 0
        lastCommandTime = nil
        isAuthenticated = false
        isBusy = false
    }
}

private enum BluetoothError: LocalizedError {
    case bluetoothUnavailable
    case operationInProgress
    case connectionFailed
    case disconnected
    case serviceNotFound
    case characteristicsUnavailable
    case emptyResponse
    case loginTimedOut
    case operationTimedOut
    case notAuthenticated
    case rememberedDeviceUnavailable
    case sequenceExhausted

    var errorDescription: String? {
        switch self {
        case .bluetoothUnavailable: "Bluetooth není zapnutý nebo povolený."
        case .operationInProgress: "Jiná Bluetooth operace ještě probíhá."
        case .connectionFailed: "Nepodařilo se připojit k Bluetooth zařízení."
        case .disconnected: "Bluetooth spojení bylo přerušeno."
        case .serviceNotFound: "Na zařízení nebyla nalezena AwoX služba."
        case .characteristicsUnavailable: "Chybí potřebné AwoX GATT charakteristiky."
        case .emptyResponse: "Světlo vrátilo prázdnou odpověď."
        case .loginTimedOut: "Světlo nepotvrdilo mesh přihlášení včas."
        case .operationTimedOut: "Bluetooth operace překročila časový limit."
        case .notAuthenticated: "Nejprve se přihlas ke světlu."
        case .rememberedDeviceUnavailable: "Uložené BLE zařízení není dostupné. Zruš jeho přiřazení v seznamu světel a přiřaď ho znovu."
        case .sequenceExhausted: "Pořadové číslo vyčerpáno; odpoj a přihlas se znovu."
        }
    }
}

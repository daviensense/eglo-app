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
    case whiteBrightness(Int, temperature: Int, ensureWhite: Bool = true)
    case scene(LightScene)
    case activateScene(LightScene)

    var isBrightness: Bool {
        switch self {
        case .whiteBrightness, .setting(.whiteBrightness), .setting(.colorBrightness): return true
        default: return false
        }
    }

    func coalescingBrightness(with newer: LightCommand) -> LightCommand {
        if case .whiteBrightness(_, _, let previousEnsureWhite) = self,
           case .whiteBrightness(let value, let temperature, let ensureWhite) = newer {
            return .whiteBrightness(value, temperature: temperature, ensureWhite: previousEnsureWhite || ensureWhite)
        }
        return newer
    }
}

enum LightCommandTiming {
    static let minimumWriteInterval: TimeInterval = 0.34
}

struct LightStatusPolicy {
    static let quietInterval: TimeInterval = 1
    private var commandBatches = Set<UUID>()
    private(set) var refreshAt: TimeInterval?

    mutating func beginCommandBatch(_ id: UUID) {
        commandBatches.insert(id)
        refreshAt = nil
    }

    mutating func endCommandBatch(_ id: UUID, at time: TimeInterval) -> Bool {
        guard commandBatches.remove(id) != nil, commandBatches.isEmpty else { return false }
        refreshAt = time + Self.quietInterval
        return true
    }

    func acceptsReports(at time: TimeInterval) -> Bool {
        commandBatches.isEmpty && (refreshAt.map { time >= $0 } ?? true)
    }

    mutating func reset() {
        commandBatches.removeAll()
        refreshAt = nil
    }
}

@MainActor
final class LightCommandQueue: ObservableObject {
    let id = UUID()
    private typealias Entry = (command: LightCommand, action: @MainActor (LightCommand) async -> Void)
    private var pending: [Entry] = []
    private var idleActions: [@MainActor () -> Void] = []
    private var running = false
    private var nextBrightnessTime: TimeInterval = 0

    func cancelPending() {
        pending.removeAll()
    }

    func submit(_ command: LightCommand, onIdle: @escaping @MainActor () -> Void = {},
                action: @escaping @MainActor (LightCommand) async -> Void) {
        idleActions.append(onIdle)
        if command.isBrightness, let last = pending.last, last.command.isBrightness {
            pending[pending.count - 1] = (last.command.coalescingBrightness(with: command), action)
        } else {
            pending.append((command, action))
        }
        guard !running else { return }
        running = true
        Task {
            while !pending.isEmpty {
                if pending[0].command.isBrightness {
                    // Keep pending slider values replaceable until the next safe write.
                    let delay = nextBrightnessTime - ProcessInfo.processInfo.systemUptime
                    if delay > 0 {
                        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                                continuation.resume()
                            }
                        }
                        continue
                    }
                }
                let entry = pending.removeFirst()
                await entry.action(entry.command)
                nextBrightnessTime = ProcessInfo.processInfo.systemUptime + LightCommandTiming.minimumWriteInterval
            }
            running = false
            let actions = idleActions
            idleActions.removeAll()
            for action in actions { action() }
        }
    }
}

enum AwoXBLEPairingFilter {
    static func accepts(identifier: UUID, pairedPeripheralIDs: Set<UUID>) -> Bool {
        !pairedPeripheralIDs.contains(identifier)
    }
}

struct LightCommandOutcome {
    let lightName: String
    let error: String?
}

@MainActor
protocol LightCommandSession: AnyObject {
    var isAuthenticated: Bool { get }
    var commandedColorMode: LightColorMode? { get }
    var commandGeneration: Int { get }
    func ensureConnected(_ pairing: PairedLight, allowReconnect: Bool) async throws
    func setPower(_ isOn: Bool) async throws
    func setLight(_ setting: AwoxLightSetting) async throws
    func beginCommandBatch(_ id: UUID)
    func endCommandBatch(_ id: UUID)
    /// Stops waiting for a light that is still connecting; sessions that are already connected are unaffected.
    func abandonPendingConnection()
}

extension LightCommandSession {
    func abandonPendingConnection() {}
}

@MainActor
enum LightCommandRunner {
    static func send(
        _ command: LightCommand, using session: LightCommandSession, pairing: PairedLight?,
        allowReconnect: Bool = true, expectedGeneration: Int? = nil,
        gate: (@MainActor () async -> Void)? = nil
    ) async throws {
        let generation = expectedGeneration ?? session.commandGeneration
        guard session.commandGeneration == generation else { throw BluetoothError.appInBackground }
        let batchID = UUID()
        session.beginCommandBatch(batchID)
        defer { session.endCommandBatch(batchID) }
        if let pairing {
            try await session.ensureConnected(pairing, allowReconnect: allowReconnect)
        } else if !session.isAuthenticated {
            throw BluetoothError.notAuthenticated
        }
        guard session.commandGeneration == generation else { throw BluetoothError.appInBackground }
        guard session.isAuthenticated else { throw BluetoothError.notAuthenticated }
        if let gate {
            await gate()
            guard session.commandGeneration == generation else { throw BluetoothError.appInBackground }
            guard session.isAuthenticated else { throw BluetoothError.notAuthenticated }
        }
        session.beginCommandBatch(batchID)
        switch command {
        case .power(let isOn): try await session.setPower(isOn)
        case .setting(let setting): try await session.setLight(setting)
        case .whiteBrightness(let value, let temperature, let ensureWhite):
            guard let pairing else { throw BluetoothError.notAuthenticated }
            guard (1...100).contains(value), (0...100).contains(temperature) else {
                throw LibraryError.invalidResponse("Neplatný jas nebo teplota bílé.")
            }
            try await session.setLight(.whiteBrightness(value))
            let needsTemperature = pairing.credential.service == .zigbee
                ? (ensureWhite || session.commandedColorMode != .white)
                : (session.commandedColorMode == .color || (session.commandedColorMode == nil && ensureWhite))
            if needsTemperature {
                guard session.commandGeneration == generation, session.isAuthenticated else {
                    throw BluetoothError.appInBackground
                }
                try await session.setLight(.whiteTemperature(temperature))
            }
        case .scene(let scene), .activateScene(let scene):
            try scene.validate()
            if case .activateScene = command {
                try await session.setPower(true)
            }
            for setting in scene.settings {
                guard session.commandGeneration == generation, session.isAuthenticated else {
                    throw BluetoothError.appInBackground
                }
                try await session.setLight(setting)
            }
        }
    }

    /// With `synchronizedStart`, lights that become ready within `gather` seconds of the first one all receive
    /// the command at the same moment instead of lighting up one after another. Lights still connecting then
    /// get `stragglers` more seconds and are given up on afterwards.
    static func sendToAll(
        _ command: LightCommand,
        targets: [(name: String, pairing: PairedLight, session: LightCommandSession)],
        allowReconnect: Bool = true,
        synchronizedStart: (gather: TimeInterval, stragglers: TimeInterval)? = nil
    ) async -> [LightCommandOutcome] {
        let barrier = synchronizedStart.map { timing in
            StartBarrier(count: targets.count, gather: timing.gather, stragglers: timing.stragglers) {
                targets.forEach { $0.session.abandonPendingConnection() }
            }
        }
        return await withTaskGroup(of: LightCommandOutcome.self) { tasks in
            for (index, target) in targets.enumerated() {
                let generation = target.session.commandGeneration
                tasks.addTask { @MainActor in
                    var gate: (@MainActor () async -> Void)?
                    if let barrier { gate = { await barrier.arrive(index) } }
                    do {
                        try await send(command, using: target.session, pairing: target.pairing,
                                       allowReconnect: allowReconnect, expectedGeneration: generation, gate: gate)
                        return LightCommandOutcome(lightName: target.name, error: nil)
                    } catch {
                        barrier?.leave(index)
                        return LightCommandOutcome(lightName: target.name, error: error.localizedDescription)
                    }
                }
            }
            var outcomes: [LightCommandOutcome] = []
            for await outcome in tasks { outcomes.append(outcome) }
            barrier?.finish()
            return outcomes
        }
    }
}

struct LightDelivery {
    let deliveredToAll: Bool
    var deliveredToAny = false
    let message: String
}

/// Holds connected lights back until all are ready or the gather time since the first one has passed, then
/// lets late lights through immediately and gives up on lights still connecting after the straggler time.
@MainActor
final class StartBarrier {
    private let count: Int
    private let gather: TimeInterval
    private let stragglers: TimeInterval
    private let onGiveUp: () -> Void
    private var settled = Set<Int>()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var released = false
    private var timerStarted = false
    private var timer: Task<Void, Never>?

    init(count: Int, gather: TimeInterval, stragglers: TimeInterval, onGiveUp: @escaping () -> Void) {
        self.count = count
        self.gather = gather
        self.stragglers = stragglers
        self.onGiveUp = onGiveUp
    }

    func arrive(_ id: Int) async {
        guard !released else { return }
        settle(id)
        guard !released else { return }
        if !timerStarted {
            timerStarted = true
            timer = Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(nanoseconds: UInt64(self.gather * 1_000_000_000))
                guard !Task.isCancelled, !self.released else { return }
                self.release()
                try? await Task.sleep(nanoseconds: UInt64(self.stragglers * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self.onGiveUp()
            }
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Stops the timers; called when the run is over so a late give-up cannot affect a later run.
    func finish() {
        timer?.cancel()
        release()
    }

    func leave(_ id: Int) {
        guard !released else { return }
        settle(id)
    }

    private func settle(_ id: Int) {
        settled.insert(id)
        if settled.count >= count { release() }
    }

    private func release() {
        released = true
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }
}

@MainActor
final class LightSessionManager: ObservableObject {
    @Published private(set) var scanners: [String: BluetoothScanner] = [:]
    @Published private(set) var status = ""
    @Published private(set) var lightStatuses: [String: String] = [:]
    @Published private(set) var lightReadings: [String: LightReading] = [:]
    @Published private(set) var statusLogs: [String: [String]] = [:]
    private var scannerSubscriptions: [String: AnyCancellable] = [:]
    private var readingSubscriptions: [String: AnyCancellable] = [:]
    private var logSubscriptions: [String: AnyCancellable] = [:]
    private var isInBackground = false
    private var activeWork = 0

    static let shared = LightSessionManager()
    var onLightLost: ((String) -> Void)?

    /// Runs a command or automation pass without the app being in the foreground. Moves to the background
    /// requested meanwhile (for example by a scene change in a freshly launched process) wait until it ends.
    func runWithoutForeground<T>(_ body: () async -> T) async -> T {
        activeWork += 1
        applyBackground(false)
        let result = await body()
        activeWork -= 1
        if activeWork == 0, !AppActivity.isForeground { applyBackground(true) }
        return result
    }

    func setInBackground(_ background: Bool) {
        if background && activeWork > 0 { return }
        applyBackground(background)
    }

    private func applyBackground(_ background: Bool) {
        guard isInBackground != background else { return }
        isInBackground = background
        for scanner in scanners.values {
            scanner.setInBackground(background)
        }
        if background {
            status = "Aplikace je na pozadí; Bluetooth spojení se uvolňují."
        }
    }

    /// With `only`, lights outside the set that have no session yet are left alone, so a Siri or automation
    /// run does not start connecting to every paired light and compete for the Bluetooth radio.
    func synchronize(with library: LightLibrary, only: Set<String>? = nil) {
        let validIDs = Set(library.lights.map(\.id))
        var addedSession = false
        let removedIDs = scanners.keys.filter { !validIDs.contains($0) || library.peripheralIDs[$0] == nil }
        for lightID in removedIDs {
            scanners[lightID]?.disconnect()
            scanners.removeValue(forKey: lightID)
            scannerSubscriptions.removeValue(forKey: lightID)
            readingSubscriptions.removeValue(forKey: lightID)
            logSubscriptions.removeValue(forKey: lightID)
            lightStatuses.removeValue(forKey: lightID)
            lightReadings.removeValue(forKey: lightID)
            statusLogs.removeValue(forKey: lightID)
        }

        for light in library.lights {
            if let only, !only.contains(light.id), scanners[light.id] == nil { continue }
            guard let peripheralID = library.peripheralIDs[light.id],
                  let credentialID = library.credentialIDs[light.id],
                  let credential = library.credentials.first(where: { $0.id == credentialID }) else { continue }
            let pairing = PairedLight(light: light, credential: credential, peripheralID: peripheralID)
            let scanner: BluetoothScanner
            if let existing = scanners[light.id] {
                scanner = existing
            } else {
                scanner = BluetoothScanner()
                scanner.setInBackground(isInBackground)
                scanners[light.id] = scanner
                addedSession = true
                scanner.onPeripheralLost = { [weak self] in self?.onLightLost?(light.id) }
                scannerSubscriptions[light.id] = scanner.$status
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] value in
                        self?.lightStatuses[light.id] = value
                        self?.status = value
                    }
                readingSubscriptions[light.id] = scanner.$lightReading
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] value in
                        self?.lightReadings[light.id] = value
                    }
                logSubscriptions[light.id] = scanner.$statusLog
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] value in
                        self?.statusLogs[light.id] = value
                    }
            }
            scanner.remember(pairing)
        }
        if addedSession {
            status = "Připojuji spárovaná světla…"
        }
    }

    func scanner(for lightID: String) -> BluetoothScanner? {
        scanners[lightID]
    }

    func powerState(for lightID: String) -> Bool? {
        lightReadings[lightID]?.isOn
    }

    func refreshLightState(for lightID: String) async {
        guard let scanner = scanners[lightID] else {
            status = "Stav nelze načíst: světlo není spárované."
            return
        }
        await scanner.refreshLightState()
    }

    func send(
        _ command: LightCommand, to lightIDs: [String], library: LightLibrary,
        allowReconnect: Bool = true
    ) async -> String {
        await deliver(command, to: lightIDs, library: library, allowReconnect: allowReconnect).message
    }

    func deliver(
        _ command: LightCommand, to lightIDs: [String], library: LightLibrary,
        allowReconnect: Bool = true, synchronizedStart: (gather: TimeInterval, stragglers: TimeInterval)? = nil
    ) async -> LightDelivery {
        guard !isInBackground else {
            return LightDelivery(deliveredToAll: false, message: "Příkaz nelze odeslat, když je aplikace na pozadí.")
        }
        let uniqueIDs = Array(Set(lightIDs))
        let entries: [(String, PairedLight, BluetoothScanner)] = uniqueIDs.compactMap { lightID in
            guard let light = library.lights.first(where: { $0.id == lightID }),
                  let peripheralID = library.peripheralIDs[lightID],
                  let credentialID = library.credentialIDs[lightID],
                  let credential = library.credentials.first(where: { $0.id == credentialID }),
                  let scanner = scanners[lightID] else { return nil }
            return (light.title, PairedLight(light: light, credential: credential, peripheralID: peripheralID), scanner)
        }
        let missingCount = max(0, uniqueIDs.count - entries.count)
        guard !entries.isEmpty else {
            status = "Ve skupině není žádné spárované světlo."
            return LightDelivery(deliveredToAll: false, message: status)
        }

        let results = await LightCommandRunner.sendToAll(command, targets: entries.map {
            (name: $0.0, pairing: $0.1, session: $0.2)
        }, allowReconnect: allowReconnect, synchronizedStart: synchronizedStart)
        let succeeded = results.filter { $0.error == nil }.count
        let failures = results.compactMap { outcome in
            outcome.error.map { "\(outcome.lightName): \($0)" }
        }
        let unavailable = missingCount + failures.count
        if unavailable == 0 {
            status = "Příkaz odeslán \(succeeded) světlům. Reakci ověř pohledem."
        } else if succeeded > 0 {
            let detail = failures.isEmpty ? "" : " \(failures.joined(separator: "; "))."
            status = "Příkaz odeslán \(succeeded) z \(uniqueIDs.count) světel; \(unavailable) dalších není dostupných." + detail
        } else {
            status = "Příkaz se nepodařilo odeslat." +
                (failures.isEmpty ? "" : " \(failures.joined(separator: "; ")).")
        }
        return LightDelivery(deliveredToAll: unavailable == 0, deliveredToAny: succeeded > 0, message: status)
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
    @Published private(set) var lightReading: LightReading?
    @Published private(set) var statusLog: [String] = []
    private(set) var commandedColorMode: LightColorMode?
    private(set) var lastBLEConnectionAt: Date?
    var onPeripheralLost: (() -> Void)?

    private let awoxService = CBUUID(string: "00010203-0405-0607-0809-0a0b0c0d1910")
    private let authUUID = CBUUID(string: "00010203-0405-0607-0809-0a0b0c0d1914")
    private let commandUUID = CBUUID(string: "00010203-0405-0607-0809-0a0b0c0d1912")
    private let statusUUID = CBUUID(string: "00010203-0405-0607-0809-0a0b0c0d1911")
    private var central: CBCentralManager!
    private var selectedPeripheral: CBPeripheral?
    private var authCharacteristic: CBCharacteristic?
    private var commandCharacteristic: CBCharacteristic?
    private var statusCharacteristic: CBCharacteristic?
    private var target: AwoxTarget?
    private var sessionKey: [UInt8]?
    private var sequence: UInt32 = 0
    private var lastCommandTime: Date?
    private var excludedPeripheralIDs = Set<UUID>()
    private var rememberedPairing: PairedLight?
    private var reconnectWorkItem: DispatchWorkItem?
    private var autoConnectAttemptInProgress = false
    private(set) var isInBackground = false
    private var backgroundGeneration = 0
    var commandGeneration: Int { backgroundGeneration }

    private var connectionContinuation: CheckedContinuation<Void, Error>?
    private var serviceContinuation: CheckedContinuation<CBService, Error>?
    private var characteristicsContinuation: CheckedContinuation<(CBCharacteristic, CBCharacteristic), Error>?
    private var writeContinuation: CheckedContinuation<Void, Error>?
    private var readContinuation: CheckedContinuation<[UInt8], Error>?
    private var statusContinuation: CheckedContinuation<[UInt8], Error>?
    private var statusReadingsReceived = 0
    private var statusTimeout: DispatchWorkItem?
    private var statusRefreshTask: Task<Void, Never>?
    private var activeStatusRequest: UUID?
    private var statusRefreshScheduleID: UUID?
    private var statusOperationRequest: UUID?
    private var statusPolicy = LightStatusPolicy()
    private var connectionGeneration = 0
    private var timeoutWorkItem: DispatchWorkItem?
    private var urgentConnect = false
    private var abandonConnectionWait = false

    var iconName: String {
        canScan ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash"
    }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func setExcludedPeripheralIDs(_ identifiers: Set<UUID>) {
        excludedPeripheralIDs = identifiers
    }

    func setInBackground(_ background: Bool) {
        guard isInBackground != background else { return }
        isInBackground = background
        if background {
            backgroundGeneration += 1
            reconnectWorkItem?.cancel()
            reconnectWorkItem = nil
            central.stopScan()
            isScanning = false
            failPending(BluetoothError.appInBackground)
            tearDown()
            status = "Aplikace je na pozadí; Bluetooth spojení se uvolňuje."
        } else {
            startAutoReconnect()
        }
    }

    func startScanning() {
        guard !isInBackground else {
            status = BluetoothError.appInBackground.localizedDescription
            return
        }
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

    func remember(_ pairing: PairedLight) {
        let changed = rememberedPairing.map {
            $0.peripheralID != pairing.peripheralID ||
            $0.credential.service != pairing.credential.service ||
            $0.credential.name != pairing.credential.name ||
            $0.credential.password != pairing.credential.password ||
            $0.light.mac != pairing.light.mac ||
            $0.light.meshID != pairing.light.meshID
        } ?? true
        rememberedPairing = pairing
        reconnectWorkItem?.cancel()
        if changed, isAuthenticated {
            tearDown()
        }
        startAutoReconnect()
    }

    func ensureConnected(_ pairing: PairedLight, allowReconnect: Bool) async throws {
        let generation = backgroundGeneration
        func checkForeground() throws {
            guard !isInBackground, generation == backgroundGeneration else {
                throw BluetoothError.appInBackground
            }
        }
        try checkForeground()
        if !allowReconnect {
            for _ in 0..<300 {
                try checkForeground()
                guard isAuthenticated else { throw BluetoothError.rememberedDeviceUnavailable }
                if !isBusy { return }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            throw BluetoothError.operationInProgress
        }
        remember(pairing)
        // A command is waiting, so a hung connection attempt is abandoned and retried sooner.
        urgentConnect = true
        abandonConnectionWait = false
        defer { urgentConnect = false }
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            try checkForeground()
            if isAuthenticated && !isBusy { return }
            if abandonConnectionWait && !isAuthenticated {
                abandonConnectionWait = false
                throw BluetoothError.rememberedDeviceUnavailable
            }
            if !isAuthenticated && !isScanning && !isBusy { startAutoReconnect() }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw BluetoothError.rememberedDeviceUnavailable
    }

    func abandonPendingConnection() {
        if !isAuthenticated { abandonConnectionWait = true }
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

    private func authenticate(_ device: DiscoveredDevice, pairing: PairedLight) async throws {
        try await connectAndAuthenticate(
            device: device, service: pairing.credential.service, mac: pairing.light.mac,
            meshID: String(pairing.light.meshID), meshName: pairing.credential.name,
            meshPassword: pairing.credential.password
        )
    }

    private func startAutoReconnect() {
        guard !isInBackground, let pairing = rememberedPairing, !isAuthenticated, !isBusy,
              !autoConnectAttemptInProgress, central.state == .poweredOn else { return }
        if restoreDevice(pairing.peripheralID),
           let device = devices.first(where: { $0.id == pairing.peripheralID }) {
            central.stopScan()
            isScanning = false
            autoConnectAttemptInProgress = true
            reconnectWorkItem?.cancel()
            let generation = backgroundGeneration
            Task {
                defer {
                    autoConnectAttemptInProgress = false
                    if generation != backgroundGeneration { startAutoReconnect() }
                }
                do {
                    guard generation == backgroundGeneration, !isInBackground else {
                        throw BluetoothError.appInBackground
                    }
                    try await authenticate(device, pairing: pairing)
                } catch {
                    if generation == backgroundGeneration { scheduleReconnect() }
                }
            }
        } else if !isScanning {
            isScanning = true
            status = "Hledám spárované světlo \(pairing.light.title)…"
            // iOS delivers no results for an unfiltered scan outside the foreground.
            central.scanForPeripherals(withServices: AppActivity.isForeground ? nil : [awoxService], options: [
                CBCentralManagerScanOptionAllowDuplicatesKey: false
            ])
        }
    }

    private func scheduleReconnect() {
        guard !isInBackground, rememberedPairing != nil else { return }
        reconnectWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.startAutoReconnect() }
        reconnectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: item)
    }

    func connectAndAuthenticate(
        device: DiscoveredDevice,
        service: AwoxService,
        mac: String,
        meshID: String,
        meshName: String,
        meshPassword: String
    ) async throws {
        guard !isInBackground else { throw BluetoothError.appInBackground }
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

        let generation = connectionGeneration
        func checkConnection() throws {
            guard connectionGeneration == generation, !isInBackground else {
                throw BluetoothError.appInBackground
            }
        }
        isBusy = true
        defer { if connectionGeneration == generation { isBusy = false } }
        isScanning = false
        central.stopScan()
        status = "Připojuji se k \(device.name)…"
        selectedPeripheral = device.peripheral
        target = destination
        device.peripheral.delegate = self

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connectionContinuation = continuation
                armTimeout(seconds: urgentConnect ? 5 : 12)
                central.connect(device.peripheral, options: nil)
            }
            try checkConnection()

            let service = try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<CBService, Error>) in
                serviceContinuation = continuation
                armTimeout()
                device.peripheral.discoverServices([awoxService])
            }
            try checkConnection()

            let characteristics = try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<(CBCharacteristic, CBCharacteristic), Error>) in
                characteristicsContinuation = continuation
                armTimeout()
                device.peripheral.discoverCharacteristics([authUUID, commandUUID, statusUUID], for: service)
            }
            try checkConnection()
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
            for _ in 0..<150 {
                try checkConnection()
                let value = try await read(from: characteristics.0)
                try checkConnection()
                if value.first == 0x0e || (value.first == 0x0d && value.count >= 9) {
                    reply = value
                    break
                }
                try await Task.sleep(nanoseconds: 100_000_000)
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
            logStatus("Přihlášeno: \(destination.service.title), mesh ID \(destination.meshID)")
            status = "Přihlášení přijato. Načítám stav světla…"
            scheduleStatusRead()
        } catch {
            if connectionGeneration == generation {
                tearDown()
                status = "Připojení nebo mesh přihlášení selhalo: \(error.localizedDescription)"
                scheduleReconnect()
            }
            throw error
        }
    }

    func setPower(_ isOn: Bool) async throws {
        try await sendCommand(label: isOn ? "Zapnutí" : "Vypnutí") { key, destination, sequence in
            try AwoxMeshProtocol.makePowerPacket(key: key, target: destination, isOn: isOn, sequence: sequence)
        }
    }

    func setLight(_ setting: AwoxLightSetting) async throws {
        let generation = backgroundGeneration
        try await sendCommand(label: "Nastavení světla") { key, destination, sequence in
            try AwoxMeshProtocol.makeSettingPacket(key: key, target: destination, setting: setting, sequence: sequence)
        }
        guard generation == backgroundGeneration, !isInBackground else {
            throw BluetoothError.appInBackground
        }
        switch setting {
        case .whiteTemperature: commandedColorMode = .white
        case .rgb: commandedColorMode = .color
        default: break
        }
    }

    private func sendCommand(
        label: String,
        makePacket: ([UInt8], AwoxTarget, UInt32) throws -> [UInt8]
    ) async throws {
        let generation = connectionGeneration
        cancelStatusRead()
        // An already submitted GATT write must finish before its continuation can be reused.
        while statusOperationRequest != nil, connectionGeneration == generation {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard connectionGeneration == generation else { throw BluetoothError.disconnected }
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

        lightReading = nil
        isBusy = true
        defer { if connectionGeneration == generation { isBusy = false } }
        do {
            if let lastCommandTime {
                let elapsed = Date().timeIntervalSince(lastCommandTime)
                if elapsed < LightCommandTiming.minimumWriteInterval {
                    try await Task.sleep(nanoseconds: UInt64((LightCommandTiming.minimumWriteInterval - elapsed) * 1_000_000_000))
                }
            }
            guard connectionGeneration == generation, !isInBackground,
                  isAuthenticated, peripheral.state == .connected else {
                throw BluetoothError.notAuthenticated
            }
            sequence = nextSequence
            let acknowledged = try await write(packet, to: characteristic)
            guard connectionGeneration == generation, !isInBackground else {
                throw BluetoothError.appInBackground
            }
            lastCommandTime = Date()
            let writeStatus = acknowledged ? "BLE zápis dokončen" : "odesláno bez BLE potvrzení"
            status = "\(label): \(writeStatus). Reakci zkontroluj pohledem."
        } catch {
            if connectionGeneration == generation {
                tearDown()
                status = "Příkaz selhal; mesh session byla ukončena: \(error.localizedDescription)"
            }
            throw error
        }
    }

    func disconnect() {
        rememberedPairing = nil
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        central.stopScan()
        isScanning = false
        failPending(BluetoothError.disconnected)
        tearDown()
        status = "Odpojeno. Mesh session klíč byl odstraněn."
    }

    func showError(_ error: Error) {
        status = "Chyba: \(error.localizedDescription)"
    }

    func beginCommandBatch(_ id: UUID) {
        statusPolicy.beginCommandBatch(id)
        cancelStatusRead()
    }

    func endCommandBatch(_ id: UUID) {
        guard statusPolicy.endCommandBatch(id, at: ProcessInfo.processInfo.systemUptime),
              isAuthenticated, !isInBackground else { return }
        scheduleStatusRead(delay: LightStatusPolicy.quietInterval)
    }

    private func cancelStatusRead() {
        statusRefreshTask?.cancel()
        statusRefreshTask = nil
        statusRefreshScheduleID = nil
        activeStatusRequest = nil
        if let pending = statusContinuation {
            statusContinuation = nil
            statusTimeout?.cancel()
            statusTimeout = nil
            pending.resume(throwing: CancellationError())
        }
    }

    private func scheduleStatusRead(delay: TimeInterval = 0.5) {
        statusRefreshTask?.cancel()
        let scheduleID = UUID()
        statusRefreshScheduleID = scheduleID
        statusRefreshTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            catch { return }
            guard let self, self.statusRefreshScheduleID == scheduleID, !Task.isCancelled else { return }
            defer {
                if self.statusRefreshScheduleID == scheduleID {
                    self.statusRefreshTask = nil
                    self.statusRefreshScheduleID = nil
                }
            }
            await self.readLightState()
        }
    }

    func refreshLightState() async {
        cancelStatusRead()
        await readLightState()
    }

    private func readLightState() async {
        guard isAuthenticated, let target, let key = sessionKey,
              let peripheral = selectedPeripheral else {
            lightReading = nil
            status = "Stav nelze načíst: světlo není připojeno."
            return
        }
        guard !isBusy else {
            status = "Stav nelze načíst během jiné Bluetooth operace."
            return
        }
        guard statusPolicy.acceptsReports(at: ProcessInfo.processInfo.systemUptime) else {
            status = "Stav se načte po dokončení ovládání světla."
            logStatus("Čtení stavu odloženo; přednost mají příkazy.")
            return
        }
        guard let characteristic = statusCharacteristic else {
            lightReading = nil
            status = "Světlo nemá charakteristiku stavu 1911."
            logStatus("1911 nenalezena; stav nelze číst.")
            return
        }
        guard let commandCharacteristic else {
            status = "Chybí BLE charakteristika pro dotaz na stav."
            return
        }
        let generation = connectionGeneration
        let receivedBefore = statusReadingsReceived
        let request = UUID()
        activeStatusRequest = request
        defer { if activeStatusRequest == request { activeStatusRequest = nil } }
        isBusy = true
        statusOperationRequest = request
        defer { if statusOperationRequest == request { statusOperationRequest = nil } }
        var holdsBusy = true
        defer { if holdsBusy && connectionGeneration == generation { isBusy = false } }
        do {
            if (characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate)) &&
                !characteristic.isNotifying {
                peripheral.setNotifyValue(true, for: characteristic)
            }
            // Both reference clients write 0x01 to 1911 to enable mesh status reports.
            if characteristic.properties.contains(.write) || characteristic.properties.contains(.writeWithoutResponse) {
                try await waitForWriteGap(generation: generation, peripheral: peripheral, request: request)
                guard activeStatusRequest == request, !Task.isCancelled else { return }
                do {
                    _ = try await write([1], to: characteristic)
                    logStatus("1911 ← 01 (zapnutí hlášení stavu)")
                } catch {
                    guard connectionGeneration == generation else { throw error }
                    logStatus("Zápis 01 do 1911 selhal: \(error.localizedDescription)")
                }
                lastCommandTime = Date()
            }
            guard activeStatusRequest == request, !Task.isCancelled else { return }
            try await waitForWriteGap(generation: generation, peripheral: peripheral, request: request)
            guard activeStatusRequest == request, !Task.isCancelled else { return }
            let query: [UInt8]
            if target.service == .mesh {
                guard sequence < 0x00ff_ffff else { throw BluetoothError.sequenceExhausted }
                sequence += 1
                query = try AwoxMeshProtocol.makeTelinkStatusQueryPacket(
                    key: key, target: target, sequence: sequence, destination: 0xffff
                )
                logStatus("1912 ← dotaz 0xDA (broadcast)")
            } else {
                query = try AwoxMeshProtocol.makeConnectZStatusQueryPacket(key: key)
                logStatus("1912 ← dotaz 0x0A (broadcast)")
            }
            status = "Čekám na odpověď stavu světla…"
            _ = try await write(query, to: commandCharacteristic)
            lastCommandTime = Date()
            guard activeStatusRequest == request, !Task.isCancelled else { return }
            holdsBusy = false
            isBusy = false
            statusOperationRequest = nil

            // Notifications are delivered through didUpdateValueFor; commands may run meanwhile.
            for _ in 0..<30 {
                try await Task.sleep(nanoseconds: 100_000_000)
                guard connectionGeneration == generation, isAuthenticated, activeStatusRequest == request else { return }
                if statusReadingsReceived != receivedBefore { return }
            }

            if characteristic.properties.contains(.read) && !isBusy && statusContinuation == nil {
                isBusy = true
                holdsBusy = true
                statusOperationRequest = request
                logStatus("Notifikace nepřišla; čtu 1911 přímo.")
                let packet = try await readStatus(from: peripheral, characteristic: characteristic)
                guard connectionGeneration == generation, isAuthenticated, activeStatusRequest == request else { return }
                applyStatusPacket(packet, source: "čtení")
                if statusReadingsReceived != receivedBefore { return }
            }
            guard connectionGeneration == generation, isAuthenticated, activeStatusRequest == request else { return }
            lightReading = nil
            status = "Světlo nevrátilo použitelný stav. Podrobnosti jsou v diagnostice stavu."
            logStatus("Bez platné odpovědi stavu (1911: \(propertyDescription(characteristic)), " +
                      "notifikace \(characteristic.isNotifying ? "zapnuté" : "vypnuté")).")
        } catch {
            guard connectionGeneration == generation, activeStatusRequest == request, !Task.isCancelled else { return }
            lightReading = nil
            status = "Stav světla nelze načíst: \(error.localizedDescription)"
            logStatus("Chyba čtení stavu: \(error.localizedDescription)")
        }
    }

    private func waitForWriteGap(generation: Int, peripheral: CBPeripheral, request: UUID) async throws {
        if let lastCommandTime {
            while Date().timeIntervalSince(lastCommandTime) < LightCommandTiming.minimumWriteInterval {
                guard activeStatusRequest == request, !Task.isCancelled else { throw CancellationError() }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        guard activeStatusRequest == request, !Task.isCancelled else { throw CancellationError() }
        guard connectionGeneration == generation, isAuthenticated, peripheral.state == .connected else {
            throw BluetoothError.disconnected
        }
    }

    private func applyStatusPacket(_ packet: [UInt8], source: String) {
        guard isAuthenticated, let key = sessionKey, let target else { return }
        guard statusPolicy.acceptsReports(at: ProcessInfo.processInfo.systemUptime) else {
            logStatus("Stav (\(source)) ignorován během ovládání nebo ustalování světla.")
            return
        }
        do {
            let reading: LightReading
            if target.service == .mesh {
                reading = try AwoxMeshProtocol.decodeTelinkStatus(key: key, target: target, packet: packet).reading
            } else {
                reading = try AwoxMeshProtocol.decodeConnectZStatus(key: key, target: target, packet: packet).reading
            }
            lightReading = reading
            commandedColorMode = reading.colorMode
            statusReadingsReceived += 1
            status = "Stav světla načten."
            logStatus("Stav (\(source)): \(reading.isOn ? "zapnuto" : "vypnuto"), " +
                      "jas bílé \(reading.whiteBrightness.map(String.init) ?? "–") %, " +
                      "barva \(reading.colorBrightness.map(String.init) ?? "–") %")
        } catch AwoxMeshProtocol.ProtocolError.offline {
            lightReading = nil
            statusReadingsReceived += 1
            status = "Světlo je v mesh odpovědi nedostupné."
            logStatus("Stav (\(source)): světlo hlášeno jako offline.")
        } catch {
            // Mesh reports for other devices are expected; keep them only in diagnostics.
            logStatus("1911 \(source), \(packet.count) B: \(error.localizedDescription) " +
                      AwoxMeshProtocol.describeStatusPacket(key: key, target: target, packet: packet))
        }
    }

    private func readStatus(
        from peripheral: CBPeripheral, characteristic: CBCharacteristic
    ) async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { continuation in
            statusContinuation = continuation
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, let pending = self.statusContinuation else { return }
                self.statusContinuation = nil
                self.statusTimeout = nil
                pending.resume(throwing: BluetoothError.operationTimedOut)
            }
            statusTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: timeout)
            peripheral.readValue(for: characteristic)
        }
    }

    private func logStatus(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        statusLog.append("\(formatter.string(from: Date())) \(message)")
        if statusLog.count > 40 { statusLog.removeFirst(statusLog.count - 40) }
    }

    private func propertyDescription(_ characteristic: CBCharacteristic) -> String {
        let names: [(CBCharacteristicProperties, String)] = [
            (.read, "read"), (.write, "write"), (.writeWithoutResponse, "writeNoResp"),
            (.notify, "notify"), (.indicate, "indicate")
        ]
        let present = names.filter { characteristic.properties.contains($0.0) }.map(\.1)
        return present.isEmpty ? "žádné" : present.joined(separator: " ")
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        canScan = central.state == .poweredOn
        if central.state != .poweredOn {
            lightReading = nil
        }
        switch central.state {
        case .poweredOn:
            status = "Bluetooth připraveno."
            startAutoReconnect()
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
        guard !isInBackground, isScanning else { return }
        let name = peripheral.name
            ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
            ?? "Neznámé BLE zařízení"
        if let pairing = rememberedPairing {
            guard peripheral.identifier == pairing.peripheralID else { return }
            central.stopScan()
            isScanning = false
            let device = DiscoveredDevice(identifier: peripheral.identifier, peripheral: peripheral,
                                          name: name, rssi: RSSI.intValue)
            devices.append(device)
            autoConnectAttemptInProgress = true
            let generation = backgroundGeneration
            Task {
                defer {
                    autoConnectAttemptInProgress = false
                    if generation != backgroundGeneration { startAutoReconnect() }
                }
                do {
                    guard generation == backgroundGeneration, !isInBackground else {
                        throw BluetoothError.appInBackground
                    }
                    try await authenticate(device, pairing: pairing)
                } catch {
                    if generation == backgroundGeneration { scheduleReconnect() }
                }
            }
            return
        }
        guard AwoXBLEPairingFilter.accepts(
            identifier: peripheral.identifier,
            pairedPeripheralIDs: excludedPeripheralIDs
        ) else { return }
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
        lastBLEConnectionAt = Date()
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
                onPeripheralLost?()
        scheduleReconnect()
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
        statusCharacteristic = service.characteristics?.first(where: { $0.uuid == statusUUID })
        if let status = statusCharacteristic {
            logStatus("1911 vlastnosti: \(propertyDescription(status))")
            peripheral.discoverDescriptors(for: status)
            // The Telink iOS SDK subscribes as soon as the characteristic is discovered.
            if status.properties.contains(.notify) || status.properties.contains(.indicate) {
                peripheral.setNotifyValue(true, for: status)
            }
        } else {
            logStatus("1911 nebyla nalezena.")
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

    func peripheral(_ peripheral: CBPeripheral, didDiscoverDescriptorsFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === selectedPeripheral, characteristic.uuid == statusUUID else { return }
        if let error {
            logStatus("Deskriptory 1911: chyba \(error.localizedDescription)")
            return
        }
        let cccd = CBUUID(string: CBUUIDClientCharacteristicConfigurationString)
        let hasCCCD = characteristic.descriptors?.contains { $0.uuid == cccd } == true
        logStatus("Deskriptory 1911: \(characteristic.descriptors?.count ?? 0), CCCD \(hasCCCD ? "ano" : "ne")")
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?
    ) {
        guard peripheral === selectedPeripheral, characteristic.uuid == statusUUID else { return }
        if let error {
            logStatus("Odběr notifikací 1911 selhal: \(error.localizedDescription)")
        } else {
            logStatus("Notifikace 1911 \(characteristic.isNotifying ? "zapnuté" : "vypnuté")")
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard peripheral === selectedPeripheral else { return }
        if characteristic.uuid == statusUUID {
            if let pending = statusContinuation {
                statusContinuation = nil
                statusTimeout?.cancel()
                statusTimeout = nil
                if let error {
                    pending.resume(throwing: error)
                } else if let value = characteristic.value {
                    pending.resume(returning: Array(value))
                } else {
                    pending.resume(throwing: BluetoothError.emptyResponse)
                }
            } else if let error {
                logStatus("Notifikace 1911 s chybou: \(error.localizedDescription)")
            } else if let value = characteristic.value {
                applyStatusPacket(Array(value), source: "notifikace")
            }
            return
        }
        guard characteristic.uuid == authUUID else { return }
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

    private func armTimeout(seconds: TimeInterval = 12) {
        timeoutWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.failPending(BluetoothError.operationTimedOut)
            self.tearDown()
            self.status = "Bluetooth operace překročila časový limit."
        }
        timeoutWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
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
        if let pending = statusContinuation {
            statusContinuation = nil
            statusTimeout?.cancel()
            statusTimeout = nil
            pending.resume(throwing: error)
        }
        complete(&connectionContinuation, with: .failure(error))
        complete(&serviceContinuation, with: .failure(error))
        complete(&characteristicsContinuation, with: .failure(error))
        complete(&writeContinuation, with: .failure(error))
        complete(&readContinuation, with: .failure(error))
    }

    private func tearDown() {
        connectionGeneration += 1
        cancelStatusRead()
        statusPolicy.reset()
        statusOperationRequest = nil
        failPending(BluetoothError.disconnected)
        statusTimeout?.cancel()
        statusTimeout = nil
        lightReading = nil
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
        statusCharacteristic = nil
        target = nil
        sequence = 0
        lastCommandTime = nil
        commandedColorMode = nil
        isAuthenticated = false
        isBusy = false
    }
}

private enum BluetoothError: LocalizedError {
    case appInBackground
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
        case .appInBackground: "Bluetooth je odpojený, protože aplikace je na pozadí."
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

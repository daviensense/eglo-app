@preconcurrency import BackgroundTasks
@preconcurrency import CoreBluetooth
import Foundation
import os
import UIKit

/// Wakes the app when a remembered light becomes reachable (for example when it is switched on).
/// It only keeps a pending connection request and releases it before the normal session connects.
@MainActor
final class AutomationWatcher: NSObject, @preconcurrency CBCentralManagerDelegate {
    var onAppeared: ((UUID) -> Void)?
    private var central: CBCentralManager?
    private var wanted: Set<UUID> = []
    private var pending: [UUID: CBPeripheral] = [:]

    func watch(_ ids: Set<UUID>) {
        wanted = ids
        for id in Array(pending.keys) where !ids.contains(id) {
            if let peripheral = pending.removeValue(forKey: id) { central?.cancelPeripheralConnection(peripheral) }
        }
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main, options: [
                CBCentralManagerOptionRestoreIdentifierKey: "cz.eglo.lights.automation"
            ])
        } else {
            connectPending()
        }
    }

    func stop() {
        wanted = []
        for peripheral in pending.values { central?.cancelPeripheralConnection(peripheral) }
        pending = [:]
    }

    private func connectPending() {
        guard let central, central.state == .poweredOn else { return }
        for id in wanted where pending[id] == nil {
            guard let peripheral = central.retrievePeripherals(withIdentifiers: [id]).first else { continue }
            pending[id] = peripheral
            central.connect(peripheral, options: nil)
        }
    }

    private func appeared(_ peripheral: CBPeripheral, on central: CBCentralManager) {
        central.cancelPeripheralConnection(peripheral)
        pending[peripheral.identifier] = nil
        if wanted.remove(peripheral.identifier) != nil { onAppeared?(peripheral.identifier) }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        connectPending()
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        for peripheral in restored {
            if peripheral.state == .connected {
                appeared(peripheral, on: central)
            } else if wanted.contains(peripheral.identifier), peripheral.state == .connecting {
                pending[peripheral.identifier] = peripheral
            } else if peripheral.state == .connecting {
                central.cancelPeripheralConnection(peripheral)
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        appeared(peripheral, on: central)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        pending[peripheral.identifier] = nil
    }
}

@MainActor
final class AutomationService {
    static let shared = AutomationService()
    static let taskIdentifier = "cz.eglo.lights.automation"
    static let processingIdentifier = "cz.eglo.lights.automation.processing"

    private struct Job {
        let stateKey: String
        let lightID: String
        let state: RampState
        let brightness: Int
        let colorSettings: LightScene.ColorSettings
        let signature: [Int]
    }

    private let store = LibraryStore.shared
    private let sessions = LightSessionManager.shared
    private let watcher = AutomationWatcher()
    private let defaultsKey = "automation-ramp-v1"
    private let reachableKey = "automation-reachable-v1"
    private let logger = Logger(subsystem: "cz.eglo.lights", category: "Automation")
    private var states: [String: RampState]
    private var reachableIDs: Set<UUID> = []
    private var lastSent: [String: [Int]] = [:]
    private var waitingTicks: [String: Int] = [:]
    private var tickTask: Task<Void, Never>?
    private var passRunning = false
    private var stepRunning = false
    private var expired = false

    private init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([String: RampState].self, from: data) {
            states = saved
        } else {
            states = [:]
        }
        reachableIDs = Set((UserDefaults.standard.stringArray(forKey: reachableKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    func start(launchedByBluetooth: Bool) {
        watcher.onAppeared = { [weak self] peripheralID in self?.lightAppeared(peripheralID) }
        sessions.onLightLost = { [weak self] lightID in self?.lightLost(lightID) }
        for identifier in [Self.taskIdentifier, Self.processingIdentifier] {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
                Task { @MainActor in
                    let work = Task { await AutomationService.shared.runPass() }
                    task.expirationHandler = {
                        Task { @MainActor in
                            AutomationService.shared.expired = true
                            work.cancel()
                        }
                    }
                    await work.value
                    task.setTaskCompleted(success: !work.isCancelled)
                }
            }
        }
        if launchedByBluetooth { armWatcher() }
    }

    func enterForeground() {
        AppActivity.isForeground = true
        watcher.stop()
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.step()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    func enterBackground() {
        AppActivity.isForeground = false
        tickTask?.cancel()
        tickTask = nil
        let ids = plannedLights(in: store.library)
        updateReachability(for: ids)
        armWatcher()
        scheduleRefresh()
    }

    /// Applies the plans once; in the background it keeps the app alive only for the time iOS grants.
    func runPass() async {
        store.reloadIfFailed()
        let library = store.library
        let ids = plannedLights(in: library)
        guard !ids.isEmpty else { return }
        if AppActivity.isForeground {
            await step()
            return
        }
        guard !passRunning else { return }
        passRunning = true
        expired = false
        watcher.stop()
        let taskID = UIApplication.shared.beginBackgroundTask(withName: "eglo-automation") { [weak self] in
            self?.expired = true
        }
        let startedAt = Date()
        let deadline = startedAt.addingTimeInterval(25)
        sessions.synchronize(with: library, only: Set(ids.keys))
        await sessions.runWithoutForeground {
            while !expired, !AppActivity.isForeground, !Task.isCancelled, Date() < deadline {
                if !(await step()) { break }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
            if !AppActivity.isForeground {
                let completedProbe = !expired && !Task.isCancelled && Date() >= deadline
                updateReachability(for: ids, completedProbeStartedAt: completedProbe ? startedAt : nil)
            }
        }
        if taskID != .invalid { UIApplication.shared.endBackgroundTask(taskID) }
        passRunning = false
        if !AppActivity.isForeground {
            armWatcher()
            scheduleRefresh()
        }
    }

    private func lightAppeared(_ peripheralID: UUID) {
        let library = store.library
        guard reachableIDs.insert(peripheralID).inserted else { return }
        persistReachability()
        for (lightID, id) in library.peripheralIDs where id == peripheralID { reset(lightID) }
        if !AppActivity.isForeground { Task { await runPass() } }
    }

    private func lightLost(_ lightID: String) {
        guard let peripheralID = store.library.peripheralIDs[lightID] else { return }
        reachableIDs.remove(peripheralID)
        persistReachability()
        reset(lightID)
    }

    private func updateReachability(for ids: [String: UUID], completedProbeStartedAt: Date? = nil) {
        for (lightID, id) in ids {
            guard let scanner = sessions.scanner(for: lightID) else { continue }
            if scanner.isAuthenticated {
                if reachableIDs.insert(id).inserted { reset(lightID) }
            } else if let start = completedProbeStartedAt, scanner.canScan {
                if (scanner.lastBLEConnectionAt ?? .distantPast) >= start {
                    reachableIDs.insert(id)
                } else {
                    reachableIDs.remove(id)
                }
            }
        }
        persistReachability()
    }

    private func persistReachability() {
        UserDefaults.standard.set(reachableIDs.map(\.uuidString), forKey: reachableKey)
    }

    private func reset(_ lightID: String) {
        for key in Array(states.keys) where key.hasSuffix("|\(lightID)") {
            states.removeValue(forKey: key)
            lastSent.removeValue(forKey: key)
            waitingTicks.removeValue(forKey: key)
        }
        persist()
    }

    private func plannedLights(in library: LightLibrary) -> [String: UUID] {
        var ids: [String: UUID] = [:]
        for plan in library.automations where plan.isEnabled {
            for lightID in library.lightIDs(forTargets: plan.targetIDs) {
                ids[lightID] = library.peripheralIDs[lightID]
            }
        }
        return ids
    }

    private func armWatcher() {
        guard !passRunning else { return }
        let ids = Set(plannedLights(in: store.library).values).subtracting(reachableIDs)
        if ids.isEmpty { watcher.stop() } else { watcher.watch(ids) }
    }

    func scheduleRefresh() {
        let library = store.library
        let plans = library.automations.filter(\.isEnabled)
        let ids = plannedLights(in: library)
        guard !ids.isEmpty else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.processingIdentifier)
            return
        }
        let now = Date()
        let next = plans.flatMap(\.stages).compactMap {
            Calendar.current.nextDate(after: now, matching: AutomationEngine.stageTime($0),
                                      matchingPolicy: .nextTime)
        }.min()
        let activeKeys = Set(plans.compactMap { AutomationEngine.activeStage(of: $0, at: now)?.key })
        let hasUnfinishedRamp = states.values.contains { state in
            !state.finished && activeKeys.contains(state.stageKey)
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        request.earliestBeginDate = AutomationEngine.nextRefresh(at: now, nextStage: next,
                                                                 hasUnfinishedRamp: hasUnfinishedRamp)
        do { try BGTaskScheduler.shared.submit(request) }
        catch { logger.error("Nelze naplánovat další běh: \(error.localizedDescription)") }
        // A processing task gives iOS another opportunity to wake the app, typically while the phone charges.
        let processing = BGProcessingTaskRequest(identifier: Self.processingIdentifier)
        processing.earliestBeginDate = request.earliestBeginDate
        processing.requiresNetworkConnectivity = false
        processing.requiresExternalPower = false
        do { try BGTaskScheduler.shared.submit(processing) }
        catch { logger.error("Nelze naplánovat zpracování na pozadí: \(error.localizedDescription)") }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(states) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    /// Returns true while some connected or expected light still needs work.
    @discardableResult
    private func step() async -> Bool {
        guard !stepRunning, !Task.isCancelled else { return false }
        stepRunning = true
        defer { stepRunning = false }
        let library = store.library
        let now = Date()
        var pending = false
        var jobs: [Job] = []
        for plan in library.automations where plan.isEnabled {
            guard let active = AutomationEngine.activeStage(of: plan, at: now) else { continue }
            for lightID in library.lightIDs(forTargets: plan.targetIDs) where library.peripheralIDs[lightID] != nil {
                guard let scanner = sessions.scanner(for: lightID), scanner.isAuthenticated else {
                    pending = true
                    continue
                }
                if let peripheralID = library.peripheralIDs[lightID], reachableIDs.insert(peripheralID).inserted {
                    reset(lightID)
                    persistReachability()
                }
                let stateKey = "\(plan.id.uuidString)|\(lightID)"
                let current = states[stateKey]
                if current?.stageKey == active.key, current?.finished == true { continue }
                let reading = sessions.lightReadings[lightID]
                if reading?.isOn == false { continue }
                var state: RampState
                if let current, current.stageKey == active.key {
                    state = current
                } else {
                    if reading == nil, waitingTicks[stateKey, default: 0] < 3 {
                        waitingTicks[stateKey, default: 0] += 1
                        pending = true
                        continue
                    }
                    waitingTicks[stateKey] = nil
                    let rampStage = active.stage
                    let mode: LightColorMode = rampStage.color == nil ? .white : .color
                    var fromColor: StageColor?
                    if let target = rampStage.color {
                        fromColor = target
                        if let reading, reading.colorMode == .color, let red = reading.red,
                           let green = reading.green, let blue = reading.blue {
                            fromColor = StageColor(red: Int(red), green: Int(green), blue: Int(blue))
                        }
                    }
                    state = RampState(stageKey: active.key, startedAt: now,
                                      fromBrightness: reading?.brightness(for: mode) ?? rampStage.brightness,
                                      fromTemperature: reading?.whiteTemperature ?? rampStage.temperature,
                                      fromColor: fromColor,
                                      finished: false)
                    lastSent[stateKey] = nil
                    if let reading, reading.colorMode == mode, reading.brightness(for: mode) != nil {
                        if mode == .white, reading.whiteTemperature != nil {
                            lastSent[stateKey] = [state.fromBrightness, state.fromTemperature]
                        } else if mode == .color, reading.red != nil, reading.green != nil, reading.blue != nil,
                                  let color = fromColor {
                            lastSent[stateKey] = [state.fromBrightness, color.red, color.green, color.blue]
                        }
                    }
                }
                let stage = active.stage
                let progress = AutomationEngine.progress(startedAt: state.startedAt,
                                                         minutes: stage.transitionMinutes, now: now)
                let minimumBrightness = stage.color == nil ? 1 : AutomationStage.minimumColorBrightness
                let brightness = min(100, max(minimumBrightness, AutomationEngine.interpolate(
                    from: state.fromBrightness, to: stage.brightness, progress: progress)))
                let colorSettings: LightScene.ColorSettings
                let signature: [Int]
                if let target = stage.color {
                    let color = AutomationEngine.interpolate(from: state.fromColor ?? target, to: target,
                                                             progress: progress)
                    colorSettings = .color(red: UInt8(color.red), green: UInt8(color.green), blue: UInt8(color.blue))
                    signature = [brightness, color.red, color.green, color.blue]
                } else {
                    let temperature = min(100, max(0, AutomationEngine.interpolate(
                        from: state.fromTemperature, to: stage.temperature, progress: progress)))
                    colorSettings = .white(temperature: temperature)
                    signature = [brightness, temperature]
                }
                if progress >= 1 { state.finished = true }
                if lastSent[stateKey] == signature {
                    states[stateKey] = state
                    if !state.finished { pending = true }
                    continue
                }
                jobs.append(Job(stateKey: stateKey, lightID: lightID, state: state, brightness: brightness,
                                colorSettings: colorSettings, signature: signature))
            }
        }
        guard !jobs.isEmpty else {
            persist()
            return pending
        }

        var succeeded: [String: Bool] = [:]
        await withTaskGroup(of: (String, Bool).self) { group in
            for job in jobs {
                group.addTask { @MainActor [sessions] in
                    let scene = LightScene(id: UUID(), name: "Plán", brightness: job.brightness,
                                           colorSettings: job.colorSettings)
                    let result = await sessions.deliver(.scene(scene), to: [job.lightID], library: library,
                                                        allowReconnect: false)
                    return (job.stateKey, result.deliveredToAll)
                }
            }
            for await (key, ok) in group { succeeded[key] = ok }
        }
        for job in jobs {
            var state = job.state
            if succeeded[job.stateKey] == true {
                lastSent[job.stateKey] = job.signature
            } else {
                state.finished = false
            }
            if !state.finished { pending = true }
            states[job.stateKey] = state
        }
        persist()
        return pending
    }
}

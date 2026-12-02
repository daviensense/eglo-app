import SwiftUI

@MainActor
private final class GroupController: ObservableObject {
    @Published private(set) var status = "Skupina není připojena."
    @Published private(set) var ready = false
    @Published private(set) var busy = false
    private var scanners: [BluetoothScanner] = []
    private var generation = 0

    var hasLiveSessions: Bool {
        ready && scanners.allSatisfy(\.isAuthenticated)
    }

    func connect(group: LightGroup, library: LightLibrary) async {
        guard !busy, !ready else { return }
        busy = true
        generation += 1
        let currentGeneration = generation
        defer { if generation == currentGeneration { busy = false } }
        do {
            guard !group.lightIDs.isEmpty else {
                throw LibraryError.invalidResponse("Skupina neobsahuje žádná světla.")
            }
            let entries: [(ImportedLight, ImportedCredential, UUID)] = try group.lightIDs.map { id in
                guard let light = library.lights.first(where: { $0.id == id }),
                      let peripheralID = library.peripheralIDs[id],
                      let credentialID = library.credentialIDs[id],
                      let credential = library.credentials.first(where: { $0.id == credentialID }) else {
                    throw LibraryError.invalidResponse("Každé světlo nejprve jednotlivě přiřaď a připoj v seznamu světel.")
                }
                return (light, credential, peripheralID)
            }
            guard Set(entries.map { $0.2 }).count == entries.count else {
                throw LibraryError.invalidResponse("Více světel má přiřazené stejné BLE zařízení.")
            }
            scanners = entries.map { _ in BluetoothScanner() }
            status = "Připravuji Bluetooth spojení…"
            for _ in 0..<50 {
                if scanners.allSatisfy(\.canScan) { break }
                try await Task.sleep(nanoseconds: 100_000_000)
                guard generation == currentGeneration else { return }
            }
            guard scanners.allSatisfy(\.canScan) else {
                throw LibraryError.invalidResponse("Bluetooth není připravené nebo povolené.")
            }
            var connections: [(BluetoothScanner, DiscoveredDevice, ImportedLight, ImportedCredential)] = []
            for (index, entry) in entries.enumerated() {
                let scanner = scanners[index]
                guard scanner.restoreDevice(entry.2),
                      let device = scanner.devices.first(where: { $0.id == entry.2 }) else {
                    throw LibraryError.invalidResponse("Uložené BLE zařízení pro \(entry.0.title) není dostupné. Znovu jej přiřaď.")
                }
                connections.append((scanner, device, entry.0, entry.1))
            }
            status = "Připojuji všechna světla…"
            try await withThrowingTaskGroup(of: Void.self) { tasks in
                for (scanner, device, light, credential) in connections {
                    tasks.addTask { @MainActor in
                        try await scanner.connectAndAuthenticate(
                            device: device, service: credential.service, mac: light.mac,
                            meshID: String(light.meshID), meshName: credential.name, meshPassword: credential.password
                        )
                    }
                }
                try await tasks.waitForAll()
            }
            guard generation == currentGeneration else { return }
            ready = true
            status = "Připojeno \(connections.count) světel. Skutečný stav světel se nečte."
        } catch {
            guard generation == currentGeneration else { return }
            scanners.forEach { $0.disconnect() }
            scanners = []
            ready = false
            status = "Skupinu nelze připojit: \(error.localizedDescription)"
        }
    }

    func power(_ on: Bool) async {
        await send { scanner in try await scanner.setPower(on) }
    }

    func setting(_ setting: AwoxLightSetting) async {
        await send { scanner in try await scanner.setLight(setting) }
    }

    func perform(_ command: LightCommand, group: LightGroup, library: LightLibrary) async {
        guard !busy else { return }
        if !hasLiveSessions {
            disconnect()
            await connect(group: group, library: library)
        }
        guard ready else { return }
        switch command {
        case .power(let isOn): await power(isOn)
        case .setting(let setting): await self.setting(setting)
        }
    }

    private func send(_ action: @escaping (BluetoothScanner) async throws -> Void) async {
        guard ready, !busy else { return }
        busy = true
        let currentGeneration = generation
        defer { if generation == currentGeneration { busy = false } }
        do {
            try await withThrowingTaskGroup(of: Void.self) { tasks in
                for scanner in scanners {
                    tasks.addTask { @MainActor in try await action(scanner) }
                }
                try await tasks.waitForAll()
            }
            guard generation == currentGeneration else { return }
            status = "Příkazy odeslány. Reakci všech světel ověř pohledem."
        } catch {
            guard generation == currentGeneration else { return }
            scanners.forEach { $0.disconnect() }
            scanners = []
            ready = false
            status = "Některé příkazy mohly projít, jiné selhaly: \(error.localizedDescription). Skupina byla odpojena."
        }
    }

    func disconnect() {
        generation += 1
        scanners.forEach { $0.disconnect() }
        scanners = []
        ready = false
        busy = false
        status = "Skupina je odpojena."
    }

    func showError(_ error: Error) {
        status = "Chyba: \(error.localizedDescription)"
    }
}

@MainActor
struct GroupControlView: View {
    @ObservedObject var store: LibraryStore
    let group: LightGroup
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = GroupController()
    @State private var showEditor = false
    @State private var actionInProgress = false
    @State private var whiteBrightness = 100.0
    @State private var whiteTemperature = 50.0
    @State private var colorBrightness = 100.0

    private var currentGroup: LightGroup {
        store.library.groups.first(where: { $0.id == group.id }) ?? group
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(controller.status).font(.footnote)
                    if controller.ready {
                        Button("Odpojit skupinu") { controller.disconnect() }
                            .disabled(actionInProgress || controller.busy)
                    }
                    Text("Světla musí být předem jednotlivě přiřazena. Při příkazu se skupina připojí automaticky. Příkazy se posílají souběžně přes jednotlivá BLE spojení; přesnou synchronizaci ani doručení nelze zaručit.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Ovládání") {
                    HStack {
                        Button("Zapnout") { send(.power(true)) }
                        Spacer()
                        Button("Vypnout") { send(.power(false)) }
                    }
                    slider("Jas bílé", value: $whiteBrightness, range: 1...100) {
                        .whiteBrightness(Int(whiteBrightness))
                    }
                    slider("Teplota bílé", value: $whiteTemperature, range: 0...100) {
                        .whiteTemperature(Int(whiteTemperature))
                    }
                    ColorSpectrum { setting in
                        send(.setting(setting))
                    } onError: { error in
                        controller.showError(error)
                    }
                    slider("Jas barvy", value: $colorBrightness, range: 10...100) {
                        .colorBrightness(Int(colorBrightness))
                    }
                }
                .disabled(controller.busy || actionInProgress)
            }
            .navigationTitle(currentGroup.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Zavřít") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Upravit") { controller.disconnect(); showEditor = true }
                        .disabled(controller.busy || actionInProgress)
                }
            }
            .fullScreenCover(isPresented: $showEditor) { GroupEditor(store: store, initialGroup: currentGroup) }
            .onDisappear { controller.disconnect() }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                        setting: @escaping () -> AwoxLightSetting) -> some View {
        VStack(alignment: .leading) {
            Text("\(title): \(Int(value.wrappedValue)) %")
            Slider(value: value, in: range, step: 1, onEditingChanged: { editing in
                if !editing { send(.setting(setting())) }
            })
        }
    }

    private func send(_ command: LightCommand) {
        guard !actionInProgress, !controller.busy else { return }
        actionInProgress = true
        let group = currentGroup
        let library = store.library
        Task {
            defer { actionInProgress = false }
            await controller.perform(command, group: group, library: library)
        }
    }

}

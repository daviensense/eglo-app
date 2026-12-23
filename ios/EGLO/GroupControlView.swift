import SwiftUI

@MainActor
struct GroupControlView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var sessions: LightSessionManager
    let group: LightGroup
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var commandQueue = LightCommandQueue()
    @State private var showEditor = false
    @State private var error: String?
    @State private var notice: String?

    init(store: LibraryStore, sessions: LightSessionManager, group: LightGroup) {
        self.store = store
        self.sessions = sessions
        self.group = group
    }

    private var currentGroup: LightGroup {
        store.library.groups.first(where: { $0.id == group.id }) ?? group
    }

    private var groupLights: [ImportedLight] {
        currentGroup.lightIDs.compactMap { id in
            store.library.lights.first(where: { $0.id == id })
        }
    }

    private var groupReading: LightReading? {
        guard !groupLights.isEmpty else { return .unknown }
        let readings = groupLights.compactMap { sessions.lightReadings[$0.id] }
        guard readings.count == groupLights.count, let first = readings.first,
              readings.dropFirst().allSatisfy({ first.hasSameSettings(as: $0) }) else {
            return .unknown
        }
        return first
    }

    private var groupPowerState: Bool? {
        let states = groupLights.compactMap { sessions.powerState(for: $0.id) }
        guard states.count == groupLights.count, let first = states.first,
              states.allSatisfy({ $0 == first }) else {
            return nil
        }
        return first
    }

    private var hasDifferentMemberSettings: Bool {
        let readings = groupLights.compactMap { sessions.lightReadings[$0.id] }
        guard readings.count == groupLights.count, let first = readings.first else { return false }
        return readings.dropFirst().contains { !first.hasSameSettings(as: $0) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    VStack(alignment: .leading, spacing: 8) {
                        EGLOCard {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(currentGroup.lightIDs.contains { sessions.scanner(for: $0)?.isAuthenticated == true }
                                     ? "Připojeno" : "Nepřipojeno")
                                    .font(.caption2).foregroundStyle(.secondary)
                                PowerControls(name: currentGroup.name, currentState: groupPowerState) {
                                    send(.power($0))
                                }
                            }
                        }
                        if let notice {
                            Text(notice).font(.caption2).foregroundStyle(.secondary)
                                .padding(.horizontal, 16)
                        }
                    }
                    if hasDifferentMemberSettings {
                        Text("Světla mají rozdílné hodnoty; společné ovladače je proto nepředvyplňují.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    LightSettingsControls(store: store, reading: groupReading, send: send,
                                          onError: { error = $0.localizedDescription })
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .background(EGLOTheme.background)
            .navigationTitle(currentGroup.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.white, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .onChange(of: scenePhase) { phase in
                if phase == .background { commandQueue.cancelPending() }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Zavřít") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Upravit") { showEditor = true }
                }
            }
            .fullScreenCover(isPresented: $showEditor) { GroupEditor(store: store, initialGroup: currentGroup) }
            .alert("Chyba", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    private func send(_ command: LightCommand) {
        let group = currentGroup
        let library = store.library
        let targets = group.lightIDs.compactMap { sessions.scanner(for: $0) }
        let batchID = commandQueue.id
        targets.forEach { $0.beginCommandBatch(batchID) }
        commandQueue.submit(command, onIdle: {
            targets.forEach { $0.endCommandBatch(batchID) }
        }) { command in
            targets.forEach { $0.beginCommandBatch(batchID) }
            let result = await sessions.send(command, to: group.lightIDs, library: library,
                                             allowReconnect: false)
            if !result.hasPrefix("Příkaz odeslán") {
                error = result
                notice = nil
            } else if result.contains("není dostupných") {
                notice = result
            } else {
                notice = nil
            }
        }
    }

}

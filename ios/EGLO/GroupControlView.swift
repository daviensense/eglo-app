import SwiftUI

@MainActor
private final class GroupController: ObservableObject {
    @Published private(set) var status = "Skupina není připojena."
    @Published private(set) var ready = false
    @Published private(set) var busy = false
    private let sessions: LightSessionManager

    init(sessions: LightSessionManager) {
        self.sessions = sessions
    }

    func connect(group: LightGroup, library: LightLibrary) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        status = await sessions.connect(group.lightIDs, library: library)
        ready = group.lightIDs.contains { sessions.scanner(for: $0)?.isAuthenticated == true }
    }

    func perform(_ command: LightCommand, group: LightGroup, library: LightLibrary) async {
        guard !busy else { return }
        await send(command, lightIDs: group.lightIDs, library: library)
    }

    private func send(_ command: LightCommand, lightIDs: [String], library: LightLibrary) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        status = await sessions.send(command, to: lightIDs, library: library)
        ready = lightIDs.contains { sessions.scanner(for: $0)?.isAuthenticated == true }
    }

}

@MainActor
struct GroupControlView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var sessions: LightSessionManager
    let group: LightGroup
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller: GroupController
    @State private var showEditor = false
    @State private var actionInProgress = false
    @State private var error: String?

    init(store: LibraryStore, sessions: LightSessionManager, group: LightGroup) {
        self.store = store
        self.sessions = sessions
        self.group = group
        _controller = StateObject(wrappedValue: GroupController(sessions: sessions))
    }

    private var currentGroup: LightGroup {
        store.library.groups.first(where: { $0.id == group.id }) ?? group
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(currentGroup.lightIDs.contains { sessions.scanner(for: $0)?.isAuthenticated == true }
                         ? "Připojeno" : "Nepřipojeno")
                        .font(.footnote).foregroundStyle(.secondary)
                    PowerControls(name: currentGroup.name) { send(.power($0)) }
                }
                .disabled(controller.busy || actionInProgress)
                LightSettingsControls(send: send, onError: { error = $0.localizedDescription })
                    .disabled(controller.busy || actionInProgress)
            }
            .navigationTitle(currentGroup.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Zavřít") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Upravit") { showEditor = true }
                        .disabled(controller.busy || actionInProgress)
                }
            }
            .fullScreenCover(isPresented: $showEditor) { GroupEditor(store: store, initialGroup: currentGroup) }
            .task { await controller.connect(group: currentGroup, library: store.library) }
            .alert("Chyba", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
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
            if !controller.status.hasPrefix("Příkaz odeslán") || controller.status.contains("není dostupných") {
                error = controller.status
            }
        }
    }

}

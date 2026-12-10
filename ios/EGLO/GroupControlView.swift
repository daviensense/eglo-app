import SwiftUI

@MainActor
struct GroupControlView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var sessions: LightSessionManager
    let group: LightGroup
    @Environment(\.dismiss) private var dismiss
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
                                PowerControls(name: currentGroup.name) { send(.power($0)) }
                            }
                        }
                        if let notice {
                            Text(notice).font(.caption2).foregroundStyle(.secondary)
                                .padding(.horizontal, 16)
                        }
                    }
                    LightSettingsControls(send: send, onError: { error = $0.localizedDescription })
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .background(EGLOTheme.background)
            .navigationTitle(currentGroup.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(EGLOTheme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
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
        commandQueue.submit(command) { command in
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

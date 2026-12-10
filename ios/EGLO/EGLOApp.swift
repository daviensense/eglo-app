import SwiftUI

@main
struct EGLOApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

@MainActor
struct ContentView: View {
    @StateObject private var library = LibraryStore()
    @StateObject private var sessions = LightSessionManager()
    @State private var showLibrary = false
    @State private var showPairing = false
    @State private var pairingLight: ImportedLight?
    @State private var pairingCredential: ImportedCredential?
    @State private var message: String?

    private var pairedLights: [ImportedLight] {
        library.library.lights.filter {
            library.library.peripheralIDs[$0.id] != nil &&
                library.library.credentialIDs[$0.id] != nil
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("EGLO").font(.caption.weight(.bold)).tracking(3).foregroundStyle(.teal)
                            Text("Domov").font(.largeTitle.weight(.light))
                        }
                        Spacer()
                        Button { showLibrary = true } label: {
                            Image(systemName: "plus")
                                .font(.title3.weight(.semibold))
                                .frame(width: 44, height: 44)
                                .background(.regularMaterial, in: Circle())
                        }
                        .accessibilityLabel("Importovat nebo spravovat světla")
                    }

                    sectionHeader("Světla")
                    if pairedLights.isEmpty {
                        emptyState("Zatím nemáš spárovaná světla.", buttonTitle: "Importovat světla") {
                            showLibrary = true
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                            ForEach(pairedLights) { light in
                                lightTile(light)
                            }
                        }
                    }

                    sectionHeader("Skupiny")
                    if library.library.groups.isEmpty {
                        emptyState("Vytvoř skupinu v části Import světel.") {
                            showLibrary = true
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                            ForEach(library.library.groups) { group in
                                groupTile(group)
                            }
                        }
                    }

                    if !sessions.status.isEmpty {
                        Text(sessions.status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text("Stav Telink se čte experimentálně. Connect.Z zatím čtení stavu nepodporuje.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .toolbar(.hidden, for: .navigationBar)
            .onAppear { sessions.synchronize(with: library.library) }
            .fullScreenCover(isPresented: $showLibrary, onDismiss: libraryDismissed) {
                LibraryView(store: library, sessions: sessions) { light, credential in
                    pairingLight = light
                    pairingCredential = credential
                }
            }
            .fullScreenCover(isPresented: $showPairing, onDismiss: {
                sessions.synchronize(with: library.library)
            }) {
                if let light = pairingLight, let credential = pairingCredential {
                    PairingView(store: library, light: light, credential: credential)
                }
            }
            .alert("Bluetooth", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("OK", role: .cancel) { message = nil }
            } message: {
                Text(message ?? "")
            }
        }
        .tint(.teal)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.title2.weight(.light))
            .foregroundStyle(.secondary)
    }

    private func emptyState(_ text: String, buttonTitle: String? = nil, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text).foregroundStyle(.secondary)
            if let buttonTitle {
                Button(buttonTitle, action: action).buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }

    private func lightTile(_ light: ImportedLight) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                LightControlView(store: library, sessions: sessions, light: light)
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "lightbulb.fill")
                        .font(.title2)
                        .foregroundStyle(.teal)
                    Text(light.title).font(.headline).lineLimit(1)
                    Text(lightStateLabel(light))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
                .contentShape(Rectangle())
            }
            PowerControls(name: light.title, currentState: sessions.lightReadings[light.id]?.isOn) { on in
                sendPower(on, to: [light.id])
            }
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }

    private func lightStateLabel(_ light: ImportedLight) -> String {
        guard let reading = sessions.lightReadings[light.id] else { return "Stav neznámý" }
        return reading.isOn ? "Naposledy: zapnuto" : "Naposledy: vypnuto"
    }

    private func groupTile(_ group: LightGroup) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                GroupControlView(store: library, sessions: sessions, group: group)
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.title2)
                        .foregroundStyle(.teal)
                    Text(group.name).font(.headline).lineLimit(1)
                    Text("\(group.lightIDs.count) světel")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
                .contentShape(Rectangle())
            }
            PowerControls(name: group.name) { on in
                sendPower(on, to: group.lightIDs)
            }
            .disabled(group.lightIDs.isEmpty)
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
    }

    private func sendPower(_ on: Bool, to lightIDs: [String]) {
        Task {
            message = await sessions.send(.power(on), to: lightIDs, library: library.library)
        }
    }

    private func libraryDismissed() {
        sessions.synchronize(with: library.library)
        guard pairingLight != nil, pairingCredential != nil else { return }
        Task { @MainActor in
            await Task.yield()
            showPairing = true
        }
    }
}

@MainActor
private struct LightControlView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var sessions: LightSessionManager
    let light: ImportedLight
    @State private var message = "Připojuji spárované světlo…"

    var body: some View {
        Form {
            Section {
                Text(message).font(.footnote).foregroundStyle(.secondary)
                PowerControls(name: light.title, currentState: sessions.lightReadings[light.id]?.isOn) {
                    send(.power($0))
                }
            }
            LightSettingsControls(reading: sessions.lightReadings[light.id],
                                  send: send, onError: { message = $0.localizedDescription })
        }
        .navigationTitle(light.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            message = sessions.lightStatuses[light.id] ?? sessions.scanner(for: light.id)?.status ?? "Připojuji světlo…"
        }
        .onChange(of: sessions.status) { _ in
            message = sessions.lightStatuses[light.id] ?? sessions.status
        }
    }

    private func send(_ command: LightCommand) {
        Task {
            message = await sessions.send(command, to: [light.id], library: store.library)
        }
    }
}

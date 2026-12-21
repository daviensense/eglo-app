import AppIntents
import SwiftUI
import UIKit

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        AutomationService.shared.start(launchedByBluetooth: launchOptions?[.bluetoothCentrals] != nil)
        return true
    }
}

@main
struct EGLOApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.light)
        }
    }
}

@MainActor
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var library = LibraryStore.shared
    @StateObject private var sessions = LightSessionManager.shared
    @State private var showLibrary = false
    @State private var pendingPairing: PairingSelection?
    @State private var pairing: PairingSelection?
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
                            Text("EGLO").font(.caption.weight(.bold)).tracking(3).foregroundStyle(EGLOTheme.accent)
                            Text("Domov").font(.largeTitle.weight(.light))
                        }
                        Spacer()
                        Button { showLibrary = true } label: {
                            Image(systemName: "plus")
                                .font(.title3.weight(.semibold))
                                .frame(width: 44, height: 44)
                                .background(.white, in: Circle())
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

                    if let message {
                        Text(message)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if !sessions.status.isEmpty {
                        Text(sessions.status)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text("Čtení stavu je experimentální a závisí na modelu a firmwaru; Connect.Z nemusí zpřístupnit stav přes BLE.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)
            .background(EGLOTheme.background)
            .navigationTitle("Domov")
            .toolbar(.hidden, for: .navigationBar)
            .fullScreenCover(isPresented: $showLibrary, onDismiss: libraryDismissed) {
                LibraryView(store: library, sessions: sessions) { light, credential in
                    pendingPairing = PairingSelection(light: light, credential: credential)
                }
            }
            .fullScreenCover(item: $pairing, onDismiss: {
                sessions.synchronize(with: library.library)
            }) { selection in
                PairingView(store: library, light: selection.light, credential: selection.credential)
            }
        }
        .tint(EGLOTheme.accent)
        .onAppear {
            applyPhase(scenePhase)
            EGLOShortcuts.updateAppShortcutParameters()
        }
        .onChange(of: scenePhase) { applyPhase($0) }
        .onChange(of: library.library.scenes) { _ in EGLOShortcuts.updateAppShortcutParameters() }
        .onChange(of: library.library.groups.map(\.id)) { _ in EGLOShortcuts.updateAppShortcutParameters() }
    }

    private func applyPhase(_ phase: ScenePhase) {
        if phase == .background {
            AutomationService.shared.enterBackground()
            sessions.setInBackground(true)
        } else if phase == .active {
            sessions.synchronize(with: library.library)
            sessions.setInBackground(false)
            AutomationService.shared.enterForeground()
        }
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
        .background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func lightTile(_ light: ImportedLight) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                LightControlView(store: library, sessions: sessions, light: light)
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "lightbulb.fill")
                        .font(.title2)
                        .foregroundStyle(EGLOTheme.accent)
                    Text(light.title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    Text(lightStateLabel(light))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
                .contentShape(Rectangle())
            }
            PowerControls(name: light.title, currentState: sessions.powerState(for: light.id)) { on in
                sendPower(on, to: [light.id])
            }
        }
        .padding(14)
        .background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func lightStateLabel(_ light: ImportedLight) -> String {
        guard let isOn = sessions.powerState(for: light.id) else { return "Stav neznámý" }
        return isOn ? "Naposledy: zapnuto" : "Naposledy: vypnuto"
    }

    private func groupTile(_ group: LightGroup) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                GroupControlView(store: library, sessions: sessions, group: group)
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.title2)
                        .foregroundStyle(EGLOTheme.accent)
                    Text(group.name).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    Text("\(group.lightIDs.count) světel")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
                .contentShape(Rectangle())
            }
            PowerControls(name: group.name) { on in
                sendPower(on, to: group.lightIDs, allowReconnect: false)
            }
            .disabled(group.lightIDs.isEmpty)
        }
        .padding(14)
        .background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func sendPower(_ on: Bool, to lightIDs: [String], allowReconnect: Bool = true) {
        Task {
            let result = await sessions.send(.power(on), to: lightIDs, library: library.library,
                                             allowReconnect: allowReconnect)
            message = !result.hasPrefix("Příkaz odeslán") || result.contains("není dostupných") ? result : nil
        }
    }

    private func libraryDismissed() {
        sessions.synchronize(with: library.library)
        pairing = pendingPairing
        pendingPairing = nil
    }
}

private struct PairingSelection: Identifiable {
    let id = UUID()
    let light: ImportedLight
    let credential: ImportedCredential
}

@MainActor
private struct LightControlView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var store: LibraryStore
    @ObservedObject var sessions: LightSessionManager
    let light: ImportedLight
    @State private var error: String?
    @StateObject private var commandQueue = LightCommandQueue()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                EGLOCard {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sessions.scanner(for: light.id)?.isAuthenticated == true ? "Připojeno" : "Nepřipojeno")
                            .font(.caption2).foregroundStyle(.secondary)
                        PowerControls(name: light.title, currentState: sessions.powerState(for: light.id)) {
                            send(.power($0))
                        }
                    }
                }
                HStack {
                    Text(lightStateDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Načíst stav") {
                        Task { await sessions.refreshLightState(for: light.id) }
                    }
                    .disabled(sessions.scanner(for: light.id)?.isAuthenticated != true ||
                              sessions.scanner(for: light.id)?.isBusy == true)
                }
                LightSettingsControls(store: store, reading: sessions.lightReadings[light.id],
                                      send: send, onError: { error = $0.localizedDescription })
                DisclosureGroup("Diagnostika stavu") {
                    let log = sessions.statusLogs[light.id] ?? []
                    VStack(alignment: .leading, spacing: 6) {
                        if log.isEmpty {
                            Text("Zatím žádné záznamy.")
                        } else {
                            ForEach(Array(log.enumerated()), id: \.offset) { entry in
                                Text(entry.element).textSelection(.enabled)
                            }
                            Button("Kopírovat diagnostiku") {
                                UIPasteboard.general.string = log.joined(separator: "\n")
                            }
                            .padding(.top, 4)
                        }
                    }
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
                .font(.caption)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background(EGLOTheme.background)
        .navigationTitle(light.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.white, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onChange(of: scenePhase) { phase in
            if phase == .background { commandQueue.cancelPending() }
        }
        .alert("Chyba", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var lightStateDescription: String {
        guard let isOn = sessions.powerState(for: light.id) else {
            return sessions.scanner(for: light.id)?.isAuthenticated == true
                ? (sessions.lightStatuses[light.id] ?? "Stav neznámý") : "Nepřipojeno"
        }
        return isOn ? "Stav: zapnuto" : "Stav: vypnuto"
    }

    private func send(_ command: LightCommand) {
        let targets = [light.id].compactMap { sessions.scanner(for: $0) }
        let batchID = commandQueue.id
        targets.forEach { $0.beginCommandBatch(batchID) }
        commandQueue.submit(command, onIdle: {
            targets.forEach { $0.endCommandBatch(batchID) }
        }) { command in
            targets.forEach { $0.beginCommandBatch(batchID) }
            let result = await sessions.send(command, to: [light.id], library: store.library)
            if !result.hasPrefix("Příkaz odeslán") { error = result }
        }
    }
}

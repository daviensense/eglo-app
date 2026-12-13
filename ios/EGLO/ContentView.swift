import SwiftUI

@MainActor
struct PairingView: View {
    @StateObject private var bluetooth = BluetoothScanner()
    @ObservedObject var store: LibraryStore
    let light: ImportedLight
    let credential: ImportedCredential
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var importedLight: ImportedLight?
    @State private var importedCredentialID: String?
    @State private var selectedDeviceID: UUID?
    @State private var service = AwoxService.mesh
    @State private var macAddress = ""
    @State private var meshID = ""
    @State private var meshName = ""
    @State private var meshPassword = ""
    @State private var confirmedTarget = false
    @State private var whiteBrightness = 100.0
    @State private var whiteTemperature = 50.0
    @State private var colorBrightness = 100.0
    @State private var operationInProgress = false

    private var selectedDevice: DiscoveredDevice? {
        bluetooth.devices.first { $0.identifier == selectedDeviceID }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                EGLOTheme.background.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        header
                        bluetoothCard
                        devicesSection
                        meshControlCard
                    }
                    .padding(20)
                }
            }
            .navigationBarHidden(true)
        }
        .onAppear {
            if scenePhase == .background { bluetooth.setInBackground(true) }
            else if scenePhase == .active { bluetooth.setInBackground(false) }
            bluetooth.setExcludedPeripheralIDs(Set(store.library.peripheralIDs.values))
            selectImported(light, credential: credential)
            if !bluetooth.isInBackground && bluetooth.canScan { bluetooth.startScanning() }
        }
        .onChange(of: bluetooth.canScan) { ready in
            if ready && !bluetooth.isInBackground && !bluetooth.isScanning && !bluetooth.isAuthenticated {
                bluetooth.startScanning()
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                bluetooth.setInBackground(true)
            } else if phase == .active {
                bluetooth.setInBackground(false)
                if bluetooth.canScan && !bluetooth.isScanning && !bluetooth.isAuthenticated {
                    bluetooth.startScanning()
                }
            }
        }
        .onDisappear { bluetooth.disconnect() }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text("EGLO")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .tracking(3)
                    .foregroundStyle(EGLOTheme.accent)

                Text("Spárovat světlo")
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)

                Text(light.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .foregroundStyle(EGLOTheme.accent)
                    .padding(10)
                    .background(.white, in: Circle())
            }
            .accessibilityLabel("Zavřít párování")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 24)
    }

    private var bluetoothCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: bluetooth.iconName)
                    .font(.title2)
                    .foregroundStyle(EGLOTheme.accent)
                    .frame(width: 42, height: 42)
                    .background(EGLOTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))

                VStack(alignment: .leading, spacing: 3) {
                    Text("Bluetooth")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(bluetooth.status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if pairedLight == nil {
                Button {
                    bluetooth.isScanning ? bluetooth.stopScanning() : bluetooth.startScanning()
                } label: {
                    Label(
                        bluetooth.isScanning ? "Zastavit hledání" : "Hledat BLE zařízení",
                        systemImage: bluetooth.isScanning ? "stop.fill" : "dot.radiowaves.left.and.right"
                    )
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .foregroundStyle(.white)
                    .background(EGLOTheme.accent, in: RoundedRectangle(cornerRadius: 14))
                }
                .disabled(!bluetooth.canScan || bluetooth.isBusy || bluetooth.isAuthenticated || operationInProgress)
                .opacity(bluetooth.canScan && !bluetooth.isBusy && !bluetooth.isAuthenticated && !operationInProgress ? 1 : 0.5)
            }
        }
        .padding(18)
        .background(.white, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(Color.secondary.opacity(0.08), lineWidth: 1)
        }
    }

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Zařízení v okolí")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(bluetooth.devices.count)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(EGLOTheme.accent)
            }

            Text("Zobrazují se i jiná BLE zařízení. Ověř, že vybíráš správné světlo.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if bluetooth.devices.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text(bluetooth.isScanning ? "Hledám zařízení v okolí… Pokud se nic nezobrazí, žádné dostupné zařízení nemusí být v dosahu." : "Žádná dostupná BLE zařízení. Zkontroluj Bluetooth a napájení světla.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .background(.white, in: RoundedRectangle(cornerRadius: 18))
            } else {
                VStack(spacing: 8) {
                    ForEach(bluetooth.devices) { device in
                        Button {
                            selectedDeviceID = device.id
                            confirmedTarget = false
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .foregroundStyle(EGLOTheme.accent)
                                    .frame(width: 38, height: 38)
                                    .background(EGLOTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(device.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(device.identifier.uuidString)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Text(device.rssi == 0 ? "uloženo" : "\(device.rssi) dBm")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(12)
                            .background(
                                selectedDeviceID == device.id ? EGLOTheme.accent.opacity(0.12) : Color.white,
                                in: RoundedRectangle(cornerRadius: 16)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 16)
                                    .stroke(selectedDeviceID == device.id ? EGLOTheme.accent.opacity(0.7) : .clear, lineWidth: 1)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(bluetooth.isBusy || bluetooth.isAuthenticated)
                    }
                }
            }
        }
    }

    private var meshControlCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Připojení k mesh")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)

            Text(importedLight == nil
                 ? "Zadej údaje konkrétního světla a mesh sítě. AwoX účet ani jeho heslo sem nepatří."
                 : "Vybrané světlo: \(importedLight?.title ?? ""). Mesh údaje jsou načteny z Keychain.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if importedLight == nil {
            Picker("Typ sítě", selection: $service) {
                ForEach(AwoxService.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .disabled(bluetooth.isBusy || bluetooth.isAuthenticated)

            field("MAC zařízení z AwoX seznamu", text: $macAddress, hint: "AA:BB:CC:DD:EE:FF")
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .disabled(bluetooth.isBusy || bluetooth.isAuthenticated)

            field("Mesh ID zařízení", text: $meshID, hint: "např. 23738")
                .keyboardType(.numberPad)
                .disabled(bluetooth.isBusy || bluetooth.isAuthenticated)

            field("Mesh název", text: $meshName, hint: "1–16 bajtů UTF-8")
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(bluetooth.isBusy || bluetooth.isAuthenticated)

            SecureField("Mesh heslo pro zvolenou službu", text: $meshPassword)
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(13)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .disabled(bluetooth.isBusy || bluetooth.isAuthenticated)
            } else {
                Button("Zadat údaje ručně") {
                    importedLight = nil
                    importedCredentialID = nil
                    confirmedTarget = false
                }
                .disabled(bluetooth.isBusy || bluetooth.isAuthenticated)
            }

            Text("iOS nezobrazuje BLE MAC adresu. Vyber světlo v seznamu a údaje MAC/Mesh ID k němu spáruj podle AwoX výpisu. Pro první test nech zapnuté jen cílové světlo.")
                .font(.footnote)
                .foregroundStyle(.orange.opacity(0.9))

            Toggle("Potvrzuji, že vybrané BLE zařízení odpovídá zadané MAC a Mesh ID.", isOn: $confirmedTarget)
                .font(.footnote)
                .tint(EGLOTheme.accent)
                .disabled(bluetooth.isBusy || bluetooth.isAuthenticated)

            if bluetooth.isAuthenticated {
                Button(role: .destructive) {
                    bluetooth.disconnect()
                } label: {
                    Label("Odpojit a vymazat session", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    connect()
                } label: {
                    Label(
                        bluetooth.isBusy ? "Připojuji…" : "Připojit a ověřit mesh",
                        systemImage: "lock.shield"
                    )
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .foregroundStyle(.white)
                    .background(EGLOTheme.accent, in: RoundedRectangle(cornerRadius: 14))
                }
                .disabled(!canConnect)
                .opacity(canConnect ? 1 : 0.5)
            }
        }
        .padding(18)
        .background(.white, in: RoundedRectangle(cornerRadius: 22))
    }

    private var powerControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(importedLight?.title ?? "Ovládání světla")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)

            HStack(spacing: 12) {
                powerButton("Zapnout", icon: "lightbulb.fill", isOn: true)
                powerButton("Vypnout", icon: "lightbulb.slash.fill", isOn: false)
            }
        }
        .padding(18)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 22))
    }

    private var footer: some View {
        Text("Nastavení jsou experimentální. Stav se čte po připojení a po ustálení příkazů; úspěšný BLE zápis není potvrzením reakce. Scény a Siri nejsou implementované.")
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.5))
            .padding(.top, 4)
    }

    private var lightSettings: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Jas a barva")
                .font(.title3.weight(.semibold))
            Text("Nejprve světlo zapni. Podpora a rozsah nastavení závisí na světle.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.65))
            settingSlider("Jas bílé", value: $whiteBrightness, range: 1...100) {
                .whiteBrightness(Int(whiteBrightness))
            }
            settingSlider("Teplota bílé (relativní)", value: $whiteTemperature, range: 0...100) {
                .whiteTemperature(Int(whiteTemperature))
            }
            ColorSpectrum { setting in
                send(.setting(setting))
            } onError: { error in
                bluetooth.showError(error)
            }
                .disabled(!canControl)
            settingSlider("Jas barvy", value: $colorBrightness, range: 10...100) {
                .colorBrightness(Int(colorBrightness))
            }
        }
        .padding(18)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 22))
    }

    private func settingSlider(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        setting: @escaping () -> AwoxLightSetting
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(title): \(Int(value.wrappedValue)) %")
            Slider(value: value, in: range, step: 1, onEditingChanged: { editing in
                if !editing { send(.setting(setting())) }
            })
            .disabled(!canControl)
        }
    }

    private var canConnect: Bool {
        selectedDevice != nil && confirmedTarget && !bluetooth.isBusy && !operationInProgress &&
        !bluetooth.isAuthenticated && !macAddress.isEmpty && !meshID.isEmpty &&
        (importedLight != nil ? store.library.credentials.contains { $0.id == importedCredentialID } :
            (!meshName.isEmpty && !meshPassword.isEmpty))
    }

    private var pairedLight: PairedLight? {
        guard let light = importedLight,
              let identifier = store.library.peripheralIDs[light.id],
              let credential = store.library.credentials.first(where: { $0.id == importedCredentialID }),
              store.library.credentialIDs[light.id] == credential.id else { return nil }
        return PairedLight(light: light, credential: credential, peripheralID: identifier)
    }

    private var canControl: Bool {
        !operationInProgress && !bluetooth.isBusy &&
        (bluetooth.isAuthenticated || pairedLight != nil)
    }

    private func field(_ title: String, text: Binding<String>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            TextField(hint, text: text)
                .textFieldStyle(.plain)
                .padding(13)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func powerButton(_ title: String, icon: String, isOn: Bool) -> some View {
        Button {
            send(.power(isOn))
        } label: {
            Label(title, systemImage: icon)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .foregroundStyle(isOn ? .black : .white)
                .background(isOn ? Color.cyan : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
        }
        .disabled(!canControl)
        .opacity(canControl ? 1 : 0.45)
    }

    private func connect() {
        guard let device = selectedDevice else { return }
        let generation = bluetooth.commandGeneration
        let credential = store.library.credentials.first { $0.id == importedCredentialID }
        let light = importedLight
        if let light, store.library.peripheralIDs.contains(where: { $0.key != light.id && $0.value == device.id }) {
            bluetooth.showError(LibraryError.invalidResponse("Toto BLE zařízení je již přiřazené jinému světlu."))
            return
        }
        let password = credential?.password ?? meshPassword
        meshPassword = ""
        let name = credential?.name ?? meshName
        meshName = ""
        perform {
            try await bluetooth.connectAndAuthenticate(
                device: device,
                service: service,
                mac: macAddress.trimmingCharacters(in: .whitespacesAndNewlines),
                meshID: meshID.trimmingCharacters(in: .whitespacesAndNewlines),
                meshName: name,
                meshPassword: password
            )
            guard bluetooth.commandGeneration == generation, !bluetooth.isInBackground else {
                throw LibraryError.invalidResponse("Párování bylo přerušeno přechodem aplikace na pozadí.")
            }
            if let light, let credential {
                try store.associate(light.id, peripheralID: device.id, credentialID: credential.id)
                dismiss()
            }
        }
    }

    private func selectImported(_ light: ImportedLight, credential: ImportedCredential) {
        importedLight = light
        importedCredentialID = credential.id
        service = credential.service
        macAddress = light.mac
        meshID = String(light.meshID)
        meshName = ""
        meshPassword = ""
        confirmedTarget = false
        selectedDeviceID = nil
        if let identifier = store.library.peripheralIDs[light.id], bluetooth.restoreDevice(identifier) {
            selectedDeviceID = identifier
            confirmedTarget = true
        }
    }

    private func perform(_ action: @escaping () async throws -> Void) {
        guard !operationInProgress else { return }
        operationInProgress = true
        let generation = bluetooth.commandGeneration
        Task {
            defer { operationInProgress = false }
            do {
                guard generation == bluetooth.commandGeneration, !bluetooth.isInBackground else {
                    throw LibraryError.invalidResponse("Operace byla přerušena přechodem aplikace na pozadí.")
                }
                try await action()
            } catch {
                bluetooth.showError(error)
            }
        }
    }

    private func send(_ command: LightCommand) {
        guard canControl else {
            bluetooth.showError(LibraryError.invalidResponse("Světlo není připravené k ovládání."))
            return
        }
        let pairing = pairedLight
        perform {
            try await LightCommandRunner.send(command, using: bluetooth, pairing: pairing)
        }
    }

}

enum EGLOTheme {
    static let background = LinearGradient(
        colors: [.white, Color(red: 228 / 255, green: 214 / 255, blue: 195 / 255)],
        startPoint: .top,
        endPoint: .bottom
    )
    static let accent = Color(red: 0 / 255, green: 143 / 255, blue: 141 / 255)
}

struct EGLOCard<Content: View>: View {
    private let inset: CGFloat
    private let content: Content

    init(inset: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.inset = inset
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(inset)
            .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

@MainActor
struct PowerControls: View {
    let name: String
    var currentState: Bool? = nil
    let action: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            powerButton(isOn: true)
            powerButton(isOn: false)
        }
    }

    private func powerButton(isOn: Bool) -> some View {
        let isSelected = currentState == isOn
        return Button {
            action(isOn)
        } label: {
            Image(systemName: isOn ? "poweron" : "poweroff")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isSelected ? Color.white : (isOn ? EGLOTheme.accent : Color.secondary))
                .frame(width: 32, height: 32)
                .background(isSelected ? EGLOTheme.accent : Color.secondary.opacity(0.14), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isOn ? "Zapnout \(name)" : "Vypnout \(name)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

@MainActor
struct LightSettingsControls: View {
    @ObservedObject var store: LibraryStore
    let reading: LightReading?
    let send: (LightCommand) -> Void
    let onError: (Error) -> Void
    @State private var mode: LightColorMode = .white
    @State private var brightness = 100.0
    @State private var brightnessIsKnown = false
    @State private var whiteTemperature = 50.0
    @State private var temperatureIsKnown = false
    @State private var isEditing = false
    @State private var needsWhiteSelection = true
    @State private var selectedColor: LightScene.ColorSettings?
    @State private var showSaveScene = false
    @State private var sceneName = ""

    init(store: LibraryStore, reading: LightReading? = nil, send: @escaping (LightCommand) -> Void,
         onError: @escaping (Error) -> Void) {
        self.store = store
        self.reading = reading
        self.send = send
        self.onError = onError
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                EGLOCard(inset: 10) {
                    HStack(spacing: 8) {
                        modeButton("Bílé", mode: .white)
                        modeButton("Barevné", mode: .color)
                    }
                }
                Text("Výběr karty sám o sobě světlo nezmění.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }

            VStack(alignment: .leading, spacing: 8) {
                sectionLabel("Jas")
                EGLOCard {
                    VStack(alignment: .leading) {
                        Text(brightnessIsKnown ? "Jas: \(Int(brightness)) %" : "Jas: neznámý")
                        Slider(value: $brightness, in: min(minimumBrightness, brightness)...100, step: 1) { editing in
                            isEditing = editing
                            if editing { brightnessIsKnown = true }
                            if !editing {
                                guard brightness >= minimumBrightness else {
                                    onError(LibraryError.invalidResponse("Jas pro tento režim musí být alespoň \(Int(minimumBrightness)) %."))
                                    return
                                }
                                sendBrightness()
                            }
                        }
                    }
                }
            }

            if mode == .white {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("Bílé světlo")
                    EGLOCard {
                        WhiteTemperatureControl(value: $whiteTemperature, isKnown: temperatureIsKnown,
                                                onEditingChanged: { editing in
                            isEditing = editing
                            if editing { temperatureIsKnown = true }
                        }) {
                            send(.setting(.whiteTemperature(Int(whiteTemperature))))
                        }
                    }
                }
            } else if mode == .color {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("Barevné světlo")
                    EGLOCard {
                        ColorSpectrum(reading: reading, selectedColor: selectedColor,
                                      onEditingChanged: { isEditing = $0 },
                                      onSetting: { setting in
                            if case .rgb(let red, let green, let blue) = setting {
                                selectedColor = .color(red: red, green: green, blue: blue)
                            }
                            send(.setting(setting))
                        }, onError: onError)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                sectionLabel("Scény")
                EGLOCard {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(store.library.scenes.filter { $0.mode == mode }) { scene in
                            HStack {
                                Button(scene.name) { applyScene(scene) }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Button(role: .destructive) {
                                    do { try store.deleteScene(scene.id) }
                                    catch { onError(error) }
                                } label: {
                                    Image(systemName: "trash")
                                        .frame(width: 44, height: 44)
                                }
                                .accessibilityLabel("Smazat scénu \(scene.name)")
                            }
                        }
                        if !store.library.scenes.contains(where: { $0.mode == mode }) {
                            Text("Zatím žádné scény pro tuto kartu.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Button("Uložit aktuální nastavení jako scénu") {
                            sceneName = ""
                            showSaveScene = true
                        }
                        .disabled(!canSaveScene)
                        Text(canSaveScene
                             ? "Scény jsou společné pro všechna světla a skupiny."
                             : "Před uložením nastav jas a teplotu nebo barvu.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear { applyReading(reading) }
        .onChange(of: reading) { applyReading($0) }
        .alert("Uložit scénu", isPresented: $showSaveScene) {
            TextField("Název scény", text: $sceneName)
            Button("Zrušit", role: .cancel) {}
            Button("Uložit") { saveScene() }
                .disabled(sceneName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Uloží se jas a nastavení vybrané karty pro všechna světla a skupiny.")
        }
    }

    private var canSaveScene: Bool {
        brightnessIsKnown && brightness >= minimumBrightness &&
            (mode == .white ? temperatureIsKnown : selectedColor != nil)
    }

    private func saveScene() {
        guard canSaveScene else {
            onError(LibraryError.invalidResponse("Nejprve nastav jas a teplotu nebo barvu."))
            return
        }
        let settings: LightScene.ColorSettings
        if mode == .white {
            settings = .white(temperature: Int(whiteTemperature))
        } else if let selectedColor {
            settings = selectedColor
        } else {
            onError(LibraryError.invalidResponse("Nejprve vyber barvu."))
            return
        }
        do {
            try store.saveScene(LightScene(id: UUID(),
                                          name: sceneName.trimmingCharacters(in: .whitespacesAndNewlines),
                                          brightness: Int(brightness), colorSettings: settings))
        } catch { onError(error) }
    }

    private func applyScene(_ scene: LightScene) {
        do { try scene.validate() }
        catch { onError(error); return }
        brightness = Double(scene.brightness)
        brightnessIsKnown = true
        switch scene.colorSettings {
        case .white(let temperature):
            whiteTemperature = Double(temperature)
            temperatureIsKnown = true
            needsWhiteSelection = false
        case .color:
            selectedColor = scene.colorSettings
        }
        send(.scene(scene))
    }

    private var minimumBrightness: Double { mode == .white ? 1 : 10 }

    private func sectionLabel(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
    }

    private func sendBrightness() {
        let value = Int(brightness)
        if mode == .white {
            let ensureWhite = needsWhiteSelection
            needsWhiteSelection = false
            send(.whiteBrightness(value, temperature: Int(whiteTemperature), ensureWhite: ensureWhite))
        } else {
            send(.setting(mode.brightnessSetting(value)))
        }
    }

    private func applyReading(_ reading: LightReading?) {
        guard let reading, reading != .unknown, !isEditing else { return }
        if let colorMode = reading.colorMode { mode = colorMode }
        if let value = reading.brightness(for: mode) {
            brightness = Double(value)
            brightnessIsKnown = true
        } else {
            brightnessIsKnown = false
        }
        if let value = reading.whiteTemperature {
            whiteTemperature = Double(value)
            temperatureIsKnown = true
        } else {
            temperatureIsKnown = false
        }
        if let red = reading.red, let green = reading.green, let blue = reading.blue {
            selectedColor = .color(red: red, green: green, blue: blue)
        }
    }

    private func modeButton(_ title: String, mode: LightColorMode) -> some View {
        Button {
            let modeChanged = self.mode != mode
            self.mode = mode
            if mode == .white { needsWhiteSelection = true }
            if let reading {
                if let value = reading.brightness(for: mode) {
                    brightness = Double(value)
                    brightnessIsKnown = true
                } else {
                    brightnessIsKnown = false
                }
            } else if modeChanged {
                brightnessIsKnown = false
            }
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .foregroundStyle(self.mode == mode ? Color.white : EGLOTheme.accent)
                .background(self.mode == mode ? EGLOTheme.accent : EGLOTheme.accent.opacity(0.1),
                            in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(self.mode == mode ? .isSelected : [])
    }
}

@MainActor
private struct WhiteTemperatureControl: View {
    @Binding var value: Double
    let isKnown: Bool
    let onEditingChanged: (Bool) -> Void
    let onCommit: () -> Void
    @State private var isDragging = false

    init(value: Binding<Double>, isKnown: Bool, onEditingChanged: @escaping (Bool) -> Void,
         onCommit: @escaping () -> Void) {
        _value = value
        self.isKnown = isKnown
        self.onEditingChanged = onEditingChanged
        self.onCommit = onCommit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isKnown ? "Teplota bílé: \(Int(value)) %" : "Teplota bílé: neznámá")
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(LinearGradient(
                            colors: [Color(red: 0.81, green: 0.90, blue: 1),
                                     .white,
                                     Color(red: 1, green: 0.72, blue: 0.36)],
                            startPoint: .leading,
                            endPoint: .trailing
                        ))
                        .frame(height: 32)
                        .overlay(Capsule().stroke(Color.secondary.opacity(0.25), lineWidth: 1))
                    Circle()
                        .fill(.white)
                        .frame(width: 26, height: 26)
                        .overlay(Circle().stroke(Color.secondary, lineWidth: 2))
                        .shadow(radius: 2)
                        .offset(x: max(0, geometry.size.width - 26) * CGFloat(value) / 100)
                }
                .frame(height: 44)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        updateValue(gesture.location.x, width: geometry.size.width)
                    }
                    .onEnded { gesture in
                        updateValue(gesture.location.x, width: geometry.size.width)
                        isDragging = false
                        onEditingChanged(false)
                        onCommit()
                    })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Teplota bílého světla")
                .accessibilityValue(isKnown ? "\(Int(value)) procent" : "neznámá")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: value = min(100, value + 1)
                    case .decrement: value = max(0, value - 1)
                    @unknown default: return
                    }
                    onEditingChanged(true)
                    onEditingChanged(false)
                    onCommit()
                }
            }
            .frame(height: 44)
            Text("Odstín je orientační; skutečný rozsah závisí na světle.")
                .font(.caption2).foregroundStyle(.secondary)
            if !isKnown {
                Text("U Connect.Z se při změně jasu použije střední teplota, dokud ji nenastavíš.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func updateValue(_ x: CGFloat, width: CGFloat) {
        guard width > 26 else { return }
        value = Double((min(1, max(0, (x - 13) / (width - 26))) * 100).rounded())
    }
}

@MainActor
struct ColorSpectrum: View {
    let reading: LightReading?
    let selectedColor: LightScene.ColorSettings?
    let onEditingChanged: (Bool) -> Void
    let onSetting: (AwoxLightSetting) -> Void
    let onError: (Error) -> Void
    @State private var hue = 0.0
    @State private var hueIsDefined = false
    @State private var displayedColor: Color?
    @State private var isDragging = false

    init(reading: LightReading? = nil, selectedColor: LightScene.ColorSettings? = nil,
         onEditingChanged: @escaping (Bool) -> Void = { _ in },
         onSetting: @escaping (AwoxLightSetting) -> Void, onError: @escaping (Error) -> Void) {
        self.reading = reading
        self.selectedColor = selectedColor
        self.onEditingChanged = onEditingChanged
        self.onSetting = onSetting
        self.onError = onError
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text("Barva")
            GeometryReader { geometry in
                let size = min(200, min(geometry.size.width, geometry.size.height))
                ZStack {
                    Circle()
                        .stroke(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue,
                                                        Color(red: 1, green: 0, blue: 1), .red],
                                                center: .center), lineWidth: 32)
                        .frame(width: max(0, size - 40), height: max(0, size - 40))
                    Circle()
                        .fill(displayedColor ?? (hueIsDefined
                            ? Color(hue: hue, saturation: 1, brightness: 1)
                            : Color.secondary.opacity(0.3)))
                        .frame(width: 56, height: 56)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged {
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        displayedColor = nil
                        hueIsDefined = true
                        updateHue($0.location, size: geometry.size)
                    }
                    .onEnded { value in
                        updateHue(value.location, size: geometry.size)
                        isDragging = false
                        onEditingChanged(false)
                        applyColor()
                    })
                .accessibilityLabel("Odstín")
                .accessibilityValue(hueIsDefined ? "\(Int(hue * 360)) stupňů" : "Odstín neurčen")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: hue = (hue + 1.0 / 36).truncatingRemainder(dividingBy: 1)
                    case .decrement: hue = (hue + 35.0 / 36).truncatingRemainder(dividingBy: 1)
                    @unknown default: return
                    }
                    displayedColor = nil
                    hueIsDefined = true
                    applyColor()
                }
            }
            .frame(height: 220)
        }
        .onAppear {
            applyReading(reading)
            applySelectedColor(selectedColor)
        }
        .onChange(of: reading) { applyReading($0) }
        .onChange(of: selectedColor) { applySelectedColor($0) }
    }

    private func applyReading(_ reading: LightReading?) {
        guard let reading, !isDragging else { return }
        guard let red = reading.red, let green = reading.green, let blue = reading.blue else {
            displayedColor = nil
            hueIsDefined = false
            return
        }
        displayColor(red: red, green: green, blue: blue)
    }

    private func applySelectedColor(_ color: LightScene.ColorSettings?) {
        guard !isDragging, case .color(let red, let green, let blue) = color else { return }
        displayColor(red: red, green: green, blue: blue)
    }

    private func displayColor(red: UInt8, green: UInt8, blue: UInt8) {
        displayedColor = Color(red: Double(red) / 255,
                               green: Double(green) / 255,
                               blue: Double(blue) / 255)
        if let value = AwoxMeshProtocol.hue(red: red, green: green, blue: blue) {
            hue = value
            hueIsDefined = true
        } else {
            hueIsDefined = false
        }
    }

    private func updateHue(_ point: CGPoint, size: CGSize) {
        let x = Double(point.x - size.width / 2)
        let y = Double(point.y - size.height / 2)
        guard x != 0 || y != 0 else { return }
        let angle = atan2(y, x)
        hue = (angle < 0 ? angle + 2 * .pi : angle) / (2 * .pi)
    }

    private func applyColor() {
        do { onSetting(try AwoxMeshProtocol.color(hue: hue, saturation: 1)) }
        catch { onError(error) }
    }
}

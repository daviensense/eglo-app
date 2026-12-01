import SwiftUI

struct ContentView: View {
    @StateObject private var bluetooth = BluetoothScanner()
    @State private var selectedDeviceID: UUID?
    @State private var service = AwoxService.mesh
    @State private var macAddress = ""
    @State private var meshID = ""
    @State private var meshName = ""
    @State private var meshPassword = ""
    @State private var confirmedTarget = false

    private var selectedDevice: DiscoveredDevice? {
        bluetooth.devices.first { $0.identifier == selectedDeviceID }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.06, green: 0.10, blue: 0.17), Color(red: 0.12, green: 0.19, blue: 0.27)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        header
                        bluetoothCard
                        devicesSection
                        meshControlCard
                        powerControls
                        footer
                    }
                    .padding(20)
                }
            }
            .navigationBarHidden(true)
        }
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("EGLO")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .tracking(3)
                .foregroundStyle(.cyan)

            Text("Světla, pod kontrolou.")
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)

            Text("Experimentální ovládání jednoho mesh světla.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.65))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 24)
    }

    private var bluetoothCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: bluetooth.iconName)
                    .font(.title2)
                    .foregroundStyle(.cyan)
                    .frame(width: 42, height: 42)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))

                VStack(alignment: .leading, spacing: 3) {
                    Text("Bluetooth")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(bluetooth.status)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                }
                Spacer()
            }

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
                .foregroundStyle(.black)
                .background(Color.cyan, in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(!bluetooth.canScan || bluetooth.isBusy || bluetooth.isAuthenticated)
            .opacity(bluetooth.canScan && !bluetooth.isBusy && !bluetooth.isAuthenticated ? 1 : 0.5)
        }
        .padding(18)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(.white.opacity(0.08), lineWidth: 1)
        }
    }

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Zařízení v okolí")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text("\(bluetooth.devices.count)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.cyan)
            }

            if bluetooth.devices.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 28))
                        .foregroundStyle(.white.opacity(0.4))
                    Text(bluetooth.isScanning ? "Hledám zařízení v okolí…" : "Zatím žádná zařízení")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 18))
            } else {
                VStack(spacing: 8) {
                    ForEach(bluetooth.devices) { device in
                        Button {
                            selectedDeviceID = device.id
                            confirmedTarget = false
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .foregroundStyle(.cyan.opacity(0.9))
                                    .frame(width: 38, height: 38)
                                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(device.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.white)
                                    Text(device.identifier.uuidString)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.white.opacity(0.45))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Text("\(device.rssi) dBm")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                            .padding(12)
                            .background(
                                selectedDeviceID == device.id ? Color.cyan.opacity(0.16) : Color.white.opacity(0.05),
                                in: RoundedRectangle(cornerRadius: 16)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 16)
                                    .stroke(selectedDeviceID == device.id ? Color.cyan.opacity(0.7) : .clear, lineWidth: 1)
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
                .foregroundStyle(.white)

            Text("Zadej údaje konkrétního světla a mesh sítě. AwoX účet ani jeho heslo sem nepatří.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.65))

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
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                .disabled(bluetooth.isBusy || bluetooth.isAuthenticated)

            Text("iOS nezobrazuje BLE MAC adresu. Vyber světlo v seznamu a údaje MAC/Mesh ID k němu spáruj podle AwoX výpisu. Pro první test nech zapnuté jen cílové světlo.")
                .font(.footnote)
                .foregroundStyle(.orange.opacity(0.9))

            Toggle("Potvrzuji, že vybrané BLE zařízení odpovídá zadané MAC a Mesh ID.", isOn: $confirmedTarget)
                .font(.footnote)
                .tint(.cyan)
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
                    .foregroundStyle(.black)
                    .background(Color.cyan, in: RoundedRectangle(cornerRadius: 14))
                }
                .disabled(!canConnect)
                .opacity(canConnect ? 1 : 0.5)
            }
        }
        .padding(18)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 22))
    }

    private var powerControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ovládání světla")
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
        Text("Prototyp posílá pouze jednotlivé příkazy zapnout/vypnout. Stav se automaticky nečte; úspěšný BLE zápis není potvrzením reakce. Skupiny, scény, AwoX cloud import a Siri zatím nejsou implementované.")
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.5))
            .padding(.top, 4)
    }

    private var canConnect: Bool {
        selectedDevice != nil && confirmedTarget && !bluetooth.isBusy &&
        !bluetooth.isAuthenticated && !macAddress.isEmpty && !meshID.isEmpty &&
        !meshName.isEmpty && !meshPassword.isEmpty
    }

    private func field(_ title: String, text: Binding<String>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.75))
            TextField(hint, text: text)
                .textFieldStyle(.plain)
                .padding(13)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func powerButton(_ title: String, icon: String, isOn: Bool) -> some View {
        Button {
            perform { try await bluetooth.setPower(isOn) }
        } label: {
            Label(title, systemImage: icon)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .foregroundStyle(isOn ? .black : .white)
                .background(isOn ? Color.cyan : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
        }
        .disabled(!bluetooth.isAuthenticated || bluetooth.isBusy)
        .opacity(bluetooth.isAuthenticated && !bluetooth.isBusy ? 1 : 0.45)
    }

    private func connect() {
        guard let device = selectedDevice else { return }
        let password = meshPassword
        meshPassword = ""
        let name = meshName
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
        }
    }

    private func perform(_ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
            } catch {
                bluetooth.showError(error)
            }
        }
    }
}

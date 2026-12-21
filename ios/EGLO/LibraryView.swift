import SwiftUI

@MainActor
struct LibraryView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var sessions: LightSessionManager
    let selectLight: (ImportedLight, ImportedCredential) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showImport = false
    @State private var selectedLight: ImportedLight?
    @State private var chosenCredential: ImportedCredential?
    @State private var lightAwaitingCredential: ImportedLight?
    @State private var selectedGroup: LightGroup?
    @State private var editingGroup: LightGroup?
    @State private var editingPlan: AutomationPlan?
    @State private var lightToUnpair: ImportedLight?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error = store.error {
                    Section { Text(error).foregroundStyle(.red) }
                }
                Section {
                    Button(store.library.lights.isEmpty ? "Importovat z AwoX cloudu" : "Aktualizovat z AwoX cloudu") {
                        showImport = true
                    }
                } footer: {
                    Text("Heslo účtu se neukládá. Mesh údaje a seznam světel zůstávají v Keychain tohoto iPhonu.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                }
                Section("Světla") {
                    if store.library.lights.isEmpty {
                        Text("Zatím nejsou importována žádná světla.").foregroundStyle(.secondary)
                    }
                    ForEach(store.library.lights) { light in
                        let isPaired = isAssociated(light)
                        HStack {
                            Button { if !isPaired { choose(light) } } label: {
                                HStack {
                                    Image(systemName: "lightbulb.fill").foregroundStyle(EGLOTheme.accent)
                                    VStack(alignment: .leading) {
                                        Text(light.title).foregroundStyle(.primary)
                                        Text(light.type.isEmpty ? "Neznámý typ" : light.type)
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if isPaired {
                                        HStack(spacing: 4) {
                                            Circle().fill(.green).frame(width: 6, height: 6)
                                            Text("Spárováno")
                                        }
                                        .font(.caption2).foregroundStyle(.green)
                                    } else {
                                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.borderless)
                            if store.library.peripheralIDs[light.id] != nil {
                                Button("Odpárovat", role: .destructive) {
                                    lightToUnpair = light
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Odpárovat \(light.title)")
                            }
                        }
                        .swipeActions {
                            if store.library.peripheralIDs[light.id] != nil {
                                Button("Zrušit přiřazení", role: .destructive) {
                                    lightToUnpair = light
                                }
                            }
                        }
                    }
                }
                Section("Skupiny") {
                    ForEach(store.library.groups) { group in
                        Button { selectedGroup = group } label: {
                            HStack {
                                Image(systemName: "square.stack.3d.up.fill").foregroundStyle(EGLOTheme.accent)
                                Text(group.name).foregroundStyle(.primary)
                                Spacer()
                                Text("\(group.lightIDs.count)").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        do {
                            let ids = offsets.map { store.library.groups[$0].id }
                            for id in ids { try store.deleteGroup(id) }
                        } catch { self.error = error.localizedDescription }
                    }
                    Button {
                        editingGroup = LightGroup(id: UUID(), name: "", lightIDs: [])
                    } label: { Label("Vytvořit skupinu", systemImage: "plus") }
                    .disabled(store.library.lights.isEmpty)
                }
                AutomationSections(store: store, editing: $editingPlan, error: $error)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(EGLOTheme.background)
            .navigationTitle("Moje světla")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.white, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .tint(EGLOTheme.accent)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Zavřít") { dismiss() } } }
            .fullScreenCover(isPresented: $showImport) { CloudImportView(store: store) }
            .fullScreenCover(item: $selectedLight, onDismiss: {
                if let credential = chosenCredential, let light = lightAwaitingCredential {
                    chosenCredential = nil
                    lightAwaitingCredential = nil
                    selectLight(light, credential)
                    dismiss()
                }
            }) { light in
                CredentialChoiceView(light: light, credentials: store.library.credentials) { credential in
                    lightAwaitingCredential = light
                    chosenCredential = credential
                    selectedLight = nil
                }
            }
            .fullScreenCover(item: $editingGroup) { group in GroupEditor(store: store, initialGroup: group) }
            .sheet(item: $editingPlan) { plan in AutomationEditor(store: store, initialPlan: plan) }
            .fullScreenCover(item: $selectedGroup) { group in
                GroupControlView(store: store, sessions: sessions, group: group)
            }
            .confirmationDialog("Odpárovat světlo?", isPresented: Binding(
                get: { lightToUnpair != nil }, set: { if !$0 { lightToUnpair = nil } }
            ), titleVisibility: .visible) {
                Button("Odpárovat", role: .destructive) {
                    guard let light = lightToUnpair else { return }
                    do {
                        try store.forgetAssociation(light.id)
                        sessions.synchronize(with: store.library)
                    } catch { self.error = error.localizedDescription }
                    lightToUnpair = nil
                }
                Button("Zrušit", role: .cancel) { lightToUnpair = nil }
            } message: {
                Text("Odstraní se pouze přiřazení v této aplikaci. Světlo zůstane v AwoX síti i ve skupinách.")
            }
            .alert("Chyba", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    private func choose(_ light: ImportedLight) {
        let matching = store.library.credentials.filter { light.service == nil || $0.service == light.service }
        let savedID = store.library.credentialIDs[light.id]
        if let credential = matching.first(where: { $0.id == savedID }) ?? (matching.count == 1 ? matching.first : nil) {
            selectLight(light, credential)
            dismiss()
        } else {
            selectedLight = light
        }
    }

    private func isAssociated(_ light: ImportedLight) -> Bool {
        guard store.library.peripheralIDs[light.id] != nil,
              let credentialID = store.library.credentialIDs[light.id] else { return false }
        return store.library.credentials.contains { $0.id == credentialID }
    }
}

@MainActor
private struct CredentialChoiceView: View {
    let light: ImportedLight
    let credentials: [ImportedCredential]
    let select: (ImportedCredential) -> Void
    @Environment(\.dismiss) private var dismiss

    private var matching: [ImportedCredential] {
        guard let service = light.service else { return credentials }
        return credentials.filter { $0.service == service }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(light.service == nil
                         ? "Typ světla není rozpoznán. Vyber odpovídající mesh síť."
                         : "Vyber mesh síť tohoto světla.")
                    ForEach(matching) { credential in
                        Button("\(credential.name) · \(credential.service.title)") { select(credential) }
                    }
                    if matching.isEmpty {
                        Text("Pro tento typ světla nebyla importována mesh síť.").foregroundStyle(.orange)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(EGLOTheme.background)
            .navigationTitle(light.title)
            .toolbarBackground(.white, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Zrušit") { dismiss() } } }
        }
    }
}

@MainActor
private struct CloudImportView: View {
    @ObservedObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var endpoint = CloudEndpoint.control
    @State private var importing = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("AwoX účet") {
                    Picker("Služba", selection: $endpoint) {
                        ForEach(CloudEndpoint.allCases) { item in Text(item.title).tag(item) }
                    }
                    TextField("E-mail", text: $email)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Heslo účtu", text: $password)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section {
                    Text("Import odešle přihlašovací údaje přímo vybrané službě AwoX přes HTTPS. Heslo účtu ani cloudový token se neukládají. Mesh hesla a seznam světel se uloží do Keychain pouze na tomto iPhonu.")
                    Button(importing ? "Importuji…" : "Importovat") { startImport() }
                        .disabled(importing || email.isEmpty || password.isEmpty)
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .scrollContentBackground(.hidden)
            .background(EGLOTheme.background)
            .navigationTitle("Import AwoX")
            .toolbarBackground(.white, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Zrušit") { dismiss() }.disabled(importing)
                }
            }
            .interactiveDismissDisabled(importing)
        }
    }

    private func startImport() {
        let accountPassword = password
        password = ""
        error = nil
        importing = true
        Task {
            do {
                let result = try await AwoxCloud.importLights(email: email, password: accountPassword, endpoint: endpoint)
                try store.replaceImport(credentials: result.credentials, lights: result.lights)
                importing = false
                dismiss()
            } catch {
                self.error = error.localizedDescription
                importing = false
            }
        }
    }
}

@MainActor
struct GroupEditor: View {
    @ObservedObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var group: LightGroup
    @State private var error: String?

    init(store: LibraryStore, initialGroup: LightGroup) {
        self.store = store
        _group = State(initialValue: initialGroup)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Název skupiny", text: $group.name)
                Section("Světla ve skupině") {
                    ForEach(store.library.lights) { light in
                        Toggle(light.title, isOn: Binding(
                            get: { group.lightIDs.contains(light.id) },
                            set: { selected in
                                group.lightIDs.removeAll { $0 == light.id }
                                if selected { group.lightIDs.append(light.id) }
                            }
                        ))
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .scrollContentBackground(.hidden)
            .background(EGLOTheme.background)
            .navigationTitle("Skupina")
            .toolbarBackground(.white, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Zrušit") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Uložit") {
                        do { try store.saveGroup(group); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
    }
}

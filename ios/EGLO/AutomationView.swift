import AppIntents
import SwiftUI
import UIKit

@MainActor
struct AutomationSections: View {
    @ObservedObject var store: LibraryStore
    @Binding var editing: AutomationPlan?
    @Binding var error: String?

    var body: some View {
        Group {
            Section {
                ForEach(store.library.automations) { plan in
                    HStack {
                        Button { editing = plan } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(plan.name).foregroundStyle(.primary)
                                Text("\(plan.stages.count) fází · \(plan.targetIDs.count) cílů")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Toggle("Zapnuto", isOn: Binding(
                            get: { plan.isEnabled },
                            set: { enabled in
                                var updated = plan
                                updated.isEnabled = enabled
                                do { try store.saveAutomation(updated) }
                                catch { self.error = error.localizedDescription }
                            }
                        ))
                        .labelsHidden()
                    }
                }
                .onDelete { offsets in
                    do {
                        let ids = offsets.map { store.library.automations[$0].id }
                        for id in ids { try store.deleteAutomation(id) }
                    } catch { self.error = error.localizedDescription }
                }
                Button {
                    editing = AutomationPlan(id: UUID(), name: "", isEnabled: true, targetIDs: [], stages: [
                        AutomationStage(id: UUID(), minuteOfDay: 20 * 60, brightness: 70, temperature: 100,
                                        transitionMinutes: 5)
                    ])
                } label: { Label("Vytvořit plán", systemImage: "plus") }
                .disabled(store.library.lights.isEmpty)
            } header: {
                Text("Automatizace")
            } footer: {
                Text("iOS nespustí aplikaci na pozadí přesně v zadaný čas. Pro spolehlivé spuštění i při zamčeném telefonu a vypnuté aplikaci vytvoř v Zkratkách osobní automatizaci (Čas dne, Spustit ihned) s akcí Použít plány světel pro začátek každé fáze. Plán se použije také při otevření aplikace, po zapnutí světla nebo z úlohy na pozadí.")
                    .font(.caption2).textCase(nil)
            }
            Section {
                ShortcutsLink()
            } header: {
                Text("Siri a zkratky")
            } footer: {
                Text("V Zkratkách přidej akci Spustit scénu, vyber světlo nebo skupinu a scénu a zkratku pojmenuj; název je příkaz pro Siri. Widget přidáš podržením plochy a výběrem EGLO.")
                    .font(.caption2).textCase(nil)
            }
        }
    }
}

@MainActor
struct AutomationEditor: View {
    @ObservedObject var store: LibraryStore
    @State var plan: AutomationPlan
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    init(store: LibraryStore, initialPlan: AutomationPlan) {
        self.store = store
        _plan = State(initialValue: initialPlan)
    }

    private var targets: [TargetEntity] { WidgetSnapshot(library: store.library).targets }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Název plánu", text: $plan.name)
                    Toggle("Zapnuto", isOn: $plan.isEnabled)
                }
                Section("Světla a skupiny") {
                    ForEach(targets) { target in
                        Button {
                            if let index = plan.targetIDs.firstIndex(of: target.id) {
                                plan.targetIDs.remove(at: index)
                            } else {
                                plan.targetIDs.append(target.id)
                            }
                        } label: {
                            HStack {
                                Image(systemName: target.isGroup ? "square.stack.3d.up.fill" : "lightbulb.fill")
                                Text(target.name).foregroundStyle(.primary)
                                Spacer()
                                if plan.targetIDs.contains(target.id) {
                                    Image(systemName: "checkmark").foregroundStyle(EGLOTheme.accent)
                                }
                            }
                        }
                    }
                }
                Section {
                    ForEach($plan.stages) { $stage in
                        VStack(alignment: .leading, spacing: 8) {
                            DatePicker("Začátek", selection: timeBinding($stage), displayedComponents: .hourAndMinute)
                            Picker("Světlo", selection: colorModeBinding($stage)) {
                                Text("Bílé").tag(false)
                                Text("Barevné").tag(true)
                            }
                            .pickerStyle(.segmented)
                            Text("Jas: \(stage.brightness) %")
                            Slider(value: Binding(get: { Double(stage.brightness) },
                                                  set: { stage.brightness = Int($0) }),
                                   in: Double(stage.color == nil ? 1 : AutomationStage.minimumColorBrightness)...100,
                                   step: 1)
                            if stage.color == nil {
                                Text("Teplota bílé: \(stage.temperature) %")
                                Slider(value: Binding(get: { Double(stage.temperature) },
                                                      set: { stage.temperature = Int($0) }), in: 0...100, step: 1)
                            } else {
                                ColorPicker("Barva", selection: colorBinding($stage), supportsOpacity: false)
                            }
                            Stepper("Plynulý přechod: \(stage.transitionMinutes) min",
                                    value: $stage.transitionMinutes, in: 0...180)
                        }
                    }
                    .onDelete { plan.stages.remove(atOffsets: $0) }
                    Button {
                        plan.stages.append(AutomationStage(id: UUID(), minuteOfDay: 22 * 60, brightness: 40,
                                                           temperature: 100, transitionMinutes: 5))
                    } label: { Label("Přidat fázi", systemImage: "plus") }
                } header: {
                    Text("Fáze")
                } footer: {
                    Text("Každá fáze plynule mění jas a teplotu bílé, nebo u barevné fáze jas a barvu, z aktuální hodnoty na zvolenou. Po zjištěném návratu světla se přechod spustí znovu. Na pozadí může iOS přechod pozdržet nebo přerušit.")
                        .font(.caption2).textCase(nil)
                }
            }
            .navigationTitle("Plán")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Zrušit") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Uložit") {
                        do {
                            plan.name = plan.name.trimmingCharacters(in: .whitespacesAndNewlines)
                            try store.saveAutomation(plan)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
            }
            .alert("Chyba", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    private func colorModeBinding(_ stage: Binding<AutomationStage>) -> Binding<Bool> {
        Binding(
            get: { stage.wrappedValue.color != nil },
            set: { isColor in
                if isColor {
                    stage.wrappedValue.color = stage.wrappedValue.color ?? StageColor(red: 255, green: 140, blue: 0)
                    stage.wrappedValue.brightness = max(stage.wrappedValue.brightness,
                                                        AutomationStage.minimumColorBrightness)
                } else {
                    stage.wrappedValue.color = nil
                }
            }
        )
    }

    private func colorBinding(_ stage: Binding<AutomationStage>) -> Binding<Color> {
        Binding(
            get: {
                let color = stage.wrappedValue.color ?? StageColor(red: 255, green: 255, blue: 255)
                return Color(red: Double(color.red) / 255, green: Double(color.green) / 255,
                             blue: Double(color.blue) / 255)
            },
            set: { newValue in
                var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
                UIColor(newValue).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
                stage.wrappedValue.color = StageColor(red: Int((red * 255).rounded()),
                                                      green: Int((green * 255).rounded()),
                                                      blue: Int((blue * 255).rounded()))
            }
        )
    }

    private func timeBinding(_ stage: Binding<AutomationStage>) -> Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: stage.wrappedValue.minuteOfDay / 60,
                                      minute: stage.wrappedValue.minuteOfDay % 60, second: 0, of: Date()) ?? Date()
            },
            set: {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                stage.wrappedValue.minuteOfDay = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }
}

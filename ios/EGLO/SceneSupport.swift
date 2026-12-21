import AppIntents
import Foundation
import SwiftUI

@MainActor
enum AppActivity {
    static var isForeground = false
}

struct TargetEntity: AppEntity, Codable {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Světlo nebo skupina")
    static var defaultQuery = TargetQuery()

    var id: String
    var name: String
    var isGroup: Bool

    var displayRepresentation: DisplayRepresentation {
        let kind: LocalizedStringResource = isGroup ? "Skupina" : "Světlo"
        return DisplayRepresentation(title: "\(name)", subtitle: kind)
    }
}

struct SceneEntity: AppEntity, Codable {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Scéna")
    static var defaultQuery = SceneQuery()

    var id: String
    var name: String
    var isColor: Bool
    var red: Int
    var green: Int
    var blue: Int
    var temperature: Int

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    var tint: Color {
        if isColor { return Color(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255) }
        let t = Double(min(100, max(0, temperature))) / 100
        return Color(red: 0.81 + 0.19 * t, green: 0.90 - 0.18 * t, blue: 1 - 0.64 * t)
    }

    var prefersDarkText: Bool {
        if isColor { return 0.299 * Double(red) + 0.587 * Double(green) + 0.114 * Double(blue) > 150 }
        return true
    }
}

struct WidgetSnapshot: Codable {
    static let groupID = "group.cz.eglo.lights"
    private static let key = "widget-snapshot-v1"

    var targets: [TargetEntity] = []
    var scenes: [SceneEntity] = []

    init() {}

    init(library: LightLibrary) {
        let paired = library.lights.filter {
            library.peripheralIDs[$0.id] != nil && library.credentialIDs[$0.id] != nil
        }
        targets = paired.map { TargetEntity(id: AutomationTarget.light($0.id), name: $0.title, isGroup: false) }
            + library.groups.map { TargetEntity(id: AutomationTarget.group($0.id), name: $0.name, isGroup: true) }
        scenes = library.scenes.map { scene in
            switch scene.colorSettings {
            case .white(let temperature):
                return SceneEntity(id: scene.id.uuidString, name: scene.name, isColor: false,
                                   red: 0, green: 0, blue: 0, temperature: temperature)
            case .color(let red, let green, let blue):
                return SceneEntity(id: scene.id.uuidString, name: scene.name, isColor: true,
                                   red: Int(red), green: Int(green), blue: Int(blue), temperature: 0)
            }
        }
    }

    static func load() -> WidgetSnapshot {
        guard let data = UserDefaults(suiteName: groupID)?.data(forKey: key),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) else {
            return WidgetSnapshot()
        }
        return snapshot
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults(suiteName: Self.groupID)?.set(data, forKey: Self.key)
    }

    @MainActor
    static func current() -> Self {
        if Bundle.main.bundleURL.pathExtension == "appex" { return load() }
        let store = LibraryStore.shared
        if store.error != nil { return load() }
        return Self(library: store.library)
    }
}

struct TargetQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [TargetEntity] {
        await WidgetSnapshot.current().targets.filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [TargetEntity] {
        await WidgetSnapshot.current().targets.filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [TargetEntity] {
        await WidgetSnapshot.current().targets
    }
}

struct SceneQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [SceneEntity] {
        await WidgetSnapshot.current().scenes.filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [SceneEntity] {
        await WidgetSnapshot.current().scenes.filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [SceneEntity] {
        await WidgetSnapshot.current().scenes
    }
}

@MainActor
enum SceneRunner {
    static func run(targetID: String, sceneID: String) async -> (ok: Bool, message: String) {
        let store = LibraryStore.shared
        if let error = store.error { return (false, error) }
        let library = store.library
        guard let scene = library.scenes.first(where: { $0.id.uuidString == sceneID }) else {
            return (false, "Scéna už neexistuje.")
        }
        let lightIDs = library.lightIDs(forTargets: [targetID])
        guard !lightIDs.isEmpty else { return (false, "Světlo nebo skupina už neexistuje.") }
        let sessions = LightSessionManager.shared
        sessions.synchronize(with: library)
        if !AppActivity.isForeground { sessions.setInBackground(false) }
        defer { if !AppActivity.isForeground { sessions.setInBackground(true) } }
        let result = await sessions.deliver(.activateScene(scene), to: lightIDs, library: library)
        return (result.deliveredToAll, result.message)
    }
}

struct SceneRunError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

struct WidgetSceneFeedback: Codable {
    private static let key = "widget-scene-feedback-v1"
    let targetID: String
    let sceneID: String
    let message: String
    let expiresAt: Date

    func save() throws {
        guard let defaults = UserDefaults(suiteName: WidgetSnapshot.groupID) else {
            throw SceneRunError(message: "Sdílené úložiště widgetu není dostupné.")
        }
        defaults.set(try JSONEncoder().encode(self), forKey: Self.key)
    }

    static func load(targetID: String, sceneID: String, at date: Date) -> Self? {
        guard let data = UserDefaults(suiteName: WidgetSnapshot.groupID)?.data(forKey: key),
              let feedback = try? JSONDecoder().decode(Self.self, from: data),
              feedback.targetID == targetID, feedback.sceneID == sceneID, feedback.expiresAt > date
        else { return nil }
        return feedback
    }
}

@available(iOS 17.0, *)
struct WidgetRunSceneIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Spustit scénu"
    static var isDiscoverable = false

    @Parameter(title: "Cíl")
    var targetID: String

    @Parameter(title: "Scéna")
    var sceneID: String

    init() {
        targetID = ""
        sceneID = ""
    }

    init(targetID: String, sceneID: String) {
        self.targetID = targetID
        self.sceneID = sceneID
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let result = await SceneRunner.run(targetID: targetID, sceneID: sceneID)
        try WidgetSceneFeedback(targetID: targetID, sceneID: sceneID, message: result.message,
                                expiresAt: Date().addingTimeInterval(60)).save()
        return .result()
    }
}

struct RunSceneIntent: AppIntent {
    static var title: LocalizedStringResource = "Spustit scénu"
    static var description = IntentDescription("Zapne vybrané světlo nebo skupinu a nastaví vybranou scénu.")

    @Parameter(title: "Scéna")
    var scene: SceneEntity

    @Parameter(title: "Světlo nebo skupina")
    var target: TargetEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Spustit \(\.$scene) na \(\.$target)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = await SceneRunner.run(targetID: target.id, sceneID: scene.id)
        guard result.ok else { throw SceneRunError(message: result.message) }
        return .result(dialog: "\(result.message)")
    }
}

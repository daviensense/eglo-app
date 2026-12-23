import AppIntents
import UIKit

/// Keeps a freshly launched process running while an intent talks to the lights, also with the phone locked.
@MainActor
private func withBackgroundTime<T>(_ name: String, _ body: () async -> T) async -> T {
    let taskID = UIApplication.shared.beginBackgroundTask(withName: name)
    defer { if taskID != .invalid { UIApplication.shared.endBackgroundTask(taskID) } }
    return await body()
}

// These intents live only in the app target. The widget extension must not contain them, otherwise iOS may run
// them in the extension process, which has neither the Keychain library nor Bluetooth access.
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
        let targetID = target.id
        let sceneID = scene.id
        let result = await withBackgroundTime("eglo-scene") {
            await SceneRunner.run(targetID: targetID, sceneID: sceneID)
        }
        guard result.anyDelivered else { throw SceneRunError(message: result.message) }
        return .result(dialog: "\(result.message)")
    }
}

struct ApplyAutomationsIntent: AppIntent {
    static var title: LocalizedStringResource = "Použít plány světel"
    static var description = IntentDescription(
        "Použije aktuální fázi plánů EGLO. Vhodné jako akce osobní automatizace v Zkratkách."
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        await AutomationService.shared.runPass()
        return .result()
    }
}

struct EGLOShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunSceneIntent(),
            phrases: [
                "Run \(\.$scene) with \(.applicationName)",
                "Set \(\.$scene) in \(.applicationName)"
            ],
            shortTitle: "Spustit scénu",
            systemImageName: "lightbulb.fill"
        )
        AppShortcut(
            intent: ApplyAutomationsIntent(),
            phrases: ["Apply lighting plans in \(.applicationName)"],
            shortTitle: "Použít plány",
            systemImageName: "clock.fill"
        )
    }
}

import AppIntents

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

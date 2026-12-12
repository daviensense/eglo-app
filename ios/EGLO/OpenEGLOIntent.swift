import AppIntents

@available(iOS 18.0, *)
enum EGLOScreen: String, AppEnum {
    case home

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Obrazovka EGLO")
    static var caseDisplayRepresentations: [EGLOScreen: DisplayRepresentation] = [
        .home: DisplayRepresentation(title: "Domov")
    ]
}

@available(iOS 18.0, *)
struct OpenEGLOIntent: OpenIntent {
    static var title: LocalizedStringResource = "Otevřít EGLO"

    @Parameter(title: "Obrazovka")
    var target: EGLOScreen

    init() {
        target = .home
    }

    func perform() async throws -> some IntentResult {
        .result()
    }
}

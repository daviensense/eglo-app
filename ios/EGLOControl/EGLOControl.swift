import AppIntents
import SwiftUI
import WidgetKit

@main
struct EGLOControls: WidgetBundle {
    var body: some Widget {
        OpenEGLOControl()
        SceneWidget()
    }
}

struct OpenEGLOControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "cz.eglo.lights.open") {
            ControlWidgetButton(action: OpenEGLOIntent()) {
                Label("Otevřít EGLO", systemImage: "lightbulb.fill")
            }
        }
        .displayName("Otevřít EGLO")
        .description("Otevře aplikaci EGLO pro ovládání světel.")
    }
}

struct SceneWidgetConfiguration: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Scéna světel"
    static var description = IntentDescription("Vyber světlo nebo skupinu a scénu, která se má provést.")

    @Parameter(title: "Světlo nebo skupina")
    var target: TargetEntity?

    @Parameter(title: "Scéna")
    var scene: SceneEntity?
}

struct SceneEntry: TimelineEntry {
    let date: Date
    let configuration: SceneWidgetConfiguration
    var feedback: WidgetSceneFeedback?
}

struct SceneProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> SceneEntry {
        SceneEntry(date: Date(), configuration: SceneWidgetConfiguration())
    }

    func snapshot(for configuration: SceneWidgetConfiguration, in context: Context) async -> SceneEntry {
        currentEntry(for: configuration)
    }

    func timeline(for configuration: SceneWidgetConfiguration, in context: Context) async -> Timeline<SceneEntry> {
        let current = currentEntry(for: configuration)
        if let feedback = current.feedback {
            return Timeline(entries: [current, SceneEntry(date: feedback.expiresAt, configuration: configuration)],
                            policy: .never)
        }
        return Timeline(entries: [current], policy: .never)
    }

    private func currentEntry(for configuration: SceneWidgetConfiguration) -> SceneEntry {
        let date = Date()
        let feedback: WidgetSceneFeedback?
        if let target = configuration.target, let scene = configuration.scene {
            feedback = WidgetSceneFeedback.load(targetID: target.id, sceneID: scene.id, at: date)
        } else {
            feedback = nil
        }
        return SceneEntry(date: date, configuration: configuration, feedback: feedback)
    }
}

struct SceneWidgetView: View {
    let entry: SceneEntry

    var body: some View {
        if let target = entry.configuration.target, let scene = entry.configuration.scene {
            let foreground: Color = scene.prefersDarkText ? .black : .white
            Button(intent: WidgetRunSceneIntent(targetID: target.id, sceneID: scene.id)) {
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: target.isGroup ? "square.stack.3d.up.fill" : "lightbulb.fill")
                        .font(.title2)
                    Spacer()
                    Text(scene.name).font(.headline).lineLimit(2)
                    Text(target.name).font(.caption).opacity(0.8).lineLimit(1)
                    if let feedback = entry.feedback {
                        Text(feedback.message).font(.caption2).lineLimit(3)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .foregroundStyle(foreground)
            }
            .buttonStyle(.plain)
            .containerBackground(scene.tint.gradient, for: .widget)
        } else {
            Text(WidgetSnapshot.isSharedStorageAvailable
                 ? "Podrž widget a vyber světlo a scénu."
                 : "Widget nemá přístup k App Group. Podepiš aplikaci účtem, který App Groups podporuje.")
                .font(.caption)
                .containerBackground(.fill.tertiary, for: .widget)
        }
    }
}

struct SceneWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "cz.eglo.lights.scene", intent: SceneWidgetConfiguration.self,
                               provider: SceneProvider()) { entry in
            SceneWidgetView(entry: entry)
        }
        .configurationDisplayName("Scéna světel")
        .description("Jedním klepnutím zapne vybrané světlo nebo skupinu a nastaví scénu. Barva widgetu odpovídá scéně.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

import AppIntents
import SwiftUI
import WidgetKit

@main
struct EGLOControls: WidgetBundle {
    var body: some Widget {
        OpenEGLOControl()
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

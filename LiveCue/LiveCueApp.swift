import SwiftUI
import CueCore

@main
struct LiveCueApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            PrompterView(model: model)
                .tint(CueTheme.accent)
                .preferredColorScheme(.light)
                .onChange(of: phase) { _, value in
                    if value == .background { model.pauseAndSave() }
                }
        }
    }
}

enum CueTheme {
    static let background = Color(red: 0.95, green: 0.96, blue: 0.94)
    static let ink = Color(red: 0.10, green: 0.16, blue: 0.14)
    static let accent = Color(red: 0.12, green: 0.39, blue: 0.30)
    static let pale = Color(red: 0.89, green: 0.94, blue: 0.89)
}

import SwiftUI
import SwiftData

@main
struct HopeApp: App {
    let container: ModelContainer
    @State private var modelStore = ModelStore()
    @State private var settings = AppSettings()

    init() {
        container = Storage.makeContainer()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(modelStore)
                .environment(settings)
                .preferredColorScheme(.dark)
        }
        .modelContainer(container)
    }
}

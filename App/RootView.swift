import SwiftUI
import SwiftData
import LocalAuthentication

struct RootView: View {
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var context
    @Query private var relationships: [Relationship]
    @State private var chat = ChatController()
    @State private var unlocked = false

    private var setupComplete: Bool { relationships.first?.setupComplete ?? false }

    var body: some View {
        ZStack {
            content
                .environment(chat)
            if settings.faceIDLock && !unlocked {
                LockView(unlock: authenticate)
            }
            // The app covers its own screen whenever it is not in front, so the app switcher
            // never shows the conversation.
            if scenePhase != .active {
                PrivacyCover()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { unlocked = false }
            if phase == .active, settings.faceIDLock, !unlocked { authenticate() }
        }
        .onAppear {
            if settings.faceIDLock { authenticate() }
            modelStore.autoInstallPrivateModelIfNeeded()
        }
        // Shape packs and the draft model download only from Settings, never on their own.
        .onChange(of: modelStore.everythingReady) { modelStore.autoInstallPrivateModelIfNeeded() }
    }

    @ViewBuilder
    private var content: some View {
        if !modelStore.everythingReady {
            DownloadView()
        } else if !setupComplete {
            SetupView()
        } else {
            TabView {
                Tab("Chat", systemImage: "bubble.left.and.bubble.right") { ChatView() }
                Tab("Studio", systemImage: "paintpalette") { StudioView() }
            }
        }
    }

    private func authenticate() {
        guard settings.faceIDLock, !unlocked else { return }
        let laContext = LAContext()
        var error: NSError?
        guard laContext.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode or biometrics set up; nothing to check against.
            unlocked = true
            return
        }
        laContext.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Hope") { success, _ in
            Task { @MainActor in unlocked = success }
        }
    }
}

struct PrivacyCover: View {
    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay(Color.black.opacity(0.6))
            .overlay(Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary))
            .ignoresSafeArea()
    }
}

struct LockView: View {
    let unlock: () -> Void
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Button(action: unlock) {
                Label("Unlock", systemImage: "faceid")
                    .font(.title3)
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

import SwiftUI
import UIKit
import SwiftData
import LocalAuthentication

struct RootView: View {
    @Environment(ModelStore.self) private var modelStore
    @Environment(AppSettings.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var context
    @Query private var relationships: [Relationship]
    @State private var chat = ChatController()
    @State private var navigation = AppNavigation()
    @State private var unlocked = false
    /// The secret pattern was drawn on the decoy this time in front. Reset when Hope goes to the
    /// background, like `unlocked`.
    @State private var decoyPassed = false

    private var setupComplete: Bool { relationships.first?.setupComplete ?? false }

    /// Face ID first (when it's on), then the decoy (when it's on and a pattern is saved), and the
    /// real app only after the pattern. With the decoy off this is always false and nothing changes.
    private var showDecoy: Bool {
        settings.decoyActive && !decoyPassed && (!settings.faceIDLock || unlocked)
    }

    /// The model guide pops up only on the real, unlocked app in front, once setup is done.
    private var guideAllowed: Bool {
        scenePhase == .active && !(settings.faceIDLock && !unlocked) && !showDecoy
            && modelStore.state == .ready && setupComplete
    }

    /// The real app is on screen: in front, past Face ID and the decoy.
    private var realAppVisible: Bool {
        scenePhase == .active && !(settings.faceIDLock && !unlocked) && !showDecoy
    }

    var body: some View {
        ZStack {
            content
                // Auto-lock's idle clock: every touch on the app's window starts it again.
                .background(AutoLockTouchWatcher())
                .environment(chat)
                .environment(navigation)
                .modifier(ModelGuideHost(inSettings: false))
            // Someone was photographed at the lock or the decoy since he last looked.
            if realAppVisible {
                VStack {
                    IntruderBanner()
                    Spacer()
                }
            }
            // Auto-lock's 10-second warning, and Resume after headphones were unplugged.
            if realAppVisible {
                AutoLockOverlay()
            }
            if settings.faceIDLock && !unlocked {
                LockView(unlock: authenticate)
            }
            // Backstop under the decoy window: if that window ever fails to appear, the real app
            // still isn't on screen.
            if showDecoy {
                Color(.systemBackground).ignoresSafeArea()
            }
            // The app covers its own screen whenever it is not in front, so the app switcher
            // never shows the conversation.
            if scenePhase != .active {
                PrivacyCover()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                unlocked = false
                decoyPassed = false
                // Leaving Hope locks it: on the phone's speaker its audio pauses until the unlock.
                if settings.faceIDLock || settings.decoyActive { MediaHold.shared.locked() }
            }
            if phase == .active {
                if showDecoy { DecoyWindow.shared.show { decoyPassed = true } }
                if handleResetRequest() { return }
                if settings.faceIDLock, !unlocked { authenticate() }
                DuplicateCacheCleanup.runIfEnabled()
                modelStore.kickModelPrep(isBusy: chat.isBusy, becameActive: true)
                FollowingSync.shared.checkIfDue(context: context)
                MorningPrep.shared.showIfDue(chat: chat, context: context)
            }
        }
        // The step-by-step model guide: allowed only on the unlocked app, and opened once on its
        // own for a new chat model in this build or a newer photo model.
        .onChange(of: guideAllowed, initial: true) { _, allowed in
            ModelGuideCenter.shared.store = modelStore
            ModelGuideCenter.shared.canPresent = allowed
            if allowed { ModelGuideCenter.shared.announceIfNeeded() }
        }
        // Intruder photos need camera access; it is asked for only here, on the real app, never
        // from the lock or the decoy.
        // Asked only once a lock exists (design review 2, N6): no photo can be taken without one, so
        // there's nothing to ask on the first screen.
        .onChange(of: realAppVisible, initial: true) { _, visible in
            if visible, settings.faceIDLock || settings.decoyActive { IntruderLog.requestAccessIfNeeded() }
            MediaHold.shared.appVisible = visible
            if visible { MediaHold.shared.unlocked() }
            updateAutoLock()
        }
        .onChange(of: settings.faceIDLock) { _, on in
            updateAutoLock()
            if on, realAppVisible { IntruderLog.requestAccessIfNeeded() }
        }
        .onChange(of: settings.decoyActive) { _, on in
            updateAutoLock()
            if on, realAppVisible { IntruderLog.requestAccessIfNeeded() }
        }
        .onChange(of: modelStore.anyUpdateReady) { _, ready in
            if ready { ModelGuideCenter.shared.announceIfNeeded() }
        }
        .onAppear {
            modelStore.chatIsActive = { [chat] in chat.isBusy || chat.isLoadingModel }
            // Her good-morning message: its overnight window may have started Hope straight into the
            // background, before any chat is on screen.
            MorningPrep.shared.attach(container: context.container, chat: chat, modelStore: modelStore, settings: settings)
            MorningPrep.shared.showIfDue(chat: chat, context: context)
            if !handleResetRequest(), settings.faceIDLock { authenticate() }
            DuplicateCacheCleanup.runIfEnabled()
            modelStore.kickModelPrep(isBusy: chat.isBusy)
            FollowingSync.shared.checkIfDue(context: context)
        }
        // The decoy lives in its own window above everything (see DecoyWindow), so any sheet or
        // viewer left open in the real app stays hidden under it.
        .onChange(of: showDecoy, initial: true) { _, show in
            if show {
                DecoyWindow.shared.show { decoyPassed = true }
            } else {
                DecoyWindow.shared.hide()
            }
        }
        // Turning the decoy on in Settings takes effect the next time Hope is left, not right away.
        .onChange(of: settings.decoyEnabled) { _, on in
            if on { decoyPassed = true }
        }
        // New models download on their own only while the prep switch is on, and only in the foreground.
        .onChange(of: modelStore.everythingReady) { modelStore.kickModelPrep(isBusy: chat.isBusy) }
        .onChange(of: chat.isBusy) { _, busy in
            if !busy { modelStore.kickModelPrep(isBusy: false) }
        }
    }

    @ViewBuilder
    private var content: some View {
        // Chat opens once her chat model is ready; her photo model keeps downloading in the
        // background (no model is loaded for that), and the chat shows its progress.
        // Setup runs while her mind downloads (design review 2, N10): once the download has started, the
        // interview needs no model, so the wait becomes their first conversation. Start talking waits for
        // the download (SetupView shows how far along it is).
        if !setupComplete, modelStore.state != .missing {
            SetupView()
        } else if modelStore.state != .ready {
            DownloadView()
        } else {
            // Messages-style: the chat, with the rooms behind its back chevron and her details page
            // behind her name. New things start from the + by the text box.
            ChatHome()
        }
    }

    /// The forgotten-pattern fallback (iPhone Settings > Hope > Reset start screen). Asks for Face ID
    /// or the passcode even when the Face ID lock is off; on success the decoy is turned off and the
    /// pattern removed. Returns true when it took over this unlock.
    private func handleResetRequest() -> Bool {
        guard DecoyReset.takeRequest() else { return false }
        guard settings.decoyEnabled || settings.decoyPatternSet else { return false }
        let laContext = LAContext()
        var error: NSError?
        let finish: (Bool) -> Void = { success in
            if success {
                settings.decoyEnabled = false
                DecoyPatternStore.remove()
                settings.refreshDecoyPattern()
                unlocked = true
            }
            // If it failed, the normal Face ID lock (when on) is still waiting behind it.
        }
        guard laContext.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            finish(true)
            return true
        }
        laContext.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Reset start screen") { success, _ in
            Task { @MainActor in finish(success) }
        }
        return true
    }

    /// Auto-lock (Settings > Between us) runs only on the real app, and only with a lock to go back to.
    private func updateAutoLock() {
        AutoLock.shared.onLock = {
            MediaHold.shared.locked()
            unlocked = false
            decoyPassed = false
        }
        AutoLock.shared.setArmed(realAppVisible && (settings.faceIDLock || settings.decoyActive))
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
        laContext.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Hope") { success, error in
            Task { @MainActor in
                unlocked = success
                // Intruder photo (Settings > Privacy > Intruder photos): only a real failure, never
                // the system closing the sheet because Hope left the screen.
                if !success, IntruderLog.countsAsIntruder(error) { IntruderLog.shared.capture(.lock) }
            }
        }
    }
}

/// What the app switcher shows: a plain dark screen. Solid, not frosted, so no shape or color of a
/// photo shows through (his request).
struct PrivacyCover: View {
    var body: some View {
        Color.black
            .overlay(Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(Color(white: 0.35)))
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
            .buttonStyle(.borderedProminent).tint(Theme.accent)
        }
    }
}

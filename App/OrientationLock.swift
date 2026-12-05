import SwiftUI
import UIKit

/// Hope stays portrait everywhere except the full-screen video player (his request): while a
/// video is open the phone may turn it to landscape; closing it turns the app back to portrait.
/// Info.plist lists portrait and both landscapes; this mask narrows it to portrait the rest of the time.
@MainActor
enum OrientationLock {
    private(set) static var mask: UIInterfaceOrientationMask = .portrait
    /// Open video players (a gallery pager can briefly hold two while swiping).
    private static var openVideos = 0

    static func videoAppeared() {
        openVideos += 1
        update()
    }

    static func videoDisappeared() {
        openVideos = max(0, openVideos - 1)
        update()
    }

    private static func update() {
        let next: UIInterfaceOrientationMask = openVideos > 0 ? .allButUpsideDown : .portrait
        guard next != mask else { return }
        mask = next
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            if next == .portrait {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            }
        }
    }
}

final class HopeAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { OrientationLock.mask }
    }
}

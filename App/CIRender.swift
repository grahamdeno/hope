import CoreImage
import Foundation

/// Core Image contexts for the photo finishing steps (face touch-up, face and hand detail crops,
/// upscaler tiles). An iPhone app may not use the GPU in the background, so while Hope is in the
/// background (a photo finishing after he left the app or locked the phone) the same filters run on
/// the CPU instead of failing or coming out blank. The app sets `inBackground`; the CI image smoke
/// check (symlinked) never does, so it always uses the GPU context.
enum CIRender {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var background = false
    private static let gpu = CIContext(options: [.useSoftwareRenderer: false])
    private static let cpu = CIContext(options: [.useSoftwareRenderer: true])

    /// True from the moment Hope goes to the background until it is back in front.
    static var inBackground: Bool {
        get { lock.lock(); defer { lock.unlock() }; return background }
        set { lock.lock(); background = newValue; lock.unlock() }
    }

    /// The context to render with right now.
    static var context: CIContext { inBackground ? cpu : gpu }
}

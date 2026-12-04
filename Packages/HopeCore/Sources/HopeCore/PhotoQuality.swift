import Foundation

/// Steps for chat and Studio photos (Graham's go, 2026-12-04): 28 instead of 20 on SDXL-family
/// models for finer detail, about 40% more drawing time. Settings > Photos > More detail (on by
/// default). Comics keep their locked look; SD 1.5 keeps its own count.
public enum PhotoQuality {
    public static let detailedSteps = 28

    public static func steps(base: Int, xl: Bool, enabled: Bool) -> Int {
        enabled && xl ? max(base, detailedSteps) : base
    }
}

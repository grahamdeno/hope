import XCTest
@testable import HopeCore

final class ShapeReleaseTests: XCTestCase {
    func testOnlyHerCharacterModelMovesToTheRebuiltPacks() {
        XCTAssertEqual(PrivateReleases.shapesTag(for: .character), "shapes-v2")
        // His private model and every other kind stay on shapes-v1.
        for kind in [ImageModelSpec.Kind.privateModel, .wai17, .sd15, .sdxl] {
            XCTAssertEqual(PrivateReleases.shapesTag(for: kind), PrivateReleases.shapesTag)
        }
        XCTAssertEqual(PrivateReleases.shapesTag, "shapes-v1")
    }
}

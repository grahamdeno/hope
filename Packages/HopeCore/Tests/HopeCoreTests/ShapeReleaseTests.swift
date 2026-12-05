import XCTest
@testable import HopeCore

final class ShapeReleaseTests: XCTestCase {
    func testOnlyHerCharacterModelMovesToTheRebuiltPacks() {
        // Her photo-real model's packs live in its own release, next to manifest.json.
        XCTAssertEqual(PrivateReleases.shapesTag(for: .character), CharacterModel.tag)
        XCTAssertEqual(PrivateReleases.shapesTag(for: .character), "wren-photo-v1")
        // His private model and every other kind stay on shapes-v1.
        for kind in [ImageModelSpec.Kind.privateModel, .wai17, .sd15, .sdxl] {
            XCTAssertEqual(PrivateReleases.shapesTag(for: kind), PrivateReleases.shapesTag)
        }
        XCTAssertEqual(PrivateReleases.shapesTag, "shapes-v1")
    }
}

import AppKit
import CoreGraphics
import Combine
import Foundation
import XCTest
@testable import LanraragiDesk

@MainActor
final class CoverThumbInvalidationTests: XCTestCase {
    func testDecodedOutcomeSetsErrorWhenThumbnailDecodeReturnsNil() {
        let failed = CoverThumb.decodedOutcome(for: nil)
        XCTAssertNil(failed.image)
        XCTAssertEqual(failed.errorText, "Decode failed")

        let validImage = NSImage(size: NSSize(width: 8, height: 8))
        let succeeded = CoverThumb.decodedOutcome(for: validImage)
        XCTAssertTrue(succeeded.image === validImage)
        XCTAssertNil(succeeded.errorText)
    }

    func testRequestKeysIsolateProfilesAndRevisions() {
        let profileA = UUID()
        let profileB = UUID()
        let base = makeRequest(profileID: profileA)
        let otherProfile = makeRequest(profileID: profileB)
        let updated = makeRequest(profileID: profileA, revision: 1)

        XCTAssertNotEqual(base, otherProfile)
        XCTAssertNotEqual(base.cacheKey, otherProfile.cacheKey)
        XCTAssertNotEqual(base, updated)
        XCTAssertNotEqual(base.cacheKey, updated.cacheKey)
    }

    func testInvalidationOnlyPublishesToMatchingProfileAndArchive() {
        let store = CoverThumbInvalidationStore()
        let profileA = UUID()
        let profileB = UUID()
        let identityA = CoverThumbIdentity(profileID: profileA, arcid: "a")
        let identityB = CoverThumbIdentity(profileID: profileB, arcid: "a")
        let identityOtherArchive = CoverThumbIdentity(profileID: profileA, arcid: "b")
        var receivedA = 0
        var receivedB = 0
        var receivedOtherArchive = 0
        var cancellables: Set<AnyCancellable> = []

        store.publisher(for: identityA)
            .sink { receivedA += 1 }
            .store(in: &cancellables)
        store.publisher(for: identityB)
            .sink { receivedB += 1 }
            .store(in: &cancellables)
        store.publisher(for: identityOtherArchive)
            .sink { receivedOtherArchive += 1 }
            .store(in: &cancellables)

        store.invalidate(profileID: profileA, arcid: "a")

        XCTAssertEqual(receivedA, 1)
        XCTAssertEqual(receivedB, 0)
        XCTAssertEqual(receivedOtherArchive, 0)

        store.invalidate(profileID: profileA, arcid: "a")
        XCTAssertEqual(receivedA, 2)
    }

    func testInvalidationEvictsEveryTargetVariantAndRetainsOtherIdentity() {
        let store = CoverThumbInvalidationStore()
        let profileA = UUID()
        let profileB = UUID()
        let targetBase = makeRequest(profileID: profileA)
        let targetRevision = makeRequest(profileID: profileA, revision: 1)
        let targetSizeVariant = CoverThumbRequestKey(
            profileID: profileA,
            arcid: "shared-arcid",
            size: CGSize(width: 112, height: 144),
            contentInset: 0,
            reloadToken: 3,
            revision: 0
        )
        let otherIdentity = makeRequest(profileID: profileB)
        let image = NSImage(size: CGSize(width: 8, height: 8))

        for request in [targetBase, targetRevision, targetSizeVariant, otherIdentity] {
            CoverThumbCache.insert(image, for: request)
            XCTAssertNotNil(CoverThumbCache.image(for: request))
        }

        store.invalidate(profileID: profileA, arcid: "shared-arcid")

        XCTAssertNil(CoverThumbCache.image(for: targetBase))
        XCTAssertNil(CoverThumbCache.image(for: targetRevision))
        XCTAssertNil(CoverThumbCache.image(for: targetSizeVariant))
        XCTAssertNotNil(CoverThumbCache.image(for: otherIdentity))

        store.invalidate(profileID: profileB, arcid: "shared-arcid")
        XCTAssertNil(CoverThumbCache.image(for: otherIdentity))
    }

    private func makeRequest(
        profileID: UUID = UUID(),
        arcid: String = "shared-arcid",
        revision: UInt64 = 0
    ) -> CoverThumbRequestKey {
        CoverThumbRequestKey(
            profileID: profileID,
            arcid: arcid,
            size: CGSize(width: 56, height: 72),
            contentInset: 4,
            reloadToken: 0,
            revision: revision
        )
    }
}

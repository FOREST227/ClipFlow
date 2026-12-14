import XCTest
@testable import ClipFlowApp

@MainActor
final class PaperDialRegressionTests: XCTestCase {
    func testAnOlderPinnedCardIsNotLabeledNow() {
        var old = ClipboardClassifier.makeItem(text: "已置顶的第一版", sourceApp: "测试",
                                                sourceBundleID: nil, autoProtectSecrets: false, existingItem: nil)
        old.createdAt = Date().addingTimeInterval(-86_400)
        old.capturedAt = old.createdAt
        old.pinned = true
        let new = ClipboardClassifier.makeItem(text: "更新后的版面", sourceApp: "测试",
                                               sourceBundleID: nil, autoProtectSecrets: false, existingItem: nil)
        let anchors = FolioTimeDialView.buildAnchors(for: [old, new])
        XCTAssertEqual(anchors.first?.label, "置顶")
        XCTAssertEqual(anchors.last?.label, "现在")
        XCTAssertEqual(anchors.map(\.index), [0, 1])
    }
}

import CryptoKit
import XCTest
@testable import ClipFlowApp

/// Evaluation only: never switch the application's writer or open a user's directory.
final class AttachmentShadowTests: XCTestCase {
    private struct Manifest: Codable {
        let row: ClipboardItem
        let attachmentDigest: String
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func restore(_ manifest: Data, from folder: URL) throws -> ClipboardItem {
        let index = try JSONDecoder().decode(Manifest.self, from: manifest)
        let bytes = try Data(contentsOf: folder.appendingPathComponent(index.attachmentDigest))
        guard digest(bytes) == index.attachmentDigest else { throw CocoaError(.fileReadCorruptFile) }
        var row = index.row
        row.extraTypes = try JSONDecoder().decode([ClipboardPasteboardType].self, from: bytes)
        return row
    }

    func testShadowRoundTripAndRollbackAfterPin() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var row = ClipboardClassifier.makeItem(text: "A\tB", sourceApp: "Test", sourceBundleID: nil,
                                              autoProtectSecrets: true, existingItem: nil)
        row.extraTypes = [
            .init(type: "com.microsoft.Excel.xml", data: Data(repeating: 65, count: 1_048_576)),
            .init(type: "public.utf8-plain-text", data: Data(row.fullText.utf8))
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let legacy = try encoder.encode([row])
        let old = root.appendingPathComponent("history.json")
        try legacy.write(to: old)
        var metadata = row
        let blob = try encoder.encode(try XCTUnwrap(metadata.extraTypes))
        metadata.extraTypes = nil
        let id = digest(blob)
        let attachment = root.appendingPathComponent(id)
        let first = try encoder.encode(Manifest(row: metadata, attachmentDigest: id))
        XCTAssertThrowsError(try restore(first, from: root))
        try blob.write(to: attachment, options: .atomic)
        XCTAssertEqual(try restore(first, from: root), row)
        row.pinned = true
        row.pinnedAt = Date()
        metadata.pinned = true
        metadata.pinnedAt = row.pinnedAt
        let next = try encoder.encode(Manifest(row: metadata, attachmentDigest: id))
        let reversed = try restore(next, from: root)
        XCTAssertEqual(reversed, row)
        XCTAssertEqual(try encoder.encode([reversed]), try encoder.encode([row]))
        try Data([0]).write(to: attachment, options: .atomic)
        XCTAssertThrowsError(try restore(next, from: root))
        XCTAssertEqual(try Data(contentsOf: old), legacy)
        print("SHADOW legacy=\(legacy.count) attachment=\(blob.count) pin_manifest=\(next.count) bytes")
    }
}

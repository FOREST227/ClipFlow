import AppKit
import XCTest
@testable import ClipFlowApp

@MainActor
final class PasteSafetyRegressionTests: XCTestCase {
    private func fixture() throws -> (ClipFlowStore, NSPasteboard) {
        let name = "PasteSafety." + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let board = NSPasteboard.withUniqueName()
        let store = ClipFlowStore(storageDirectory: root, defaults: defaults,
                                  payloadRepository: MemorySensitivePayloadRepository(),
                                  accessibility: RecordingAccessibilityTrust(trusted: true))
        addTeardownBlock {
            store.flushPendingPersistenceForTests()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        return (store, board)
    }

    func testExcelUnavailableNeverSubstitutesAnOrdinaryPaste() throws {
        let (store, board) = try fixture()
        let running = ExcelAvailability.isRunning
        defer { ExcelAvailability.isRunning = running }
        ExcelAvailability.isRunning = { false }
        store.ingestCopiedText("A\tB", sourceApp: "Test", sourceBundleID: nil)
        let item = try XCTUnwrap(store.items.first)
        var sent = 0
        let service = PasteService(store: store, pasteboard: board, commitPaste: { _ in sent += 1 })
        service.insertIntoExcel(item, shift: .right) { _ in XCTFail("Excel unavailable"); return .failed }
        XCTAssertEqual(sent, 0)
        XCTAssertFalse(store.lastCaptureStatus.contains("已改为普通粘贴"))
    }

    func testFailedImageRestorePreservesPreviousClipboard() throws {
        let (store, board) = try fixture()
        store.ingestCopiedImage(Data([0, 1]), size: CGSize(width: 1, height: 1), sourceApp: "Test", sourceBundleID: nil)
        let item = try XCTUnwrap(store.items.first)
        board.clearContents()
        XCTAssertTrue(board.setString("keep", forType: .string))
        let revision = board.changeCount
        let service = PasteService(store: store, pasteboard: board, commitPaste: { _ in XCTFail() })
        service.paste(item, preferredTarget: nil)
        XCTAssertFalse(service.copyToClipboard(item))
        XCTAssertEqual(board.changeCount, revision)
        XCTAssertEqual(board.string(forType: .string), "keep")
    }

    func testDeletedRowCannotInsertBlankCells() throws {
        let (store, board) = try fixture()
        let running = ExcelAvailability.isRunning, application = ExcelAvailability.application
        defer { ExcelAvailability.isRunning = running; ExcelAvailability.application = application }
        ExcelAvailability.isRunning = { true }
        ExcelAvailability.application = { nil }
        store.ingestCopiedText("A\tB", sourceApp: "Test", sourceBundleID: nil)
        let item = try XCTUnwrap(store.items.first)
        store.delete(item.id)
        let service = PasteService(store: store, pasteboard: board, commitPaste: { _ in XCTFail() })
        service.insertIntoExcel(item, shift: .down) { _ in XCTFail("deleted item"); return .failed }
        XCTAssertTrue(store.lastCaptureStatus.contains("已删除"))
    }

    func testDispatchIsNotReceipt() throws {
        let (store, board) = try fixture()
        var sent = 0
        let service = PasteService(store: store, pasteboard: board, commitPaste: { _ in sent += 1 })
        service.pastePlainText("sample", preferredTarget: nil)
        XCTAssertEqual(sent, 1)
        XCTAssertTrue(store.lastCaptureStatus.contains("请求"))
        XCTAssertFalse(store.lastCaptureStatus.contains("已粘贴"))
    }
}

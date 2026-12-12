import CryptoKit
import SwiftUI
import XCTest
@testable import ClipFlowApp

private final class FakeHistoryKeys: HistoryKeyProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(Bool, Bool)] = []
    private let key = SymmetricKey(size: .bits256)
    private let reject: Bool
    init(reject: Bool = false) { self.reject = reject }
    var prompts: [Bool] { lock.withLock { calls.map { $0.1 } } }
    var creationRequests: [Bool] { lock.withLock { calls.map { $0.0 } } }
    func open(create: Bool, interactive: Bool) throws -> SymmetricKey {
        lock.withLock { calls.append((create, interactive)) }
        if reject { throw HistoryVaultError.locked }
        return key
    }
}

@MainActor
final class PrivateHistoryVaultTests: XCTestCase {
    private func fixture() throws -> (URL, UserDefaults) {
        let name = "VaultTests." + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.set(false, forKey: ClipFlowStore.Keys.iCloudSyncEnabled)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        return (root,defaults)
    }

    private func make(_ root: URL, _ defaults: UserDefaults, _ keys: FakeHistoryKeys,
                      legacy: SensitivePayloadRepository = MemorySensitivePayloadRepository()) -> ClipFlowStore {
        let vault = PrivateHistoryVault(directory: root.appendingPathComponent("private"), provider: keys, legacy: legacy)
        return ClipFlowStore(storageDirectory: root, defaults: defaults, syncDirectory: root.appendingPathComponent("docs"),
            payloadRepository: vault, accessibility: RecordingAccessibilityTrust(trusted: false))
    }

    func testOneOptInAndSilentReopenAcrossElevenRows() async throws {
        let (root, defaults) = try fixture()
        let keys = FakeHistoryKeys()
        let first = make(root, defaults, keys)
        first.start()
        XCTAssertTrue(keys.prompts.isEmpty)
        first.requestPermission(.privateHistory)
        first.requestPermission(.privateHistory)
        await first.vaultTask?.value
        first.requestPermission(.privateHistory)
        first.dismissStartupPermissionReport()
        XCTAssertEqual(keys.prompts, [true])
        for n in 0..<11 {
            first.ingestCopiedText("synthetic-private-\(n)", sourceApp: "Example", sourceBundleID: "com.apple.Passwords")
        }
        first.flushPendingPersistenceForTests()
        XCTAssertEqual(first.items.count, 11)
        XCTAssertEqual(keys.prompts, [true])
        let raw = try Data(contentsOf: first.historyURL)
        XCTAssertNil(raw.range(of: Data("synthetic-private".utf8)))
        let files = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("private"),
                                                                includingPropertiesForKeys: nil)
        XCTAssertEqual(files.filter { $0.pathExtension == "sealed" }.count, 11)
        for file in files { XCTAssertNil(try Data(contentsOf: file).range(of: Data("synthetic-private".utf8))) }
        let reopened = make(root, defaults, keys)
        reopened.start()
        defer { reopened.flushPendingPersistenceForTests() }
        await reopened.vaultTask?.value
        XCTAssertNil(reopened.startupPermissionReport)
        XCTAssertEqual(reopened.items.count, 11)
        XCTAssertTrue(reopened.items.allSatisfy(\.needsExplicitReveal))
        for item in reopened.items {
            reopened.toggleReveal(item.id)
            await reopened.pendingReveal?.value
            XCTAssertEqual(reopened.item(withID: item.id)?.fullText, first.item(withID: item.id)?.fullText)
        }
        XCTAssertEqual(keys.prompts, [true, false])
        XCTAssertEqual(keys.creationRequests, [true, false])
        XCTAssertTrue(SensitivePayloadStore.itemsForSyncedDocument(reopened.items).isEmpty)
        XCTAssertTrue(reopened.hudItems(matching: "synthetic-private").isEmpty)
    }

    func testSkipOrRefusalDoesNotPersistPlaintextOrRepeat() async throws {
        let (root,defaults) = try fixture()
        let keys = FakeHistoryKeys(reject: true)
        let store = make(root,defaults,keys)
        store.start()
        store.requestPermission(.privateHistory)
        await store.vaultTask?.value
        store.dismissStartupPermissionReport()
        store.ingestCopiedText("private fixture", sourceApp: "Example", sourceBundleID: "com.apple.Passwords")
        store.ingestCopiedText("shopping", sourceApp: "Example", sourceBundleID: nil)
        store.flushPendingPersistenceForTests()
        let disk = try JSONDecoder().decode([ClipboardItem].self, from: Data(contentsOf: store.historyURL))
        XCTAssertEqual(disk.map(\.fullText), ["shopping"])
        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(keys.prompts, [true])
        XCTAssertFalse(store.vaultConfigured)
    }

    func testImportedLegacyRecordIsReusedWithoutReadingAnother() async throws {
        let (root,defaults) = try fixture()
        let legacy = MemorySensitivePayloadRepository()
        let old = ClipFlowStore(storageDirectory: root, defaults: defaults, payloadRepository: legacy)
        for value in ["private one", "private two"] {
            old.ingestCopiedText(value, sourceApp: "Example", sourceBundleID: "com.apple.Passwords")
        }
        old.flushPendingPersistenceForTests()
        let keys = FakeHistoryKeys()
        let store = make(root, defaults, keys, legacy: legacy)
        store.requestPermission(.privateHistory)
        await store.vaultTask?.value
        let row = try XCTUnwrap(store.items.first)
        store.toggleReveal(row.id)
        XCTAssertNil(store.pendingReveal)
        XCTAssertTrue(store.items.allSatisfy(\.needsExplicitReveal))
        store.requestReveal(row, importLegacy: true)
        await store.pendingReveal?.value
        XCTAssertEqual(store.item(withID: row.id)?.fullText, "private two")
        store.flushPendingPersistenceForTests()
        legacy.loadFailure = SensitivePayloadTestFailure()
        let reopened = make(root, defaults, keys, legacy: legacy)
        reopened.start()
        await reopened.vaultTask?.value
        reopened.toggleReveal(row.id)
        await reopened.pendingReveal?.value
        XCTAssertEqual(reopened.item(withID: row.id)?.fullText, "private two")
        XCTAssertTrue(reopened.items[1].needsExplicitReveal)
        reopened.flushPendingPersistenceForTests()
    }

    func testCannotSwapRecordsOrReplaceKeyWhenDataExists() async throws {
        let (root,_) = try fixture()
        let directory = root.appendingPathComponent("vault")
        let keys = FakeHistoryKeys()
        let vault = PrivateHistoryVault(directory: directory, provider: keys, legacy: MemorySensitivePayloadRepository())
        try await vault.open(interactive: true, configured: false)
        for id in ["vault1.a", "vault1.b"] {
            try vault.save(SensitivePayload(fullText: "demo", snippet: "demo"), account: id)
        }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "sealed" }
        XCTAssertEqual(files.count, 2)
        let x = try Data(contentsOf: files[0]), y = try Data(contentsOf: files[1])
        XCTAssertNotEqual(x, y)
        try y.write(to: files[0])
        try x.write(to: files[1])
        XCTAssertThrowsError(try vault.load(account: "vault1.a"))
        let otherKeys = FakeHistoryKeys()
        let other = PrivateHistoryVault(directory: directory, provider: otherKeys, legacy: MemorySensitivePayloadRepository())
        do { try await other.open(interactive: true, configured: false); XCTFail("Wrong key") }
        catch { XCTAssertFalse(other.ready) }
        XCTAssertEqual(otherKeys.creationRequests, [false])
        XCTAssertEqual(try Data(contentsOf: files[0]), y)
    }

    func testOptionalDocumentProbeNeverEnablesSync() throws {
        let (root,defaults) = try fixture()
        let store = make(root,defaults,FakeHistoryKeys())
        store.start()
        defer { store.flushPendingPersistenceForTests() }
        let folder = root.appendingPathComponent("docs/ClipFlow")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        store.requestPermission(.documents)
        XCTAssertEqual(store.documentsAuthorized,true)
        XCTAssertFalse(store.iCloudSyncEnabled)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    func testPermissionPanelFitsCompactAndRegularWindow() throws {
        _ = NSApplication.shared
        let (root,defaults) = try fixture()
        let store = make(root,defaults,FakeHistoryKeys())
        store.start()
        defer { store.flushPendingPersistenceForTests() }
        let report = try XCTUnwrap(store.startupPermissionReport)
        for dark in [false,true] {
            let size = NSSize(width: dark ? 490 : 550, height: dark ? 470 : 610)
            let scheme: ColorScheme = dark ? .dark : .light
            let panel = StartupPermissionOverlay(store: store, report: report, palette: .resolve(for: scheme))
                .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: panel)
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            XCTAssertGreaterThanOrEqual(bitmap.pixelsWide, Int(size.width))
            if let location = ProcessInfo.processInfo.environment["CLIPFLOW_PANEL_PREVIEW"] {
                let file = URL(fileURLWithPath: location).appendingPathComponent(dark ? "dark.png" : "light.png")
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: file)
            }
        }
    }
}

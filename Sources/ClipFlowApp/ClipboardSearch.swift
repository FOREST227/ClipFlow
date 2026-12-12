import Foundation

/// Searchable fields only. Protected records contribute safe metadata, never their bodies.
enum ClipboardSearch {
    static func normalize(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().precomposedStringWithCanonicalMapping
    }

    struct Fields {
        private let terms: [Data]
        init(_ item: ClipboardItem) {
            var safe = [item.title, item.sourceApp, item.labels.joined(separator: " ")]
            if !item.isSensitive && item.secretPayloadRef == nil && item.secretPayloadUnavailable != true {
                safe.append(item.fullText)
                if !item.fullText.hasPrefix(item.snippet) { safe.append(item.snippet) }
            }
            // Normalize once; compare UTF-8 literals without running collation per field.
            // Separate fields preserve the original substring boundaries.
            terms = safe.map { Data($0.lowercased().precomposedStringWithCanonicalMapping.utf8) }
        }
        func matches(_ needle: Data) -> Bool {
            needle.isEmpty || terms.contains { $0.range(of: needle) != nil }
        }
    }

    static func matches(_ item: ClipboardItem, query: String) -> Bool {
        Fields(item).matches(Data(normalize(query).utf8))
    }
}

/// Revision-local read model. Only positions and approved search fields are indexed.
/// No payloads in the result cache. Expiry invalidates it even before the next monitor poll.
@MainActor
final class HistoryQueryIndex {
    private var revision: Int?
    private var expiresAt = Date.distantPast
    private var ordered: [Int] = []
    private var fields: [ClipboardSearch.Fields]?
    private var lastQuery: String?
    private var matches: [Int] = []

    func rows(_ items: [ClipboardItem], revision: Int, query: String = "", at now: Date = Date()) -> [ClipboardItem] {
        if self.revision != revision || now >= expiresAt {
            self.revision = revision
            fields = nil
            matches.removeAll(keepingCapacity: true)
            lastQuery = nil
            expiresAt = .distantFuture
            ordered = items.indices.filter { index in
                let row = items[index]
                guard !row.isExpired(at: now) else { return false }
                if row.autoExpire, let end = row.expiresAt { expiresAt = min(expiresAt, end) }
                return true
            }.sorted { ClipboardItemOrder.isBefore(items[$0], items[$1]) }
        }
        let term = ClipboardSearch.normalize(query)
        if term.isEmpty { return ordered.map { items[$0] } }
        if lastQuery != term {
            if fields == nil { fields = ordered.map { ClipboardSearch.Fields(items[$0]) } }
            matches = []
            let needle = Data(term.utf8)
            if let fields {
                for i in fields.indices where fields[i].matches(needle) { matches.append(ordered[i]) }
            }
            lastQuery = term
        }
        return matches.map { items[$0] }
    }
}

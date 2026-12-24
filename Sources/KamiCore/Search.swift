import Foundation

public struct IndexChunk: Codable, Equatable, Sendable {
    public var text: String
    public var vector: [Float]
    public init(text: String, vector: [Float]) { self.text = text; self.vector = vector }

    /// The numbers are stored as bytes, which read many times faster than text. Older files hold them as a list.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        guard let d = try? c.decode(Data.self, forKey: .vector) else { vector = try c.decode([Float].self, forKey: .vector); return }
        vector = d.withUnsafeBytes { b in (0..<b.count / 4).map { Float(bitPattern: UInt32(littleEndian: b.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) } }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        try c.encode(vector.map(\.bitPattern.littleEndian).withUnsafeBytes { Data($0) }, forKey: .vector)
    }
    private enum CodingKeys: String, CodingKey { case text, vector }
}

public struct IndexEntry: Codable, Equatable, Sendable {
    public var docID: UUID
    public var model: String
    public var modified: Date
    public var chunks: [IndexChunk]
    public init(docID: UUID, model: String, modified: Date, chunks: [IndexChunk]) {
        self.docID = docID; self.model = model; self.modified = modified; self.chunks = chunks
    }
}

/// How an embedding model expects its input, and how similar a real match has to be.
public struct EmbeddingProfile: Equatable, Sendable {
    public var query = "", document = ""
    /// Lowest cosine similarity that counts as a match.
    public var threshold = 0.45

    public static func of(_ model: String) -> EmbeddingProfile {
        if model.contains("nomic-embed-text") {
            // Measured with short English notes: related pages score 0.54 and up, unrelated ones up to 0.47.
            return EmbeddingProfile(query: "search_query: ", document: "search_document: ", threshold: 0.5)
        }
        if model.contains("embeddinggemma") { return EmbeddingProfile(query: "task: search result | query: ", document: "title: none | text: ") }
        if model.contains("mxbai-embed") { return EmbeddingProfile(query: "Represent this sentence for searching relevant passages: ") }
        return EmbeddingProfile()
    }
    /// Stored with each index entry. A change in how text is prepared makes older entries stale.
    public static func indexKey(_ model: String) -> String { model + "#2" }
}

public struct SearchHit: Identifiable, Equatable, Sendable {
    public var id: UUID { docID }
    public let docID: UUID
    public let score: Double
    public let snippet: String
}

public enum Search {
    /// Splits text into pieces of roughly `size` characters at line breaks.
    public static func chunks(_ text: String, size: Int = 900) -> [String] {
        var out: [String] = [], cur = ""
        for line in text.components(separatedBy: "\n") {
            var rest = Substring(line)
            if !cur.isEmpty, cur.count + rest.count > size { out.append(cur); cur = "" }
            while rest.count > size { out.append(String(rest.prefix(size))); rest = rest.dropFirst(size) }
            cur += (cur.isEmpty ? "" : "\n") + rest
        }
        if !cur.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(cur) }
        return out
    }

    public static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        let d = (na * nb).squareRoot()
        return d > 0 ? Double(dot / d) : 0
    }

    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    /// Matches documents holding every word of the query; matches in the title rank first.
    public static func keyword(_ query: String, in docs: [Doc]) -> [SearchHit] { keyword(query, in: docs) { let t = $0.plainText; return (t, fold(t)) } }
    /// `text` gives a page's text, as it is and folded. Returns nothing once the task is cancelled.
    static func keyword(_ query: String, in docs: [Doc], text: (Doc) -> (String, String)) -> [SearchHit] {
        let words = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let hits = docs.compactMap { d -> SearchHit? in
            if Task.isCancelled { return nil }
            let title = fold(d.title), tags = fold(d.tags.joined(separator: " ")), (text, body) = text(d)
            var score = 0.0
            for w in words {
                let t = title.contains(w), g = tags.contains(w), b = body.contains(w)
                guard t || g || b else { return nil }
                score += (t ? 5 : 0) + (g ? 3 : 0) + (b ? 1 : 0)
            }
            if title.hasPrefix(words[0]) { score += 2 }
            return SearchHit(docID: d.id, score: score, snippet: snippet(text, words[0]))
        }
        return Task.isCancelled ? [] : hits.sorted { $0.score > $1.score }
    }

    static func snippet(_ text: String, _ word: String) -> String {
        guard let r = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) else { return String(text.prefix(140)) }
        let start = text.index(r.lowerBound, offsetBy: -50, limitedBy: text.startIndex) ?? text.startIndex
        return (start > text.startIndex ? "…" : "") + text[start...].prefix(160).replacingOccurrences(of: "\n", with: " ")
    }

    public static func semantic(_ query: [Float], in index: [IndexEntry], limit: Int = 12, threshold: Double) -> [SearchHit] {
        index.compactMap { e -> SearchHit? in
            guard let best = e.chunks.map({ (cosine(query, $0.vector), $0.text) }).max(by: { $0.0 < $1.0 }), best.0 >= threshold else { return nil }
            return SearchHit(docID: e.docID, score: best.0, snippet: best.1)
        }.sorted { $0.score > $1.score }.prefix(limit).map { $0 }
    }

    /// Reciprocal rank fusion of several result lists.
    public static func merge(_ lists: [[SearchHit]], limit: Int = 20) -> [SearchHit] {
        var score: [UUID: Double] = [:], first: [UUID: SearchHit] = [:], order: [UUID] = []
        for l in lists { for (i, h) in l.enumerated() { score[h.docID, default: 0] += 1 / Double(20 + i); if first[h.docID] == nil { first[h.docID] = h; order.append(h.docID) } } }
        // Equal scores keep the order of the lists, so an exact title match stays on top.
        return order.enumerated().sorted { (score[$0.element]!, -$0.offset) > (score[$1.element]!, -$1.offset) }.prefix(limit)
            .map { SearchHit(docID: $0.element, score: score[$0.element]!, snippet: first[$0.element]!.snippet) }
    }
}

/// Searches away from the main thread. It keeps the text of each page and reads it again only after a change;
/// arrays that nobody touched compare at once.
public actor SearchCache {
    private var known: [UUID: (blocks: [Block], board: [BoardItem]?, collection: CollectionData?, text: String, folded: String)] = [:]
    public init() {}
    public func keyword(_ query: String, in docs: [Doc]) -> [SearchHit] {
        if known.count > docs.count { let ids = Set(docs.map(\.id)); known = known.filter { ids.contains($0.key) } }
        return Search.keyword(query, in: docs) { d in
            if let k = known[d.id], k.blocks == d.blocks, k.board == d.board, k.collection == d.collection { return (k.text, k.folded) }
            let t = d.plainText, f = Search.fold(t)
            known[d.id] = (d.blocks, d.board, d.collection, t, f)
            return (t, f)
        }
    }
}

public extension SearchHit {
    static func recent(_ d: Doc) -> SearchHit { SearchHit(docID: d.id, score: 0, snippet: "") }
}

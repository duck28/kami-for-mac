import Foundation

/// A version such as 1.4.2. Missing parts count as 0.
public struct Version: Comparable, Sendable, CustomStringConvertible {
    public let parts: [Int]
    /// Reads "1.4", "v1.4.2" and the like; nil for anything else, including pre-releases.
    public init?(_ s: String) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines), l = (t.lowercased().hasPrefix("v") ? String(t.dropFirst()) : t).components(separatedBy: ".")
        let n = l.compactMap { $0.allSatisfy { $0.isASCII && $0.isNumber } ? Int($0) : nil }
        guard n.count == l.count, (1...3).contains(n.count) else { return nil }
        parts = n + Array(repeating: 0, count: 3 - n.count)
    }
    public var description: String { parts.map(String.init).joined(separator: ".") }
    public static func < (a: Version, b: Version) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

/// A published version on GitHub.
public struct Release: Equatable, Sendable {
    public let version: Version, page: URL, download: URL

    /// Reads GitHub's answer for the latest release. Links to anywhere but this project's releases are not accepted.
    public init?(github data: Data, project: String) {
        struct Answer: Decodable { struct Asset: Decodable { let name: String, browser_download_url: String }; let tag_name: String, html_url: String, draft: Bool, prerelease: Bool, assets: [Asset] }
        func link(_ s: String) -> URL? { s.hasPrefix("https://github.com/\(project)/releases/") ? URL(string: s) : nil }
        guard let a = try? JSONDecoder().decode(Answer.self, from: data), !a.draft, !a.prerelease, let v = Version(a.tag_name), let p = link(a.html_url) else { return nil }
        version = v; page = p; download = a.assets.first { $0.name.lowercased().hasSuffix(".dmg") }.flatMap { link($0.browser_download_url) } ?? p
    }
}

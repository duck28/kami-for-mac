import Foundation
import Testing
@testable import KamiCore

@Suite struct VersionTests {
    @Test func comparing() throws {
        #expect(try #require(Version("v0.2.0")) > #require(Version("0.1.9")))
        #expect(try #require(Version("0.10")) > #require(Version("0.9.5")))
        #expect(Version("1") == Version("v1.0.0"))
        for bad in ["", "v", "1.0-beta", "1..2", "1.2.3.4", "one", "-1.0"] { #expect(Version(bad) == nil, "\(bad)") }
    }
    @Test func reading() throws {
        func answer(_ tag: String = "v0.2.0", draft: Bool = false, pre: Bool = false, host: String = "https://github.com/duck28/kami-for-mac") -> Data {
            Data(#"{"tag_name":"\#(tag)","html_url":"\#(host)/releases/tag/\#(tag)","draft":\#(draft),"prerelease":\#(pre),"assets":[{"name":"notes.txt","browser_download_url":"\#(host)/releases/download/x/notes.txt"},{"name":"Kami-0.2.0-mac.dmg","browser_download_url":"\#(host)/releases/download/x/Kami-0.2.0-mac.dmg"}]}"#.utf8)
        }
        let p = "duck28/kami-for-mac", r = try #require(Release(github: answer(), project: p))
        #expect(r.version == Version("0.2.0") && r.download.lastPathComponent == "Kami-0.2.0-mac.dmg")
        #expect(Release(github: answer(draft: true), project: p) == nil)
        #expect(Release(github: answer(pre: true), project: p) == nil)
        #expect(Release(github: answer(host: "https://example.com/duck28/kami-for-mac"), project: p) == nil)
        #expect(Release(github: Data("{}".utf8), project: p) == nil)
    }
}

import CommonCrypto
import CryptoKit
import Foundation

public struct HTMLOptions: Sendable {
    public var showTitle = true
    public var contents = false
    public var footer = false
    public var indexable = false
    public var password = ""
    public init() {}
}

/// Writes a document as one self-contained web page, optionally encrypted with a password.
public enum HTMLExport {
    public static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func safeURL(_ u: String) -> String? {
        guard let s = URL(string: u)?.scheme?.lowercased(), ["http", "https", "mailto", "tel"].contains(s) else { return nil }
        return escape(u)
    }

    static func inline(_ text: String) -> String {
        InlineMarkdown.runs(text).map { run, styles in
            var h = escape(run).replacingOccurrences(of: "\n", with: "<br>")
            for s in styles.reversed() {
                switch s {
                case .bold: h = "<strong>\(h)</strong>"
                case .italic: h = "<em>\(h)</em>"
                case .strike: h = "<s>\(h)</s>"
                case .code: h = "<code>\(h)</code>"
                case .highlight: h = "<mark>\(h)</mark>"
                case .link(let u): if let u = safeURL(u) { h = "<a href=\"\(u)\">\(h)</a>" }
                }
            }
            return h
        }.joined()
    }

    static func hex(_ s: String) -> String { s.count == 6 && s.allSatisfy(\.isHexDigit) ? "#" + s : "#3A5488" }

    static func body(_ doc: Doc, _ o: HTMLOptions, asset: (String) -> Data?, title: (UUID) -> String?) -> String {
        var h = ""
        if o.showTitle { h += "<h1 class=\"title\">\(escape((doc.icon.map { $0 + " " } ?? "") + doc.displayTitle))</h1>" }
        let heads = doc.blocks.filter { [.h1, .h2, .h3].contains($0.kind) && !$0.text.isEmpty }
        if o.contents, !heads.isEmpty {
            h += "<nav>" + heads.map { "<a class=\"\($0.kind.rawValue)\" href=\"#\($0.id)\">\(escape(InlineMarkdown.plain($0.text)))</a>" }.joined() + "</nav>"
        }
        var blocks = doc.blocks
        if let c = doc.collection {
            var t = Block(.table)
            t.table = [["Title"] + c.properties.map(\.name)] + c.visibleItems.map { i in [i.title] + c.properties.map { i.value($0) } }
            blocks = [t]
        }
        var counters: [Int: Int] = [:]
        for b in blocks {
            if b.kind != .numbered { counters[b.indent] = 0 }
            for k in counters.keys where k > b.indent { counters[k] = 0 }
            let t = inline(b.text)
            let inner: String
            switch b.kind {
            case .text: inner = "<p>\(t.isEmpty ? "&nbsp;" : t)</p>"
            case .h1, .h2, .h3: inner = "<\(["h1": "h2", "h2": "h3", "h3": "h4"][b.kind.rawValue]!) id=\"\(b.id)\">\(t)</\(["h1": "h2", "h2": "h3", "h3": "h4"][b.kind.rawValue]!)>"
            case .bullet, .toggle: inner = "<div class=\"li\"><i>•</i><span>\(t)</span></div>"
            case .numbered: counters[b.indent, default: 0] += 1; inner = "<div class=\"li\"><i>\(counters[b.indent]!).</i><span>\(t)</span></div>"
            case .task:
                let done = b.task?.state == .done
                inner = "<div class=\"li\(done ? " done" : "")\"><i>\(done ? "☑" : "☐")</i><span>\(t)</span></div>"
            case .quote: inner = "<blockquote>\(t)</blockquote>"
            case .callout: inner = "<aside>\(t)</aside>"
            case .code: inner = "<pre><code>\(escape(b.text))</code></pre>"
            case .divider: inner = "<hr>"
            case .image:
                if let a = b.asset, let d = asset(a) {
                    let ext = (a as NSString).pathExtension.lowercased()
                    let mime = ["jpg": "jpeg", "svg": "svg+xml"][ext] ?? ext
                    inner = "<figure><img alt=\"\(escape(b.text))\" src=\"data:image/\(mime);base64,\(d.base64EncodedString())\"><figcaption>\(t)</figcaption></figure>"
                } else { inner = "" }
            case .file: inner = "<p class=\"card\">📎 \(t)</p>"
            case .bookmark: inner = safeURL(b.url ?? "").map { "<p class=\"card\"><a href=\"\($0)\">\(b.text.isEmpty ? $0 : t)</a></p>" } ?? ""
            case .page: inner = "<p class=\"card\">\(escape(b.ref.flatMap(title) ?? "Untitled"))</p>"
            case .table:
                let rows = b.table ?? []
                inner = "<table>" + rows.enumerated().map { i, r in
                    "<tr>" + r.map { i == 0 ? "<th>\(inline($0))</th>" : "<td>\(inline($0))</td>" }.joined() + "</tr>"
                }.joined() + "</table>"
            }
            h += b.indent > 0 ? "<div style=\"margin-left:\(b.indent * 24)px\">\(inner)</div>" : inner
        }
        if o.footer { h += "<footer>Written in Kami</footer>" }
        return h
    }

    public static func page(_ doc: Doc, options o: HTMLOptions, asset: (String) -> Data?, title: (UUID) -> String?) throws -> String {
        var content = body(doc, o, asset: asset, title: title)
        var pageTitle = doc.displayTitle
        if !o.password.isEmpty { content = try locked(content, password: o.password); pageTitle = "Protected page" }
        let font = ["serif": "ui-serif,Georgia,serif", "rounded": "ui-rounded,system-ui,sans-serif", "mono": "ui-monospace,Menlo,monospace"][doc.style.font.rawValue] ?? "system-ui,sans-serif"
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">\
        \(o.indexable && o.password.isEmpty ? "" : "<meta name=\"robots\" content=\"noindex\">")<title>\(escape(pageTitle))</title><style>
        :root{--a:\(hex(doc.style.accent));--p:\(hex(doc.style.paper));--t:#22252b;--m:#6b7078}
        @media(prefers-color-scheme:dark){:root{--p:\(hex(doc.style.paperDark));--t:#e8e8ea;--m:#9a9ea6}a,nav a,.li i{filter:brightness(1.5)}}
        body{margin:0;background:var(--p);color:var(--t);font:17px/1.6 \(font)}main{max-width:\(doc.style.wide ? 960 : 700)px;margin:auto;padding:64px 24px}
        .title{font-size:2.2em;line-height:1.2;margin:0 0 .8em}h2{margin:1.6em 0 .4em}h3,h4{margin:1.3em 0 .3em}p{margin:.5em 0}a{color:var(--a)}
        .li{display:flex;gap:.6em;margin:.25em 0}.li i{font-style:normal;color:var(--a);min-width:1.1em}.done span{color:var(--m);text-decoration:line-through}
        blockquote{margin:1em 0;padding-left:1em;border-left:3px solid var(--a);font-style:italic}aside,.card{padding:.8em 1em;border-radius:10px;background:color-mix(in srgb,var(--a) 10%,transparent)}
        pre{padding:1em;border-radius:10px;overflow:auto;background:color-mix(in srgb,var(--t) 7%,transparent);font-size:14px}mark{background:#f3d98b}
        img{max-width:100%;border-radius:10px}figure{margin:1em 0}figcaption,footer{color:var(--m);font-size:.85em}table{border-collapse:collapse;width:100%;margin:1em 0}
        th,td{border:1px solid color-mix(in srgb,var(--t) 18%,transparent);padding:.45em .7em;text-align:left}nav{display:grid;gap:.2em;margin-bottom:2em}nav .h2{margin-left:1em}nav .h3{margin-left:2em}
        hr{border:0;border-top:1px solid color-mix(in srgb,var(--t) 20%,transparent);margin:2em 0}input,button{font:inherit;padding:.5em .8em}footer{margin-top:4em}
        </style></head><body><main id="main">\(content)</main></body></html>
        """
    }

    static let rounds: UInt32 = 310_000

    public static func key(_ password: String, salt: Data) throws -> SymmetricKey {
        var out = Data(count: 32)
        let status = out.withUnsafeMutableBytes { o in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.utf8.count, s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, o.bindMemory(to: UInt8.self).baseAddress, 32)
            }
        }
        guard status == kCCSuccess else { throw CocoaError(.featureUnsupported) }
        return SymmetricKey(data: out)
    }

    static func locked(_ html: String, password: String) throws -> String {
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let box = try AES.GCM.seal(Data(html.utf8), using: key(password, salt: salt))
        let payload = box.combined!.base64EncodedString()
        return """
        <form id="f"><p>This page is protected.</p><input id="p" type="password" placeholder="Password" autofocus> <button>Open</button><p id="e"></p></form><script>
        const D="\(payload)",S="\(salt.base64EncodedString())",B=s=>Uint8Array.from(atob(s),c=>c.charCodeAt(0));
        document.getElementById("f").onsubmit=async e=>{e.preventDefault();try{const d=B(D),k0=await crypto.subtle.importKey("raw",new TextEncoder().encode(document.getElementById("p").value),"PBKDF2",false,["deriveKey"]);
        const k=await crypto.subtle.deriveKey({name:"PBKDF2",salt:B(S),iterations:\(rounds),hash:"SHA-256"},k0,{name:"AES-GCM",length:256},false,["decrypt"]);
        const o=await crypto.subtle.decrypt({name:"AES-GCM",iv:d.slice(0,12)},k,d.slice(12));document.getElementById("main").innerHTML=new TextDecoder().decode(o)}catch{document.getElementById("e").textContent="That password doesn't open this page."}};
        </script>
        """
    }
}

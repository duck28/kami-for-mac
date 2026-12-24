import KamiCore
import SwiftUI

struct ImageBlock: View {
    let block: Block
    @ObservedObject var model: EditorModel
    @State private var image: NSImage?
    @State private var busy = false
    private var url: URL? { block.asset.flatMap { model.state.store?.asset($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: min(CGFloat(block.width ?? 1) * 680, max(image.size.width, 120)))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .topTrailing) { if busy { ProgressView().controlSize(.small).padding(8).background(.regularMaterial, in: Circle()).padding(8) } }
                    .onTapGesture(count: 2) { if let url { AppState.openFile(url) } }
                    .onTapGesture { model.select(block.id, extend: false) }
                    .contextMenu {
                        Button("Describe with AI", systemImage: "sparkles") { describe("Describe this image in two or three sentences.") }
                        Button("Read text with AI", systemImage: "sparkles.rectangle.stack") { describe("Transcribe all text in this image as Markdown. Return only the text.") }
                        Button("Extract text", systemImage: "text.viewfinder") { extract() }
                        Divider()
                        Menu("Size") { ForEach([("Small", 0.35), ("Medium", 0.65), ("Full", 1.0)], id: \.0) { n, w in Button(n) { model.update(block.id) { $0.width = w } } } }
                        Button("Show in Finder") { if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                        Button("Delete", role: .destructive) { model.remove([block.id]) }
                    }
                    .accessibilityLabel(block.text.isEmpty ? "Image" : block.text)
            } else { Label("Image file is missing", systemImage: "photo.badge.exclamationmark").foregroundStyle(.secondary).padding() }
            TextField("Caption", text: Binding(get: { block.text }, set: { v in model.update(block.id) { $0.text = v } })).textFieldStyle(.plain).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .task(id: block.asset) { image = url.flatMap { NSImage(contentsOf: $0) } }
    }

    private func after(_ text: String) { model.paste([Block()] + MarkdownCodec.blocks(from: text), at: block.id) }
    private func describe(_ prompt: String) {
        guard let image, let png = scaled(image) else { return }
        busy = true
        Task {
            defer { busy = false }
            do { after(try await model.state.ai.complete(prompt, on: "", images: [png])) } catch { model.state.say(error.localizedDescription, error: true) }
        }
    }
    private func extract() {
        guard let url else { return }
        busy = true
        Task {
            defer { busy = false }
            do { let t = try await OCR.text(url); t.isEmpty ? model.state.say("No text found in this image.") : after(t) } catch { model.state.say(error.localizedDescription, error: true) }
        }
    }
    private func scaled(_ i: NSImage) -> Data? {
        let f = min(1, 1280 / max(i.size.width, i.size.height)), s = NSSize(width: max(1, i.size.width * f), height: max(1, i.size.height * f))
        guard let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s.width), pixelsHigh: Int(s.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
        i.draw(in: NSRect(origin: .zero, size: s)); NSGraphicsContext.restoreGraphicsState()
        return r.representation(using: .png, properties: [:])
    }
}

struct FileBlock: View {
    let block: Block
    @ObservedObject var model: EditorModel
    let tint: Color
    var body: some View {
        Button { if let u = block.asset.flatMap({ model.state.store?.asset($0) }) { AppState.openFile(u) } } label: {
            HStack(spacing: 12) { Image(systemName: "paperclip").foregroundStyle(tint); Text(block.text).lineLimit(1); Spacer(); Text("Open").font(.caption).foregroundStyle(.secondary) }
                .padding(12).background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.vertical, 3)
    }
}

struct BookmarkBlock: View {
    let block: Block
    @ObservedObject var model: EditorModel
    let tint: Color
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "link").foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                TextField("Title", text: Binding(get: { block.text }, set: { v in model.update(block.id) { $0.text = v } })).textFieldStyle(.plain).fontWeight(.medium)
                TextField("https://", text: Binding(get: { block.url ?? "" }, set: { v in model.update(block.id) { $0.url = v } })).textFieldStyle(.plain).font(.caption).foregroundStyle(.secondary)
            }
            Button("Open") { model.state.openLink(block.url ?? "", from: model.doc.id) }.buttonStyle(.kSmall).disabled((block.url ?? "").count < 9)
        }.padding(12).background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10)).padding(.vertical, 3)
    }
}

struct TableBlock: View {
    let block: Block
    @ObservedObject var model: EditorModel
    let tint: Color
    @State private var hover = false
    private var rows: [[String]] { block.table ?? [[""]] }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(rows.indices, id: \.self) { r in
                    GridRow {
                        ForEach(rows[r].indices, id: \.self) { c in
                            TextField("", text: Binding(get: { rows.indices.contains(r) && rows[r].indices.contains(c) ? rows[r][c] : "" }, set: { v in model.update(block.id) { $0.table?[r][c] = v } }), axis: .vertical)
                                .textFieldStyle(.plain).fontWeight(r == 0 ? .semibold : .regular).padding(.horizontal, 10).padding(.vertical, 7)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .background(r == 0 ? tint.opacity(0.1) : .clear).border(.primary.opacity(0.09), width: 0.5)
                                .contextMenu {
                                    Button("Insert row below") { edit { $0.insert(Array(repeating: "", count: $0[0].count), at: r + 1) } }
                                    Button("Insert column after") { edit { for i in $0.indices { $0[i].insert("", at: c + 1) } } }
                                    Button("Delete row") { edit { if $0.count > 1 { $0.remove(at: r) } } }
                                    Button("Delete column") { edit { if $0[0].count > 1 { for i in $0.indices { $0[i].remove(at: c) } } } }
                                }
                        }
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.12)))
            HStack {
                Button("Row", systemImage: "plus") { edit { $0.append(Array(repeating: "", count: $0[0].count)) } }
                Button("Column", systemImage: "plus") { edit { for i in $0.indices { $0[i].append("") } } }
            }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).revealed(hover)
        }.padding(.vertical, 6).onHover { hover = $0 }
    }
    private func edit(_ f: (inout [[String]]) -> Void) { model.update(block.id) { var t = $0.table ?? [[""]]; f(&t); $0.table = t } }
}

struct PageCard: View {
    let ref: UUID?, look: CardLook, tint: Color
    @ObservedObject var state: AppState
    var body: some View {
        if let d = ref.flatMap({ state.docs[$0] }), d.trashedAt == nil {
            Button { state.go(.doc(d.id)) } label: {
                HStack(spacing: 14) {
                    Group { if let i = d.icon { Text(i) } else { Image(systemName: d.kind == .note ? "doc.text" : d.kind == .whiteboard ? "scribble.variable" : "tablecells") } }.font(.title3).frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(d.displayTitle).fontWeight(.semibold).lineLimit(1)
                        Text(summary(d)).font(.caption).opacity(0.7).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(look == .plain ? 6 : 14).foregroundStyle(look == .bold ? Color.white : .primary)
                .background { RoundedRectangle(cornerRadius: 12).fill(look == .bold ? Color(hex: d.style.accent) : tint.opacity(look == .tinted ? 0.11 : 0)) }
                .overlay { if look == .bordered { RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(0.4)) } }
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
        } else { Label("This page was deleted", systemImage: "doc.questionmark").foregroundStyle(.secondary).padding(8) }
    }
    private func summary(_ d: Doc) -> String {
        switch d.kind {
        case .whiteboard: return "Whiteboard"
        case .collection: return "\(d.collection?.items.count ?? 0) items"
        case .note: let t = d.plainText.replacingOccurrences(of: "\n", with: " "); return t.isEmpty ? "Empty page" : String(t.prefix(90))
        }
    }
}

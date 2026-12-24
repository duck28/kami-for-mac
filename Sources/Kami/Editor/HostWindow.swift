import SwiftUI

/// Finds the window a view is in, so key monitors ignore sheets, popovers and other windows.
final class HostWindow { weak var window: NSWindow? }

struct HostWindowReader: NSViewRepresentable {
    let host: HostWindow
    final class Probe: NSView {
        var host: HostWindow?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if let window { host?.window = window } }
    }
    func makeNSView(context: Context) -> Probe { let v = Probe(); v.host = host; return v }
    func updateNSView(_ v: Probe, context: Context) {}
}

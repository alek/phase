import AppKit
import SwiftUI

/// The studio window's size: filling the screen, and zooming from its (hidden) title bar.
@MainActor
enum StudioWindow {
    /// The size the window had before it last filled the screen, to zoom back to.
    private static var before: [ObjectIdentifier: NSRect] = [:]

    /// The studio window (at launch, before Claude's can open, the only one).
    static var main: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.canBecomeMain && $0.contentView != nil && !($0 is NSPanel) }
    }

    /// Makes the window cover the screen (above the Dock, below the menu bar).
    static func fill(_ window: NSWindow? = nil) {
        guard let w = window ?? main, !w.styleMask.contains(.fullScreen), let screen = w.screen ?? NSScreen.main else { return }
        w.setFrame(screen.visibleFrame, display: true, animate: false)
    }

    /// A title-bar double-click: what System Settings asks for (zoom by default, or minimize).
    /// Zooming fills the screen, or, when the window already does, goes back to its earlier size.
    static func titleBarDoubleClick(_ w: NSWindow) {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": w.miniaturize(nil); return
        case "None": return
        default: break
        }
        guard !w.styleMask.contains(.fullScreen), let screen = w.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let id = ObjectIdentifier(w)
        let filling = abs(w.frame.width - area.width) < 2 && abs(w.frame.height - area.height) < 2
        if filling, let old = before[id], old.width < area.width - 2 || old.height < area.height - 2 {
            w.setFrame(old, display: true, animate: true)
        } else if filling {
            // Filling with nothing earlier to go back to: a comfortable size, centered.
            let size = NSSize(width: (area.width * 0.75).rounded(), height: (area.height * 0.8).rounded())
            w.setFrame(NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height), display: true, animate: true)
        } else {
            before[id] = w.frame
            w.setFrame(area, display: true, animate: true)
        }
    }
}

/// Behind the transport bar: the empty parts of it act as the window's title bar.
struct TitleBarArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { View() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class View: NSView {
        override func mouseDown(with event: NSEvent) {
            guard let w = window else { return }
            if event.clickCount == 2 {
                StudioWindow.titleBarDoubleClick(w)
            } else {
                w.performDrag(with: event)
            }
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

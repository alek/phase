import AppKit
import PhaseCore
import SwiftUI

// Stand-ins for SwiftUI APIs newer than macOS 12. On current systems each one uses the
// modern API; the fallbacks only run in the macOS 12–14 build.

extension View {
    /// `onChange(of:)` with the new value only, without the form deprecated on macOS 14.
    @ViewBuilder func onValueChange<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(macOS 14, *) {
            onChange(of: value) { _, new in action(new) }
        } else {
            onChange(of: value, perform: action)
        }
    }

    /// Menu drawn by its own label (`.button` style needs macOS 13).
    @ViewBuilder func labelMenuStyle() -> some View {
        if #available(macOS 13, *) { menuStyle(.button) } else { menuStyle(.borderlessButton) }
    }

    @ViewBuilder func trackingIfAvailable(_ amount: CGFloat) -> some View {
        if #available(macOS 13, *) { tracking(amount) } else { self }
    }

    /// Lets a TextEditor show the background behind it (macOS 13+; older systems keep the text view's own).
    @ViewBuilder func clearTextBackground() -> some View {
        if #available(macOS 13, *) { scrollContentBackground(.hidden) } else { self }
    }

    /// Pins content to exactly the space it is offered, top-leading. A row that grows wider than
    /// the window (a toolbar with more controls than room) then clips on the right instead of
    /// being centered and pushing everything off the left edge.
    func containWidth() -> some View {
        GeometryReader { g in
            self.frame(width: g.size.width, height: g.size.height, alignment: .topLeading).clipped()
        }
    }

    /// Single and double clicks with their location in the view.
    @ViewBuilder func onClicks(single: ((CGPoint) -> Void)? = nil, double: ((CGPoint) -> Void)? = nil) -> some View {
        if #available(macOS 14, *) {
            switch (single, double) {
            case let (s?, d?):
                gesture(SpatialTapGesture(count: 2).onEnded { d($0.location) })
                    .simultaneousGesture(SpatialTapGesture().onEnded { s($0.location) })
            case let (s?, nil): gesture(SpatialTapGesture().onEnded { s($0.location) })
            case let (nil, d?): gesture(SpatialTapGesture(count: 2).onEnded { d($0.location) })
            case (nil, nil): self
            }
        } else {
            overlay(ClickCatcher(single: single, double: double))
        }
    }
}

/// AppKit click receiver for macOS 12–13, where SwiftUI taps don't report a location.
private struct ClickCatcher: NSViewRepresentable {
    let single: ((CGPoint) -> Void)?
    let double: ((CGPoint) -> Void)?

    final class View: NSView {
        var single: ((CGPoint) -> Void)?
        var double: ((CGPoint) -> Void)?
        override var isFlipped: Bool { true }
        override func mouseDown(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            switch event.clickCount {
            case 1: single?(p)
            case 2: double?(p)
            default: break
            }
        }
    }

    func makeNSView(context: Context) -> View { View() }

    func updateNSView(_ view: View, context: Context) {
        view.single = single
        view.double = double
    }
}

/// Wrapping row of views. Without the Layout protocol (macOS 13) it falls back to a grid
/// whose columns are at least `minWidth` wide.
struct FlowStack<Content: View>: View {
    var spacing: CGFloat = 8
    var minWidth: CGFloat = 280
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 13, *) {
            FlowLayout(spacing: spacing) { content() }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minWidth), spacing: spacing, alignment: .topLeading)],
                      alignment: .leading, spacing: spacing) { content() }
        }
    }
}

// MARK: Opening the Claude window

/// Opens or focuses the Claude window: a SwiftUI `Window` scene on macOS 15, a plain AppKit
/// window on older systems.
struct OpenClaudeAction {
    let run: () -> Void
    func callAsFunction() { run() }
}

private struct OpenClaudeKey: EnvironmentKey {
    static let defaultValue = OpenClaudeAction {}
}

extension EnvironmentValues {
    var openClaude: OpenClaudeAction {
        get { self[OpenClaudeKey.self] }
        set { self[OpenClaudeKey.self] = newValue }
    }
}

extension AppModel {
    /// The Claude window for macOS 12–14, hosted in an NSWindow.
    func showClaudeWindow() {
        if let w = legacyClaudeWindow {
            w.makeKeyAndOrderFront(nil)
            claude.shown()
            return
        }
        let root = ClaudeWindow()
            .environmentObject(self)
            .environmentObject(studio)
            .environmentObject(claude)
            .frame(minWidth: 420, minHeight: 360)
            .preferredColorScheme(.dark)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 860),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Claude"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: .darkAqua)
        w.contentView = NSHostingView(rootView: root)
        legacyClaudeWindow = w
        w.makeKeyAndOrderFront(nil)
    }
}

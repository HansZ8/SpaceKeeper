// ======================================================================
// OpenShortcut.swift — opening SpaceKeeper from the keyboard
// ======================================================================
// QuickPanelController — the floating panel that the keyboard shortcuts
// (double-tap Control in DoubleTapControl.swift, ⌃⌥S in GlobalHotKey.swift) and the menu bar
// icon open.
//
// (Earlier versions also opened it with a tap of Control-Option on its own.
// That was removed because Parallels Desktop uses Control-Option to release
// the mouse and keyboard from Windows, so it opened SpaceKeeper by accident.)
//
// The panel is a floating window centred at the top of the screen (like
// Mission Control's desktop strip), opened by clicking the menu bar icon
// (StatusItemController) or the shortcuts. It shows MenuPanelView. It
// can take typing without making SpaceKeeper the active app.
//
// Connected in AppModel.start(): both shortcuts call quickPanel.toggle().
// ======================================================================

import AppKit
import SwiftUI

// A borderless panel normally can't receive typing; this override allows
// it, so you can rename a desktop straight after opening the quick panel.
/// A panel that can take keyboard focus without activating the app.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

// Creates the floating panel once, then shows/hides it. It positions
// itself under the menu bar icon and closes on: the shortcut again,
// Escape, or a click anywhere outside it.
/// The quick panel: the same content as the menu bar panel, in a floating window
/// under the menu bar icon. A menu bar extra closes as soon as another app is
/// active, and macOS won't let SpaceKeeper make itself active from a keyboard
/// shortcut, so this uses a non-activating panel instead. It still takes typing
/// (so you can rename straight away) and closes on the shortcut again, Escape or a click elsewhere.
final class QuickPanelController {
    private let model: AppModel
    private var panel: KeyablePanel?
    private var outsideClickMonitor: Any?
    private var escapeMonitor: Any?

    /// For Diagnostics.
    private(set) var lastResult = "not tried"

    init(model: AppModel) {
        self.model = model
    }

    var isShown: Bool { panel?.isVisible == true }

    private var outsideEvent: TimeInterval?

    func toggle(click: TimeInterval? = nil) {
        // The menu bar server can deliver one press to both the global
        // monitor and the status button. A single press only toggles once.
        if let click, click == outsideEvent { return }

        isShown ? close() : show()
    }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel

        let pointer = NSEvent.mouseLocation
        let screen = SpaceReader.pointerScreen
        model.openingDisplayID = screen.flatMap { SpaceReader.uuid(of: $0) }
        if let visible = screen?.visibleFrame {
            let height = PanelMetrics.windowHeight(forScreenHeight: visible.height)
            let button = model.statusButton
            let bounds = button.flatMap { view in
                view.window?.convertToScreen(view.convert(view.bounds, to: nil))
            }
            // A mirrored status item's window may be on the other monitor.
            // The click location is authoritative for that menu bar.
            let clicked = NSApp.currentEvent?.type == .leftMouseDown
            let x: CGFloat
            if let bounds, bounds.intersects(screen?.frame ?? .zero),
               !clicked || abs(bounds.midX - pointer.x) <= bounds.width / 2 + 2 {
                x = bounds.midX
            } else if !clicked, let bounds, let source = button?.window?.screen, let screen {
                x = screen.frame.maxX - (source.frame.maxX - bounds.midX)
            } else {
                x = pointer.x
            }
            model.buttonX = x - visible.minX
            model.panelWidthLimit = visible.width - 32
            model.panelHeightLimit = height - 24
            panel.setFrame(NSRect(x: visible.minX, y: visible.maxY - height - 6,
                                  width: visible.width, height: height), display: true)
        }
        model.panelDidAppear()
        model.quickPanelDidOpen()

        panel.contentView?.layoutSubtreeIfNeeded()
        panel.makeKeyAndOrderFront(nil)
        lastResult = "shown"
        A11y.announce("SpaceKeeper open. Press Escape to close.")

        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let timestamp = event.timestamp
            MainActor.assumeIsolated {
                self?.outsideEvent = timestamp
                self?.close()
            }
        }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self, self.panel?.isKeyWindow == true else { return event }
            // While renaming, Esc cancels the rename instead of closing the panel.
            if self.panel?.firstResponder is NSTextView { return event }
            MainActor.assumeIsolated { self.close() }
            return nil
        }
    }

    func close() {
        panel?.orderOut(nil)
        if model.editingInSwitcher { model.renamingKey = nil }
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        outsideClickMonitor = nil
        escapeMonitor = nil
    }

    // IMPORTANT: the panel is a FIXED size. An earlier version let SwiftUI
    // resize the window to fit its content while we also moved it on every
    // resize — each move triggered another resize, forever, and the app
    // crashed. A fixed size avoids that loop entirely.
    /// Fixed panel size. Letting SwiftUI resize the window to fit its content
    /// caused a layout feedback loop (and a crash), so the window stays one size
    /// and the content sits at the top of it; the transparent area below lets
    /// clicks pass through.
    /// Starting width; show() resizes the window to the screen's width.
    private static let panelWidth: CGFloat = 900

    /// Same height the panel's content is capped to (PanelMetrics), so the
    /// content scrolls instead of running off the bottom of the window.
    private func panelHeight() -> CGFloat { PanelMetrics.windowHeight }

    private func makePanel() -> KeyablePanel {
        let height = panelHeight()
        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // the content draws its own shadow; the window is mostly transparent
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.setAccessibilityTitle("SpaceKeeper")

        let content = MenuPanelView()
            .environment(model)
            .overlayBackground(solid: A11y.reduceTransparency || A11y.increaseContrast,
                               shape: .rect(cornerRadius: 24, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            .modifier(ButtonAlignment(model: model))
        let host = NSHostingView(rootView: content)
        host.sizingOptions = [] // never let SwiftUI resize the window
        host.frame = NSRect(x: 0, y: 0, width: Self.panelWidth, height: height)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        return panel
    }

}

// Align from the actual rendered width without resizing the NSPanel on layout.
private struct ButtonAlignment: ViewModifier {
    let model: AppModel
    @State private var revealed: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        let x = model.buttonX
        let available = model.panelWidthLimit + 32
        let opening = model.panelOpenCount
        let visible = revealed == opening
        content
            .opacity(visible ? 1 : 0)
            .scaleEffect(x: 1, y: visible || reduceMotion ? 1 : 0.82, anchor: .top)
            .offset(y: visible || reduceMotion ? 0 : -18)
            .task(id: opening) {
                guard opening > 0 else { return }
                // Let the fitted scroll view measure before the entrance.
                try? await Task.sleep(for: .milliseconds(24))
                guard !Task.isCancelled, opening == model.panelOpenCount else { return }
                withAnimation(.easeOut(duration: reduceMotion ? 0.1 : 0.2)) { revealed = opening }
            }
            .alignmentGuide(.leading) { size in
                size.width / 2 - SwitcherAnchor.center(buttonX: x, width: size.width, available: available)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

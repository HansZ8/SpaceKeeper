// ======================================================================
// Overlays.swift — text that appears ON your screen (outside the panel)
// ======================================================================
// Two features live here, both driven by AppModel:
//   1. The switch banner ("HUD", heads-up display): the big name that
//      appears briefly when you change Space. AppModel.refresh() calls
//      HUDController.show(...).
//   2. Desktop labels: a small name tag in a corner of each desktop.
//      AppModel.syncLabels() calls DesktopLabelManager.sync(...).
//
// Both are "windows" with no title bar that you can click straight
// through. Each mixes two technologies:
//   • AppKit (NSPanel) — creates and positions the window itself
//   • SwiftUI (HUDView, DesktopLabelView) — draws what's inside it
// NSHostingView is the adapter that puts SwiftUI content into an AppKit
// window.
//
// Accessibility: both adapt to Reduce Motion, Reduce Transparency,
// Increase Contrast and the text-size setting (see A11y in
// SystemBridges.swift), and are hidden from VoiceOver because AppModel
// announces the same information.
// ======================================================================

import AppKit
import SwiftUI

// A reusable recipe for an invisible, click-through, never-focused window.
// Used by both the HUD and the desktop labels below.
extension NSPanel {
    /// A transparent, click-through, never-activating panel for on-screen labels.
    static func overlay(level: NSWindow.Level, behavior: NSWindow.CollectionBehavior) -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = level
        panel.collectionBehavior = behavior
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        // Decorative overlays: keep them out of VoiceOver's window list.
        panel.setAccessibilityElement(false)
        return panel
    }
}

// MARK: - Switch HUD

// Shows the banner, waits, fades it out, hides it. If you switch again
// before it disappears, the old timer is cancelled (hideTask) and the
// banner simply updates.
/// Briefly shows the Space's name, on the display that switched, whenever you switch.
final class HUDController {
    private lazy var panel = NSPanel.overlay(
        level: .statusBar,
        behavior: [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    )
    private var hideTask: Task<Void, Never>?

    func dismiss() {
        hideTask?.cancel()
        panel.orderOut(nil)
    }

    func show(on screen: NSScreen, title: String, subtitle: String?, points: CGFloat, position: BannerPosition) {
        let host = NSHostingView(rootView: HUDView(
            title: title,
            subtitle: subtitle,
            points: points,
            maxWidth: max(1, screen.visibleFrame.width - 48 - points * 2),
            solid: A11y.reduceTransparency || A11y.increaseContrast
        ))
        let size = host.fittingSize
        panel.contentView = host

        panel.setFrame(position.rect(in: screen.visibleFrame, fitting: size), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideTask?.cancel()
        hideTask = Task { [weak self] in
            // Stay a little longer for people using VoiceOver or Reduce Motion.
            let seconds = (A11y.voiceOverRunning || A11y.reduceMotion) ? 2.0 : 1.2
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let panel = self?.panel else { return }
            if !A11y.reduceMotion {
                // The SDK's async overload waits for the fade to finish.
                await NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.35
                    panel.animator().alphaValue = 0
                }
            }
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
        }
    }
}

// What the banner looks like. `points` is the text size (from
// OverlayTextSize in Models.swift); `solid` swaps the see-through glass for
// a solid, outlined background for people who need higher contrast.
struct HUDView: View {
    let title: String
    let subtitle: String?
    let points: CGFloat
    let maxWidth: CGFloat
    /// Solid background for Reduce Transparency / Increase Contrast.
    var solid = false

    var body: some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: points, weight: .bold, design: .rounded))
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: max(13, points * 0.4)))
                    .foregroundStyle(solid ? .primary : .secondary)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: maxWidth)
        .padding(.horizontal, points)
        .padding(.vertical, points * 0.5)
        .overlayBackground(solid: solid, shape: .rect(cornerRadius: min(28, points * 0.8)))
        .padding(24)
        .fixedSize()
        // The same information is announced to VoiceOver by AppModel.
        .accessibilityHidden(true)
    }
}

extension View {
    // Shared styling helper used by HUDView and DesktopLabelView.
    /// Liquid Glass normally; an opaque, bordered background when the user has
    /// Reduce Transparency or Increase Contrast turned on.
    @ViewBuilder
    func overlayBackground<S: Shape>(solid: Bool, shape: S) -> some View {
        if solid {
            background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.6), lineWidth: 1.5))
        } else {
            glassEffect(.regular, in: shape)
        }
    }
}

// MARK: - Per-desktop labels

// The trick that makes a label belong to ONE desktop: a normal window
// stays on the Space where it was first shown. So when you first visit a
// desktop, we create its label window there and macOS keeps it on that
// desktop — it even shows in that desktop's Mission Control thumbnail.
// `panels` remembers one label window per Space key.
/// Puts a small name tag on each desktop. A window that is not set to "join all
/// Spaces" belongs to the Space it was first shown on, so we create one label the
/// first time each desktop becomes visible and macOS keeps it there. Because the
/// label lives on that desktop, it also appears in that desktop's thumbnail in
/// Mission Control.
final class DesktopLabelManager {
    private var pulses: [String: LabelPulse] = [:]

    func highlight(_ key: String) -> Bool {
        guard let panel = panels[key], let pulse = pulses[key] else { return false }
        pulse.start(panel)
        return true
    }

    private var panels: [String: NSPanel] = [:]

    // Called after every refresh and every setting/name change:
    //   • closes labels for Spaces that no longer exist
    //   • updates text, size, corner and layer of existing labels
    //   • creates a label for any visible desktop that doesn't have one yet
    func sync(snapshot: SpaceSnapshot, settings: AppSettings, name: (SpaceInfo) -> String) {
        guard settings.showDesktopLabels else {
            removeAll()
            return
        }

        let desktops = snapshot.allSpaces.filter { $0.kind == .desktop }
        let live = Dictionary(desktops.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

        // Close labels for Spaces that no longer exist.
        for key in Array(panels.keys) where live[key] == nil {
            pulses.removeValue(forKey: key)?.cancel()
            panels.removeValue(forKey: key)?.close()
        }

        // Refresh existing labels (name, corner, layer, opacity).
        for (key, panel) in panels {
            if let space = live[key] {
                configure(panel, for: space, settings: settings, name: name(space))
            }
        }

        // Create labels for whichever desktop is visible on each display right now.
        for display in snapshot.displays {
            guard let current = display.currentSpace,
                  current.kind == .desktop,
                  panels[current.key] == nil
            else { continue }

            let panel = NSPanel.overlay(level: .floating, behavior: [.stationary, .ignoresCycle, .fullScreenNone])
            configure(panel, for: current, settings: settings, name: name(current))
            panel.orderFrontRegardless()
            panels[current.key] = panel
        }
    }

    func removeAll() {
        pulses.values.forEach { $0.cancel() }
        pulses.removeAll()
        panels.values.forEach { $0.close() }
        panels.removeAll()
    }

    private func configure(_ panel: NSPanel, for space: SpaceInfo, settings: AppSettings, name: String) {
        guard let screen = SpaceReader.screen(forDisplayID: space.displayID) else { return }
        let pulse = pulses[space.key] ?? LabelPulse()
        pulses[space.key] = pulse
        if !settings.usesLabelCue { pulse.cancel() }
        pulse.normalLevel = switch settings.labelLayer {
        case .desktop: NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        case .floating: .floating
        }

        panel.level = pulse.raised ? .popUpMenu : pulse.normalLevel
        let host = NSHostingView(rootView: DesktopLabelView(
            pulse: pulse,
            corner: settings.labelCorner,
            maxWidth: max(1, (screen.visibleFrame.width - 28) / 1.24 - 32),
            name: name,
            // With Increase Contrast, never let the label fade into the wallpaper.
            opacity: A11y.increaseContrast ? max(settings.labelOpacity, 0.95) : settings.labelOpacity,
            points: settings.overlayTextSize.labelPoints,
            solid: A11y.reduceTransparency || A11y.increaseContrast
        ))
        let size = host.fittingSize
        panel.contentView = host

        let frame = screen.visibleFrame
        let x = settings.labelCorner.isLeft ? frame.minX : frame.maxX - size.width
        let y = settings.labelCorner.isBottom ? frame.minY : frame.maxY - size.height
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }
}

// One cancellable animation per Space. The existing non-activating panel
// stays on its desktop and returns to the latest configured window level.
@Observable final class LabelPulse {
    var active = false
    var raised = false
    var normalLevel: NSWindow.Level = .floating
    @ObservationIgnored private var task: Task<Void, Never>?

    func cancel() {
        task?.cancel()
        active = false
        raised = false
    }

    func start(_ panel: NSPanel) {
        task?.cancel()
        raised = true
        panel.level = .popUpMenu
        panel.orderFrontRegardless()
        active = true
        task = Task { [weak self, weak panel] in
            do {
                try await Task.sleep(for: .seconds(A11y.reduceMotion || A11y.voiceOverRunning ? 2 : 1.2))
                self?.active = false
                try await Task.sleep(for: .milliseconds(300))
                guard let self else { return }
                panel?.level = self.normalLevel
                self.raised = false
            } catch { return }
        }
    }
}

struct DesktopLabelView: View {
    let pulse: LabelPulse
    let corner: LabelCorner
    let maxWidth: CGFloat
    let name: String
    let opacity: Double
    var points: CGFloat = 20
    var solid = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let anchor = UnitPoint(x: corner.isLeft ? 0 : 1, y: corner.isBottom ? 1 : 0)
        Text(name)
            .font(.system(size: points, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .frame(maxWidth: maxWidth)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .overlayBackground(solid: solid, shape: .capsule)
            .overlay(Capsule().strokeBorder(Color.accentColor, lineWidth: pulse.active ? 2 : 0))
            .shadow(color: Color.accentColor.opacity(pulse.active ? 0.42 : 0), radius: 8)
            .opacity(pulse.active ? 1 : opacity)
            .scaleEffect(pulse.active && !reduceMotion ? 1.18 : 1, anchor: anchor)
            .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: pulse.active)
            .fixedSize()
            // Reserve growth space inward, keeping the chosen corner stationary.
            .padding(corner.isLeft ? .trailing : .leading, min(maxWidth + 32, (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: points, weight: .semibold)]).width + 40) * 0.24)
            .padding(corner.isBottom ? .top : .bottom, points * 0.55)
            .padding(14)
            .accessibilityHidden(true)
    }
}

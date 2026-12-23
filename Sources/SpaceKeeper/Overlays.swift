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
import CGSPrivate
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
        hideTask?.cancel()
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        hideTask = Task { [weak panel] in
            guard let panel else { return }
            await panel.fade(to: 1, duration: 0.18)
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(A11y.voiceOverRunning || A11y.reduceMotion ? 2.0 : 1.2))
            guard !Task.isCancelled else { return }
            await panel.fade(to: 0, duration: 0.32)
            if !Task.isCancelled { panel.orderOut(nil) }
        }
    }
}

private extension NSPanel {
    func fade(to target: CGFloat, duration: Double) async {
        guard !Task.isCancelled else { return }
        await NSAnimationContext.runAnimationGroup { context in
            context.duration = A11y.reduceMotion ? 0.12 : duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animator().alphaValue = target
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

// A label can take focus only during an explicit jump. Its Space is checked
// before activation because display reconfiguration can move a window.
private final class ResidentLabel: NSPanel {
    private static let idleBehavior: NSWindow.CollectionBehavior = [.stationary, .ignoresCycle, .fullScreenNone]
    var focusing = false {
        didSet {
            // A stationary window cannot initiate a Space switch. Only the
            // destination opts into normal activation until focus is handed off.
            collectionBehavior = focusing ? [] : Self.idleBehavior
        }
    }
    var idleLevel: NSWindow.Level = .normal
    var hiddenLabel = false
    override var canBecomeKey: Bool { focusing }
    override var canBecomeMain: Bool { focusing }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        // Keep desktop labels out of Mission Control’s window layout and App Exposé.
        collectionBehavior = Self.idleBehavior
        setAccessibilityElement(false)
    }

    var ids: CFArray { [NSNumber(value: windowNumber)] as CFArray }

    func belongs(to id: UInt64) -> Bool {
        let spaces = CGSCopySpacesForWindows(CGSMainConnectionID(), 7, ids) as? [NSNumber]
        return spaces == [NSNumber(value: id)]
    }

    func settle() {
        guard !focusing else { return }
        level = idleLevel
        if level == .normal { orderBack(nil) }
        alphaValue = hiddenLabel ? 0.001 : 1
    }
}

final class DesktopLabelManager {
    private typealias Move = @convention(c) (Int32, CFArray, UInt64) -> Void
    private static let move: Move? = {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let symbol = dlsym(lib, "SLSMoveWindowsToManagedSpace") else { return nil }
        return unsafeBitCast(symbol, to: Move.self)
    }()
    private var panels: [String: ResidentLabel] = [:]
    private var pulses: [String: LabelPulse] = [:]

    func highlight(_ key: String) -> Bool {
        guard let panel = panels[key], !panel.hiddenLabel, let pulse = pulses[key] else { return false }
        if pulse.running {
            panel.level = .popUpMenu
        } else {
            pulse.start(panel)
        }
        return true
    }

    func sync(snapshot: SpaceSnapshot, settings: AppSettings, name: (SpaceInfo) -> String) {
        let desktops = snapshot.allSpaces.filter { $0.kind == .desktop }
        let live = Set(desktops.map(\.key))
        for key in Array(panels.keys) where !live.contains(key) {
            pulses.removeValue(forKey: key)?.cancel()
            panels.removeValue(forKey: key)?.close()
        }
        for space in desktops {
            let key = space.key
            let visible = snapshot.isVisible(space)
            if !visible { pulses[key]?.cancel() }
            let panel = panels[key] ?? ResidentLabel()
            let fresh = panels[key] == nil
            panels[key] = panel
            panel.idleLevel = settings.labelLayer == .desktop ? .normal : .floating
            panel.hiddenLabel = !settings.showDesktopLabels
            configure(panel, for: space, settings: settings, name: name(space))
            guard !panel.focusing, pulses[key]?.running != true else { continue }
            if fresh || !panel.belongs(to: space.managedID) {
                panel.alphaValue = 0.001
                panel.level = .normal
                panel.orderFrontRegardless()
                if !panel.belongs(to: space.managedID) {
                    Self.move?(CGSMainConnectionID(), panel.ids, space.managedID)
                }
                guard panel.belongs(to: space.managedID) else {
                    panel.orderOut(nil)
                    panels.removeValue(forKey: key)?.close()
                    continue
                }
            }
            panel.settle()
        }
    }

    func activate(_ target: SpaceInfo, animate: Bool) async -> Bool {
        guard let panel = panels[target.key], panel.belongs(to: target.managedID) else { return false }
        pulses[target.key]?.cancel()
        if NSApp.isActive {
            NSApp.deactivate()
            for _ in 0..<12 {
                if !NSApp.isActive { break }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
        guard panels[target.key] === panel, panel.belongs(to: target.managedID) else { return false }
        if SpaceReader.snapshot().isVisible(target) { return true }
        panel.focusing = true
        panel.level = .normal
        panel.alphaValue = 0.001
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        // The system notification follows the slide. Animate the destination
        // during the slide and let the notification reuse this pulse.
        if animate { pulses[target.key]?.start(panel, promote: false) }
        defer {
            panel.focusing = false
            if panels[target.key] === panel && pulses[target.key]?.running != true { panel.settle() }
        }
        try? await Task.sleep(for: .milliseconds(750))
        guard SpaceReader.snapshot().isVisible(target) else {
            pulses[target.key]?.cancel()
            return false
        }
        if NSApp.isActive || panel.isKeyWindow {
            if !handOff(target.managedID) { NSApp.deactivate() }
        }
        try? await Task.sleep(for: .milliseconds(150))
        return SpaceReader.snapshot().isVisible(target)
    }

    func windowID(_ key: String) -> Int? { panels[key]?.windowNumber }

    func isAnimating(_ key: String) -> Bool { pulses[key]?.active == true }

    func isHighlighted(_ key: String) -> Bool {
        panels[key]?.level == .popUpMenu && pulses[key]?.active == true
    }

    func isSettled(_ target: SpaceInfo) -> Bool {
        guard let panel = panels[target.key],
              let screen = SpaceReader.screen(forDisplayID: target.displayID),
              panel.collectionBehavior.contains(.stationary),
              screen.visibleFrame.contains(panel.frame), !panel.isKeyWindow, !panel.focusing,
              panel.belongs(to: target.managedID), panel.level == panel.idleLevel,
              pulses[target.key]?.running == false else { return false }
        return panel.hiddenLabel || panel.level == .floating || behindApps(panel, target.managedID)
    }

    // Window server lists visible windows front to back. Exclude other Spaces.
    private func behindApps(_ panel: NSPanel, _ target: UInt64) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
                as? [[String: Any]] else { return false }
        var found = false
        for window in windows {
            guard let id = window[kCGWindowNumber as String] as? UInt32 else { continue }
            if id == UInt32(panel.windowNumber) { found = true; continue }
            guard found, window[kCGWindowLayer as String] as? Int == 0,
                  let spaces = CGSCopySpacesForWindows(CGSMainConnectionID(), 7, [NSNumber(value: id)] as CFArray)
                    as? [NSNumber], spaces.contains(NSNumber(value: target)) else { continue }
            return false
        }
        return found
    }

    private func handOff(_ target: UInt64) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0)
                as? [[String: Any]] else { return false }
        for window in windows {
            let desktop = window[kCGWindowLayer as String] as? Int32 == CGWindowLevelForKey(.desktopIconWindow)
            guard desktop || window[kCGWindowLayer as String] as? Int == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? Int32, pid != getpid(),
                  let id = window[kCGWindowNumber as String] as? UInt32,
                  let spaces = CGSCopySpacesForWindows(CGSMainConnectionID(), 7, [NSNumber(value: id)] as CFArray)
                    as? [NSNumber], desktop || spaces == [NSNumber(value: target)] else { continue }
            if SKFocusWindow(pid, id) == 0 { return true }
        }
        return false
    }
    private func configure(_ panel: NSPanel, for space: SpaceInfo, settings: AppSettings, name: String) {
        guard let screen = SpaceReader.screen(forDisplayID: space.displayID) else { return }
        let pulse = pulses[space.key] ?? LabelPulse()
        pulses[space.key] = pulse
        if !settings.usesLabelCue { pulse.cancel() }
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
        // Explicit frame sizing keeps SwiftUI layout changes anchored to the corner.
        host.sizingOptions = []
        if let previous = panel.contentView as? NSHostingView<DesktopLabelView> {
            if previous.rootView.name != name || previous.rootView.corner != settings.labelCorner {
                pulse.cancel()
            }
            previous.rootView = host.rootView
        } else {
            panel.contentView = host
        }

        let frame = screen.visibleFrame
        let corner = settings.labelCorner
        let x = corner.isLeft ? frame.minX : frame.maxX - size.width
        let y = corner.isBottom ? frame.minY : frame.maxY - size.height
        panel.setFrame(CGRect(origin: CGPoint(x: x, y: y), size: size), display: true)
    }
}

// Keep a single glass surface. Fade across a depth change when an app
// covers the label, then return it to the back before restoring opacity.
@Observable private final class LabelPulse {
    var active = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private weak var window: ResidentLabel?
    var running: Bool { task != nil }

    func cancel() {
        task?.cancel()
        task = nil
        active = false
        window?.settle()
        window = nil
    }

    func start(_ panel: ResidentLabel, promote: Bool = true) {
        cancel()
        window = panel
        if !panel.occlusionState.contains(.visible) { panel.alphaValue = 0.001 }
        if promote {
            panel.level = .popUpMenu
            panel.orderFrontRegardless()
        }
        task = Task { [weak self, weak panel] in
            guard let panel else { return }
            do {
                try await Task.sleep(for: .milliseconds(32))
                self?.active = true
                await panel.fade(to: 1, duration: 0.23)
                try Task.checkCancellation()
                try await Task.sleep(for: .seconds(A11y.reduceMotion || A11y.voiceOverRunning ? 2 : 1.1))
                self?.active = false
                if panel.idleLevel == .normal && Self.covered(panel) {
                    await panel.fade(to: 0.001, duration: 0.32)
                } else {
                    try await Task.sleep(for: .milliseconds(330))
                }
                try Task.checkCancellation()
                self?.cancel()
            } catch { return }
        }
    }

    private static func covered(_ panel: NSPanel) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
                as? [[String: Any]], let top = NSScreen.screens.first?.frame.maxY else { return false }
        let center = CGPoint(x: panel.frame.midX, y: top - panel.frame.midY)
        return windows.contains { window in
            guard window[kCGWindowLayer as String] as? Int == 0,
                  window[kCGWindowOwnerPID as String] as? Int32 != getpid(),
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return rect.contains(center)
        }
    }
}

private struct DesktopLabelView: View {
    let pulse: LabelPulse
    private var highlighted: Bool { pulse.active }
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
            .overlay(Capsule().strokeBorder(Color.accentColor, lineWidth: highlighted ? 2 : 0))
            .shadow(color: Color.accentColor.opacity(highlighted ? 0.42 : 0), radius: 8)
            .opacity(highlighted ? 1 : opacity)
            .scaleEffect(highlighted && !reduceMotion ? 1.22 : 1, anchor: anchor)
            .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: pulse.active)
            .fixedSize()
            // Reserve growth space inward, keeping the chosen corner stationary.
            .padding(corner.isLeft ? .trailing : .leading, min(maxWidth + 32, (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: points, weight: .semibold)]).width + 40) * 0.24)
            .padding(corner.isBottom ? .top : .bottom, points * 0.55)
            .padding(14)
            .accessibilityHidden(true)
    }
}

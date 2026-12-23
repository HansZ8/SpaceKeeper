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
        guard let host = panel.contentView as? NSHostingView<DesktopLabelView> else { return false }
        pulse.start(frame: panel.frame, label: host.rootView)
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
                if !snapshot.isVisible(space) { pulses[key]?.cancel() }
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
        panel.level = switch settings.labelLayer {
        case .desktop: NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        case .floating: .floating
        }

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
        if let previous = panel.contentView as? NSHostingView<DesktopLabelView> {
            if previous.rootView.name != name || previous.rootView.corner != settings.labelCorner {
                pulse.cancel()
            }
            previous.rootView = host.rootView
        } else {
            panel.contentView = host
        }

        let frame = screen.visibleFrame
        let x = settings.labelCorner.isLeft ? frame.minX : frame.maxX - size.width
        let y = settings.labelCorner.isBottom ? frame.minY : frame.maxY - size.height
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }
}

// A window level cannot animate. Leave the real label at its original depth
// and crossfade a temporary, pixel-aligned copy. An occluding window stays
// between the two, so a covered label fades back into the foreground app.
@Observable final class LabelPulse {
    var active = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var overlay: NSPanel?

    func cancel() {
        task?.cancel()
        active = false
        overlay?.orderOut(nil)
        overlay?.contentView = nil
        overlay = nil
    }

    func start(frame: CGRect, label: DesktopLabelView) {
        cancel()
        let panel = NSPanel.overlay(level: .popUpMenu, behavior: [.stationary, .ignoresCycle, .fullScreenNone])
        overlay = panel
        var copy = label
        copy.foregroundCopy = true
        let host = NSHostingView(rootView: copy)
        host.sizingOptions = []
        panel.contentView = host
        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        task = Task { [weak self, weak panel] in
            guard let panel else { return }
            do {
                // Commit the unscaled first frame before changing SwiftUI state.
                try await Task.sleep(for: .milliseconds(32))
                self?.active = true
                await panel.fade(to: 1, duration: 0.22)
                try Task.checkCancellation()
                try await Task.sleep(for: .seconds(A11y.reduceMotion || A11y.voiceOverRunning ? 2 : 1.2))
                self?.active = false
                await panel.fade(to: 0, duration: 0.32)
                try Task.checkCancellation()
                self?.cancel()
            } catch { return }
        }
    }
}

struct DesktopLabelView: View {
    let pulse: LabelPulse
    var foregroundCopy = false
    private var highlighted: Bool { foregroundCopy && pulse.active }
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
            .opacity(foregroundCopy ? 1 : (pulse.active ? 0 : opacity))
            .scaleEffect(highlighted && !reduceMotion ? 1.18 : 1, anchor: anchor)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: pulse.active)
            .fixedSize()
            // Reserve growth space inward, keeping the chosen corner stationary.
            .padding(corner.isLeft ? .trailing : .leading, min(maxWidth + 32, (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: points, weight: .semibold)]).width + 40) * 0.24)
            .padding(corner.isBottom ? .top : .bottom, points * 0.55)
            .padding(14)
            .accessibilityHidden(true)
    }
}

import CGSPrivate

// Explicit integration probe only. No saved preferences or production labels are mutated.
private final class ProbePanel: NSPanel {
    var focusing = false
    override var canBecomeKey: Bool { focusing }
    override var canBecomeMain: Bool { focusing }
}

extension DesktopLabelManager {
    func probe(_ model: AppModel) async {
        typealias Move = @convention(c) (Int32, CFArray, UInt64) -> Void
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let symbol = dlsym(lib, "SLSMoveWindowsToManagedSpace") else { return }
        let move = unsafeBitCast(symbol, to: Move.self)
        let back = CommandLine.arguments.contains("--back")
        func input() -> [UInt32] {
            let types: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]
            return types.map { CGEventSource.counterForEventType(.hidSystemState, eventType: $0) }
        }
        let baseline = input()
        let initial = SpaceReader.snapshot()
        let desktops = initial.allSpaces.filter { $0.kind == .desktop }
        let cid = CGSMainConnectionID()
        func ids(_ panel: NSPanel) -> CFArray { [NSNumber(value: panel.windowNumber)] as CFArray }
        func bound() -> Bool {
            desktops.allSatisfy { space in
                guard let panel = panels[space.key],
                      let spaces = CGSCopySpacesForWindows(cid, 7, ids(panel)) as? [NSNumber] else { return false }
                if spaces != [NSNumber(value: space.managedID)] { print("binding mismatch", space.managedID, spaces) }
                return spaces == [NSNumber(value: space.managedID)]
            }
        }
        defer {
            removeAll()
            print("end", SpaceReader.snapshot().visibleSpaces.map(\.managedID), "clean", baseline == input())
        }
        for space in desktops {
            let panel = ProbePanel(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.collectionBehavior = back ? [] : [.stationary, .ignoresCycle, .fullScreenNone]
            configure(panel, for: space, settings: AppSettings(), name: "Test \(space.managedID)")
            panel.level = .normal
            panel.orderFrontRegardless()
            panels[space.key] = panel
            if !initial.isVisible(space) { move(cid, ids(panel), space.managedID) }
        }
        try? await Task.sleep(for: .milliseconds(600))
        for panel in panels.values {
            if back { panel.orderBack(nil) }
            else { panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1) }
        }
        try? await Task.sleep(for: .milliseconds(200))
        print("labels", panels.count, "bound", bound(), "start", initial.visibleSpaces.map(\.managedID))
        guard bound() else { return }
        if CommandLine.arguments.contains("--settings") {
            model.openPreferences()
            try? await Task.sleep(for: .milliseconds(600))
        }
        for display in initial.displays {
            guard let start = display.currentSpace, start.kind == .desktop else { continue }
            for other in display.spaces where other.kind == .desktop && other.key != start.key {
                for target in [other, start] {
                    if SpaceReader.snapshot().isVisible(target) { continue }
                    guard let panel = panels[target.key] as? ProbePanel, bound() else { print("lost binding"); return }
                    guard baseline == input() else { print("input changed, stopped"); return }
                    NSApp.deactivate()
                    try? await Task.sleep(for: .milliseconds(200))
                    panel.focusing = true
                    panel.collectionBehavior = []
                    let level = panel.level
                    panel.level = .normal
                    NSApp.activate(ignoringOtherApps: true)
                    panel.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .milliseconds(850))
                    let reached = SpaceReader.snapshot().isVisible(target)
                    let handedOff = reached && handOff(target.managedID)
                    panel.focusing = false
                    panel.collectionBehavior = back ? [] : [.stationary, .ignoresCycle, .fullScreenNone]
                    panel.level = level
                    if back { panel.orderBack(nil) }
                    try? await Task.sleep(for: .milliseconds(800))
                    let now = SpaceReader.snapshot()
                    let original = bound()
                    if !original {
                        for space in desktops {
                            guard let item = panels[space.key] else { continue }
                            let old = item.level
                            item.level = .normal
                            move(cid, ids(item), space.managedID)
                            item.level = old
                        }
                        try? await Task.sleep(for: .milliseconds(300))
                    }
                    let stable = bound()
                    let below = behindApps(panel, target.managedID)
                    let released = NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid()
                    let ok = below && released && original && baseline == input() && reached && now.isVisible(target) && stable && !panel.isKeyWindow && handedOff
                        && initial.visibleSpaces.filter { $0.displayID != display.id }.allSatisfy { now.isVisible($0) }
                    print(ok ? "PASS" : "FAIL", target.managedID, "clean", baseline == input(), "original", original, "visible", now.visibleSpaces.map(\.managedID),
                          "below", below, "released", released, "handoff", handedOff)
                }
                guard initial.visibleSpaces.allSatisfy({ SpaceReader.snapshot().isVisible($0) }) else { print("restore failed"); return }
            }
        }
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
}

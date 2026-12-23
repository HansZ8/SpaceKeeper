import AppKit

/// Optional, click-through labels for compact and expanded Mission Control.
/// No screen capture, OCR, simulated input or changes to the system captions.
final class MissionLabels {
    private var worker: Task<Void, Never>?
    private var windows: [String: CaptionPanel] = [:]
    private nonisolated struct Geometry: Equatable, Sendable {
        var screens: [CGRect]
        var tiles: [CGRect]
    }
    private var previous: Geometry?
    private var refreshed = ContinuousClock.now
    private var sessionPeak = 0

    func setEnabled(_ enabled: Bool, model: AppModel) {
        worker?.cancel()
        sessionPeak = 0
        clear()
        model.missionStatus = enabled ? localized("Waiting for Mission Control", "等待检测调度中心") : ""
        guard enabled else { return }
        worker = Task { [weak self, weak model] in
            while !Task.isCancelled {
                guard let self, let model else { return }
                await self.tick(model)
                try? await Task.sleep(for: .milliseconds(self.previous == nil ? 320 : 145))
            }
        }
    }

    private func clear() {
        previous = nil
        windows.values.forEach { $0.close() }
        windows.removeAll()
    }

    private func tick(_ model: AppModel) async {
        let pids = ["com.apple.WindowManager", "com.apple.dock"].compactMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.processIdentifier
        }
        guard let top = NSScreen.screens.first?.frame.maxY, !pids.isEmpty else { clear(); return }
        // The desktop can retain AX nodes after dismissal. Require the live
        // WindowManager backdrop and its top strip on the same display.
        let recent = ContinuousClock.now - refreshed < .milliseconds(900) ? previous : nil
        let scan = await Task.detached(priority: .utility) {
            let regions = Self.activeRegions(pids)
            guard !regions.screens.isEmpty, recent != regions else {
                return (regions, (rows: [[ThumbnailSlot]](), lists: 0))
            }
            let result = MissionControl.readStrips(pids: pids)
            // AX traversal can outlast the closing animation.
            return (Self.activeRegions(pids), result)
        }.value
        guard !Task.isCancelled else { return }
        let result = scan.1
        guard !scan.0.screens.isEmpty, NSEvent.pressedMouseButtons == 0 else {
            if previous != nil || !windows.isEmpty { clear() }
            sessionPeak = 0
            return
        }
        if recent == scan.0 && result.lists == 0 { return }
        guard result.lists > 0 else { clear(); return }
        previous = scan.0
        refreshed = .now
        let strips = result.rows
        var live = Set<String>()
        var matched = 0
        var legends = 0
        for display in model.snapshot.displays {
            guard let screen = SpaceReader.screen(forDisplayID: display.id) else { continue }
            let bounds = CGRect(x: screen.frame.minX, y: top - screen.frame.maxY,
                                width: screen.frame.width, height: screen.frame.height)
            guard scan.0.screens.contains(where: { $0.contains(CGPoint(x: bounds.midX, y: bounds.midY)) }) else { continue }
            let strip = display.matchedSlots(strips, in: screen.frame, primaryTop: top)
            let frames = strip.flatMap {
                ThumbnailSlot.captionFrames($0, screen: screen.frame, primaryTop: top,
                                            previews: scan.0.tiles, centered: model.missionCentered)
            }
            let targets = frames ?? ThumbnailSlot.legend(count: display.spaces.count,
                screen: screen.frame, safeTop: screen.safeAreaInsets.top)
            if frames != nil { matched += 1 } else { legends += 1 }
            for (space, rect) in zip(display.spaces, targets) {
                let name = model.customName(for: space.key)
                guard space.kind == .desktop, !name.isEmpty else { continue }
                let title = frames == nil ? "\(space.desktopNumber ?? space.index) · \(name)" : name
                live.insert(space.key)
                let folded = (strip?.first?.frame.height ?? 0) < 44 && screen.frame.maxY - rect.midY <= 64
                show(space.key, title: title, frame: rect, scale: screen.backingScaleFactor,
                     cover: frames != nil && (folded || !model.missionCentered))
            }
        }
        for key in Set(windows.keys).subtracting(live) {
            windows.removeValue(forKey: key)?.close()
        }
        // Preserve the best sample through the closing animation.
        let score = result.lists + strips.count * 10 + matched * 100 + live.count * 1000
        guard score >= sessionPeak else { return }
        sessionPeak = score
        let status = localized("AX lists \(result.lists) · rows \(strips.count) · displays \(matched) · legends \(legends) · badges \(live.count)",
                               "空间栏 \(result.lists) · 可读行 \(strips.count) · 匹配屏幕 \(matched) · 索引行 \(legends) · 已请求显示 \(live.count)")
        if model.missionStatus != status { model.missionStatus = status }
    }

    nonisolated private static func activeRegions(_ pids: [pid_t]) -> Geometry {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        var layers: [pid_t: [Int: [CGRect]]] = [:]
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  let level = window[kCGWindowLayer as String] as? Int, [14, 15, 19, 20].contains(level),
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { continue }
            layers[pid, default: [:]][level, default: []].append(rect)
        }
        let screens = layers.values.flatMap { group in
            ThumbnailSlot.activeScreens(backdrops: (group[19] ?? []) + (group[20] ?? []), bars: group[14] ?? [])
        }
        return Geometry(screens: screens, tiles: layers.values.flatMap { $0[15] ?? [] })
    }

    private func show(_ key: String, title: String, frame: CGRect, scale: CGFloat, cover: Bool) {
        let panel = windows[key] ?? CaptionPanel()
        panel.place(title, in: frame, scale: scale, cover: cover)
        windows[key] = panel
    }
}

// Mission Control owns the strip above visibleFrame. A standard NSPanel can
// be constrained away from it. Position the actual capsule, not a larger host.
private final class CaptionPanel: NSPanel {
    private var lastLayout: (title: String, size: CGSize, cover: Bool)?
    private var fittedWidth: CGFloat = 0
    private let glass = NSGlassEffectView()
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        level = .popUpMenu
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        glass.wantsLayer = true
        glass.layer?.cornerCurve = .continuous
        let capsule = NSView()
        glass.contentView = capsule
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .labelColor
        label.alignment = .center
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        capsule.addSubview(label)
        contentView = glass
        setAccessibilityElement(false)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func place(_ title: String, in slot: CGRect, scale: CGFloat, cover: Bool) {
        if lastLayout?.title != title || lastLayout?.size != slot.size || lastLayout?.cover != cover {
            lastLayout = (title, slot.size, cover)
            label.stringValue = title
            // Approximate the system selection's 5 pt corner on a 24 pt row.
            glass.cornerRadius = slot.height * 5 / 24
            let preferred: CGFloat = cover ? 11.5 : 13
            let minimum: CGFloat = cover ? 10 : 11
            // Measure without a truncation token or the previous compact frame.
            label.lineBreakMode = .byClipping
            let padding: CGFloat = slot.width > 64 ? 18 : 6
            var required: CGFloat = 0
            for points in stride(from: preferred, through: minimum, by: -0.5) {
                let font = NSFont.systemFont(ofSize: points, weight: .semibold)
                label.font = font
                let textWidth = (title as NSString).size(withAttributes: [.font: font]).width
                required = ceil(max(textWidth + 4, label.cell?.cellSize.width ?? 0))
                if required + 4 <= slot.width && label.intrinsicContentSize.height <= slot.height - 2 { break }
            }
            fittedWidth = min(slot.width, max(cover ? 44 : 0, required + padding))
            if required + 4 > fittedWidth { label.lineBreakMode = .byTruncatingTail }
        }
        let natural = label.intrinsicContentSize
        let width = fittedWidth
        func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        let target = CGRect(x: snap(slot.midX - width / 2), y: snap(slot.minY), width: width, height: slot.height)
        if frame != target { setFrame(target, display: true) }
        label.frame = CGRect(x: 2, y: snap((slot.height - natural.height) / 2),
                             width: width - 4, height: natural.height)
        if !isVisible { orderFrontRegardless() }
    }
}

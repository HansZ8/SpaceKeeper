import AppKit

/// Optional, click-through labels for compact and expanded Mission Control.
/// No screen capture, OCR, simulated input or changes to the system captions.
final class MissionLabels {
    private var worker: Task<Void, Never>?
    private var windows: [String: CaptionPanel] = [:]
    private var sessionPeak = 0
    private var lastProbe = ContinuousClock.now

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
                try? await Task.sleep(for: .milliseconds(145))
            }
        }
    }

    private func clear() {
        windows.values.forEach { $0.close() }
        windows.removeAll()
    }

    private func tick(_ model: AppModel) async {
        let pids = ["com.apple.WindowManager", "com.apple.dock"].compactMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.processIdentifier
        }
        guard let top = NSScreen.screens.first?.frame.maxY, !pids.isEmpty else { clear(); return }
        // Layer 20 is only a fast path. Some macOS builds expose the AX
        // strip without this window. Probe periodically even without a hint.
        let probe = !windows.isEmpty || ContinuousClock.now - lastProbe >= .milliseconds(650)
        let scan = await Task.detached(priority: .utility) {
            let hint = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
            let active = hint?.contains { entry in
                guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t else { return false }
                return pids.contains(pid) && entry[kCGWindowLayer as String] as? Int == 20
            } ?? false
            let result = (probe || active) ? MissionControl.readStrips(pids: pids) : nil
            return (active, result)
        }.value
        guard !Task.isCancelled, let result = scan.1 else { return }
        lastProbe = .now
        guard NSEvent.pressedMouseButtons == 0 else { clear(); return }
        let strips = result.rows
        var live = Set<String>()
        var matched = 0
        var legends = 0
        let detected = scan.0 || result.lists > 0
        if detected {
            for display in SpaceReader.snapshot().displays {
                guard let screen = SpaceReader.screen(forDisplayID: display.id) else { continue }
                let strip = display.matchedSlots(strips, in: screen.frame, primaryTop: top)
                let frames = strip.flatMap { ThumbnailSlot.captionFrames($0, screen: screen.frame, primaryTop: top) }
                let targets = frames ?? ThumbnailSlot.legend(count: display.spaces.count,
                    screen: screen.frame, safeTop: screen.safeAreaInsets.top)
                if frames != nil { matched += 1 } else { legends += 1 }
                for (space, rect) in zip(display.spaces, targets) {
                    let name = model.customName(for: space.key)
                    guard space.kind == .desktop, !name.isEmpty else { continue }
                    let title = frames == nil ? "\(space.desktopNumber ?? space.index) · \(name)" : name
                    live.insert(space.key)
                    show(space.key, title: title, frame: rect, scale: screen.backingScaleFactor)
                }
            }
        }
        for key in Set(windows.keys).subtracting(live) {
            windows.removeValue(forKey: key)?.close()
        }
        if detected {
            // Preserve the best sample through the closing animation.
            let score = result.lists + strips.count * 10 + matched * 100 + live.count * 1000
            guard score >= sessionPeak else { return }
            sessionPeak = score
            let status = localized("AX lists \(result.lists) · rows \(strips.count) · displays \(matched) · legends \(legends) · badges \(live.count)",
                                   "空间栏 \(result.lists) · 可读行 \(strips.count) · 匹配屏幕 \(matched) · 索引行 \(legends) · 已请求显示 \(live.count)")
            if model.missionStatus != status { model.missionStatus = status }
        } else { sessionPeak = 0 }
    }

    private func show(_ key: String, title: String, frame: CGRect, scale: CGFloat) {
        let panel = windows[key] ?? CaptionPanel()
        panel.place(title, in: frame, scale: scale)
        windows[key] = panel
    }
}

// Mission Control owns the strip above visibleFrame. A standard NSPanel can
// be constrained away from it. Position the actual capsule, not a larger host.
private final class CaptionPanel: NSPanel {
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
        let capsule = NSView()
        capsule.wantsLayer = true
        capsule.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
        capsule.layer?.cornerRadius = 11
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        capsule.addSubview(label)
        contentView = capsule
        setAccessibilityElement(false)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func place(_ title: String, in slot: CGRect, scale: CGFloat) {
        if label.stringValue != title { label.stringValue = title }
        let natural = label.intrinsicContentSize
        let width = min(slot.width, ceil(natural.width) + 14)
        func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        let target = CGRect(x: snap(slot.midX - width / 2), y: snap(slot.minY), width: width, height: slot.height)
        if frame != target { setFrame(target, display: true) }
        label.frame = CGRect(x: 5, y: snap((slot.height - natural.height) / 2),
                             width: width - 10, height: natural.height)
        if !isVisible { orderFrontRegardless() }
    }
}

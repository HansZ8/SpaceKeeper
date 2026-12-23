import AppKit
import SwiftUI

/// Optional, click-through labels inside expanded Mission Control thumbnails.
/// No screen capture, OCR, simulated input or changes to the system captions.
final class MissionLabels {
    private var worker: Task<Void, Never>?
    private var windows: [String: NSPanel] = [:]
    private var sessionPeak = 0
    private var lastProbe = ContinuousClock.now
    private var titles: [String: String] = [:]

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
        titles.removeAll()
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
        if !strips.isEmpty {
            for display in SpaceReader.snapshot().displays {
                guard let screen = SpaceReader.screen(forDisplayID: display.id),
                      let strip = display.matchedSlots(strips, in: screen.frame, primaryTop: top) else { continue }
                matched += 1
                for (space, slot) in zip(display.spaces, strip) {
                    let title = model.customName(for: space.key)
                    guard space.kind == .desktop, !title.isEmpty,
                          let rect = slot.badge(in: screen.frame, primaryTop: top) else { continue }
                    live.insert(space.key)
                    show(space.key, title: title, frame: rect)
                }
            }
        }
        for key in Set(windows.keys).subtracting(live) {
            windows.removeValue(forKey: key)?.close()
            titles[key] = nil
        }
        if result.lists > 0 || scan.0 {
            // Preserve the best sample through the closing animation.
            let score = result.lists + strips.count * 10 + matched * 100 + live.count * 1000
            guard score >= sessionPeak else { return }
            sessionPeak = score
            let status = localized("AX lists \(result.lists) · rows \(strips.count) · displays \(matched) · badges \(live.count)",
                                   "空间栏 \(result.lists) · 可读行 \(strips.count) · 匹配屏幕 \(matched) · 已请求显示 \(live.count)")
            if model.missionStatus != status { model.missionStatus = status }
        } else { sessionPeak = 0 }
    }

    private func show(_ key: String, title: String, frame: CGRect) {
        let panel = windows[key] ?? NSPanel.overlay(level: .popUpMenu,
            behavior: [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary])
        if titles[key] != title {
            let badge = Text(title).font(.system(size: 12, weight: .semibold))
                .lineLimit(1).foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 3)
                .background(.black.opacity(0.76), in: Capsule())
            let host = NSHostingView(rootView: badge)
            host.sizingOptions = []
            panel.contentView = host
            titles[key] = title
        }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
        windows[key] = panel
    }
}

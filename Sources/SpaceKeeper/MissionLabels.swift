import AppKit
import SwiftUI

/// Optional, click-through labels inside expanded Mission Control thumbnails.
/// No screen capture, OCR, simulated input or changes to the system captions.
final class MissionLabels {
    private var worker: Task<Void, Never>?
    private var windows: [String: NSPanel] = [:]
    private var titles: [String: String] = [:]

    func setEnabled(_ enabled: Bool, model: AppModel) {
        worker?.cancel()
        clear()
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
        let strips = await Task.detached(priority: .utility) {
            // A layer-20 Dock window is a hint, not sufficient to place a name.
            guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]],
                  info.contains(where: { entry in
                      guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t else { return false }
                      return pids.contains(pid) && entry[kCGWindowLayer as String] as? Int == 20
                  }) else { return [[ThumbnailSlot]]() }
            return MissionControl.readStrips(pids: pids)
        }.value
        guard !Task.isCancelled else { return }
        guard !strips.isEmpty, NSEvent.pressedMouseButtons == 0 else {
            clear()
            return
        }
        var live = Set<String>()
        for display in SpaceReader.snapshot().displays {
            guard let screen = SpaceReader.screen(forDisplayID: display.id) else { continue }
            let matches = strips.filter { strip in
                strip.count == display.spaces.count &&
                strip.allSatisfy { $0.badge(in: screen.frame, primaryTop: top) != nil }
            }
            guard matches.count == 1, let strip = matches.first else { continue }
            for (space, slot) in zip(display.spaces, strip) {
                let title = model.customName(for: space.key)
                guard space.kind == .desktop, !title.isEmpty, let number = slot.number,
                      number == space.index || number == space.desktopNumber,
                      let rect = slot.badge(in: screen.frame, primaryTop: top) else { continue }
                live.insert(space.key)
                show(space.key, title: title, frame: rect)
            }
        }
        for key in Set(windows.keys).subtracting(live) {
            windows.removeValue(forKey: key)?.close()
            titles[key] = nil
        }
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

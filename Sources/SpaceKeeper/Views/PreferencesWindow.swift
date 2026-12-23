import AppKit
import SwiftUI
import UserNotifications

enum SettingsPage: CaseIterable {
    case appearance, desktops, permissions

    var title: String {
        switch self {
        case .appearance: localized("Appearance", "外观与行为")
        case .desktops: localized("Desktops", "桌面管理")
        case .permissions: localized("Permissions", "权限与诊断")
        }
    }

    var icon: String {
        switch self {
        case .appearance: "slider.horizontal.3"
        case .desktops: "rectangle.3.group"
        case .permissions: "hand.raised"
        }
    }
}

func makePreferencesWindow(model: AppModel) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 600),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
    window.title = localized("SpaceKeeper Settings", "SpaceKeeper 设置")
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(width: 580, height: 380)
    window.collectionBehavior = [.moveToActiveSpace]
    let host = NSHostingView(rootView: PreferencesView().environment(model))
    host.sizingOptions = []
    window.contentView = host
    window.center()
    window.setFrameAutosaveName("SpaceKeeperPreferences")
    return window
}

private struct PreferencesView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 0) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(SettingsPage.allCases, id: \.self) { page in
                        Button { model.settingsPage = page } label: {
                            Label(page.title, systemImage: page.icon)
                                .fontWeight(model.settingsPage == page ? .semibold : .regular)
                                .padding(.horizontal, 8)
                        }
                        .buttonStyle(.glass)
                        .tint(model.settingsPage == page ? Color.accentColor : nil)
                        .accessibilityAddTraits(model.settingsPage == page ? .isSelected : [])
                    }
                }
            }.padding(.vertical, 12)
            Group {
                switch model.settingsPage {
                case .appearance: AppearanceSettings()
                case .desktops: DesktopManagement()
                case .permissions: PermissionSettings()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let message = model.statusMessage {
                HStack {
                    Text(message).font(.callout).textSelection(.enabled)
                    Spacer()
                    Button { model.statusMessage = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel(localized("Dismiss", "关闭"))
                }.padding(12)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.panelDidAppear()
        }
    }
}

private struct PermissionSettings: View {
    @Environment(AppModel.self) private var model
    @State private var notifications: UNAuthorizationStatus?
    @State private var refreshID = 0

    var body: some View {
        Form {
            Section(localized("System permissions", "系统权限")) {
                LabeledContent(localized("Accessibility", "辅助功能")) {
                    if model.accessibilityTrusted {
                        Label(localized("Allowed", "已授权"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Button(localized("Manage…", "管理…")) { SystemUI.openAccessibilitySettings() }
                    } else {
                        Button(localized("Allow switching…", "授权切换桌面…")) { model.requestAccessibility() }
                    }
                }
                Text(localized("Required for double-tapping Control, simulated shortcuts and managing desktops. Viewing and renaming need no permission.",
                               "双击 Control、模拟快捷键和增删桌面需要辅助功能权限。查看和重命名无需授权。"))
                    .font(.callout).foregroundStyle(.secondary)
                LabeledContent(localized("Pin notifications", "固定顺序变更通知")) {
                    if notifications == .notDetermined {
                        Button(localized("Request…", "申请授权…")) {
                            Task {
                                await model.authorizeNotifications()
                                refreshID += 1
                            }
                        }
                    } else if let notifications {
                        Text(notifications == .denied ? localized("Denied", "已关闭") : localized("Allowed", "已授权"))
                        Button(localized("Manage…", "管理…")) {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    } else { ProgressView().controlSize(.small) }
                }
            }
            Section(localized("Desktop shortcuts", "桌面快捷键")) {
                if !model.desktopsWithoutShortcuts.isEmpty { ShortcutsBanner() }
                Button(localized("Keyboard shortcuts…", "系统键盘快捷键…")) { SystemUI.openKeyboardShortcuts() }
            }
            Section { DiagnosticsView() }
        }
        .formStyle(.grouped)
        .task(id: refreshID) {
            notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshID += 1
        }
    }
}

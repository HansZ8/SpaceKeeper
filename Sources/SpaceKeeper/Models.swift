// ======================================================================
// Models.swift — the app's shared data types, and saving them
// ======================================================================
// "Models" are simple containers of information. They don't DO much; other
// files create, read and change them.
//
//   • SpaceInfo / DisplaySpaces / SpaceSnapshot — built by SpaceReader.swift
//     from what macOS reports. AppModel keeps the latest one in `snapshot`.
//   • SpaceConfig / SpacePin — what YOU have set for each Space (its name,
//     whether it's pinned). Stored in AppModel.configs.
//   • PinAlert — a warning produced by AppModel.evaluatePins() when a
//     pinned desktop has moved; shown by PinAlertsView in MenuPanelView.
//   • AppSettings (+ LabelCorner, LabelLayer, OverlayTextSize) — the
//     switches and pickers in the Settings section of the panel.
//   • Persistence — saves/loads all of the above using UserDefaults
//     (a small built-in macOS storage area for app preferences).
//
// Swift words you'll see:
//   struct       a bundle of values (copied when passed around)
//   enum         a fixed list of choices (e.g. top-left, top-right…)
//   Codable      can be turned into/from JSON text for saving
//   Identifiable has an `id`, so SwiftUI lists can tell items apart
//   nonisolated  safe to use from any thread (plain data, no UI)
// ======================================================================

import Foundation
import CoreGraphics

// MARK: - Live Spaces data (read from the window server)

// ONE Space, as macOS reports it right now. Created in SpaceReader.snapshot().
// Note the different numbers:
//   index         – its number among desktops on its display (1, 2, 3…)
//   position      – its slot in Mission Control's strip, counting
//                   full-screen apps too (used by MissionControl.swift)
//   desktopNumber – its number for the "Switch to Desktop N" shortcuts,
//                   counted across all displays
nonisolated struct SpaceInfo: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable { case desktop, fullScreen }

    /// Stable identity. macOS keeps a Space's UUID across logins and reboots.
    let key: String
    /// Window-server ID. Changes between logins, so never persisted.
    let managedID: UInt64
    let kind: Kind
    /// 1-based position among the display's desktops (or among its full-screen Spaces).
    let index: Int
    /// 0-based slot among ALL Spaces on the display (desktops and full-screen),
    /// matching Mission Control's Spaces bar.
    let position: Int
    /// Global desktop number used by the "Switch to Desktop N" shortcuts.
    let desktopNumber: Int?
    let displayID: String
    let displayName: String
    let appName: String?

    var id: String { key }

    var defaultName: String {
        switch kind {
        case .desktop: localized("Desktop \(index)", "桌面 \(index)")
        case .fullScreen: appName.map { localized("\($0) (full screen)", "\($0)（全屏）") } ?? localized("Full-screen app", "全屏应用")
        }
    }
}

// All the Spaces on one physical display, in Mission Control's order.
nonisolated struct DisplaySpaces: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let currentSpaceID: UInt64
    let spaces: [SpaceInfo]

    var currentSpace: SpaceInfo? { spaces.first { $0.managedID == currentSpaceID } }
}

// Everything macOS told us in one reading: every display and its Spaces,
// plus which Space is active. AppModel.refresh() compares the new snapshot
// with the old one to notice changes (switches, moves, new desktops).
nonisolated struct SpaceSnapshot: Hashable, Sendable {
    var displays: [DisplaySpaces] = []
    var activeSpaceID: UInt64 = 0

    static let empty = SpaceSnapshot()

    var allSpaces: [SpaceInfo] { displays.flatMap(\.spaces) }
    // Moving focus between displays only changes activeSpaceID.
    var visibleSpaces: [SpaceInfo] { displays.compactMap(\.currentSpace) }

    func isVisible(_ space: SpaceInfo) -> Bool {
        display(withID: space.displayID)?.currentSpace?.key == space.key
    }

    // Resolve once when the switcher opens. A focus change during editing
    // should never move the text field to a different display.
    func panelDisplays(onlyCurrent: Bool, openingID: String?) -> [DisplaySpaces] {
        guard onlyCurrent else { return displays }
        let selected = openingID.flatMap { requested in
            displays.first { $0.id.caseInsensitiveCompare(requested) == .orderedSame }
        }
            ?? activeSpace.flatMap { display(withID: $0.displayID) } ?? displays.first
        return selected.map { [$0] } ?? []
    }

    func switches(since old: Self) -> [SpaceInfo] {
        displays.compactMap { display in
            guard let before = old.display(withID: display.id)?.currentSpace,
                  let after = display.currentSpace, before.key != after.key else { return nil }
            return after
        }
    }

    var activeSpace: SpaceInfo? { allSpaces.first { $0.managedID == activeSpaceID } }
    func space(withKey key: String) -> SpaceInfo? { allSpaces.first { $0.key == key } }
    func display(withID id: String) -> DisplaySpaces? { displays.first { $0.id == id } }
}

// MARK: - Saved per-Space configuration

// A pin = "remember where this desktop sits relative to my other pinned
// desktops". AppModel.evaluatePins() compares this with the live order.
nonisolated struct SpacePin: Codable, Hashable, Sendable {
    var displayID: String
    /// Rank among the pinned desktops on this display (0 = leftmost).
    /// Only the relative order matters, so adding or closing other
    /// desktops never counts as a move.
    var order: Int

    init(displayID: String, order: Int) {
        self.displayID = displayID
        self.order = order
    }

    enum CodingKeys: String, CodingKey { case displayID, order, position }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        displayID = try c.decode(String.self, forKey: .displayID)
        // Earlier versions stored an absolute "position"; it still works as a rank.
        order = try c.decodeIfPresent(Int.self, forKey: .order)
            ?? c.decodeIfPresent(Int.self, forKey: .position)
            ?? 0
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(displayID, forKey: .displayID)
        try c.encode(order, forKey: .order)
    }
}

// Your settings for ONE Space (keyed by SpaceInfo.key in AppModel.configs).
// If both name and pin are empty the entry is deleted to keep storage tidy.
nonisolated struct SpaceConfig: Codable, Hashable, Sendable {
    var name: String = ""
    var pin: SpacePin?
    /// The tile colour's ID (a DesktopColor raw value). Stored as text, so an
    /// unknown value from a future version is simply ignored, not an error.
    var colorID: String?

    /// The desktop's colour, if you've chosen one.
    var color: DesktopColor? {
        get { colorID.flatMap(DesktopColor.init(rawValue:)) }
        set { colorID = newValue?.rawValue }
    }

    var isEmpty: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pin == nil && color == nil
    }

    /// Longest name allowed. Long enough for real names, short enough to fit
    /// the menu bar, tiles and notifications, and to keep saved settings small.
    static let maxNameLength = 60

    /// Tidies a typed or pasted name: line breaks, tabs and other invisible
    /// control characters become spaces, runs of spaces become one, the ends
    /// are trimmed, and it's cut to `maxNameLength` characters.
    static func cleanedName(_ raw: String) -> String {
        let flattened = String(raw.unicodeScalars.map { scalar -> Character in
            // .control = true control codes only (not the invisible joiners
            // that emoji like 👩‍💻 need).
            scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar)
                ? " " : Character(scalar)
        })
        let collapsed = flattened.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(collapsed.prefix(maxNameLength))
    }
}

// MARK: - Desktop colours

// The colours you can give a desktop's tile. Chosen for people with low
// vision and colour blindness:
//   • Every colour's text (black or white) has a contrast ratio of at least
//     7:1 — the strictest WCAG level (AAA) — so names stay easy to read.
//   • Five light and five dark colours, based on the Okabe–Ito palette that
//     stays distinguishable with the common kinds of colour blindness.
//   • Each colour also has its own SYMBOL (circle, square, triangle…) shown on
//     the tile, and a NAME read by VoiceOver — never colour alone.
// Contrast (text on fill): Yellow 15.9, Orange 9.3, Sky blue 9.1, Mint 10.2,
// Pink 8.8, Navy 7.4, Plum 7.3, Forest 7.8, Brick 7.8, Slate 9.0.
nonisolated enum DesktopColor: String, CaseIterable, Identifiable, Sendable {
    case yellow, orange, skyBlue, mint, pink, navy, plum, forest, brick, slate

    var id: String { rawValue }

    var name: String {
        switch self {
        case .yellow: localized("Yellow", "黄色")
        case .orange: localized("Orange", "橙色")
        case .skyBlue: localized("Sky blue", "天蓝")
        case .mint: localized("Mint", "薄荷绿")
        case .pink: localized("Pink", "粉红")
        case .navy: localized("Navy", "藏青")
        case .plum: localized("Plum", "梅紫")
        case .forest: localized("Forest", "森林绿")
        case .brick: localized("Brick", "砖红")
        case .slate: localized("Slate", "石板灰")
        }
    }

    /// The fill, as red/green/blue from 0 to 255.
    var rgb: (red: Double, green: Double, blue: Double) {
        switch self {
        case .yellow: (0xF0, 0xE4, 0x42)
        case .orange: (0xE6, 0x9F, 0x00)
        case .skyBlue: (0x56, 0xB4, 0xE9)
        case .mint: (0x4C, 0xC9, 0xA0)
        case .pink: (0xE0, 0x8F, 0xBE)
        case .navy: (0x00, 0x5A, 0x8C)
        case .plum: (0x8A, 0x39, 0x6B)
        case .forest: (0x00, 0x5E, 0x45)
        case .brick: (0x8F, 0x36, 0x00)
        case .slate: (0x3F, 0x4A, 0x55)
        }
    }

    /// Light colours use black text; dark colours use white text.
    var usesDarkText: Bool {
        switch self {
        case .yellow, .orange, .skyBlue, .mint, .pink: true
        default: false
        }
    }

    /// A different shape for each colour (SF Symbols), so tiles can be told
    /// apart without seeing colour.
    var symbol: String {
        switch self {
        case .yellow: "circle.fill"
        case .orange: "square.fill"
        case .skyBlue: "triangle.fill"
        case .mint: "diamond.fill"
        case .pink: "heart.fill"
        case .navy: "star.fill"
        case .plum: "hexagon.fill"
        case .forest: "pentagon.fill"
        case .brick: "shield.fill"
        case .slate: "seal.fill"
        }
    }
}

// A warning about one pinned desktop. `title` and `message` are the words
// shown in the panel (PinAlertsView) and in notifications.
nonisolated struct PinAlert: Identifiable, Hashable, Sendable {
    enum Problem: Hashable, Sendable {
        /// Out of order relative to the other pinned desktops. Names of the pinned
        /// desktops it should sit after / before (nil at either end).
        case outOfOrder(after: String?, before: String?)
        case otherDisplay(String)
        case missing
    }

    let key: String
    let name: String
    let expectedDisplayName: String
    let problem: Problem

    var id: String { key }

    var isMoved: Bool { problem != .missing }

    var title: String {
        switch problem {
        case .outOfOrder: localized("“\(name)” is out of order", "「\(name)」顺序已改变")
        case .otherDisplay: localized("“\(name)” moved display", "「\(name)」已移至其他显示器")
        case .missing: localized("“\(name)” is missing", "找不到「\(name)」")
        }
    }

    var message: String {
        switch problem {
        case let .outOfOrder(after?, before?):
            localized("It should sit after “\(after)” and before “\(before)”.", "应位于「\(after)」和「\(before)」之间。")
        case let .outOfOrder(after?, nil):
            localized("It should sit after “\(after)”.", "应位于「\(after)」之后。")
        case let .outOfOrder(nil, before?):
            localized("It should sit before “\(before)”.", "应位于「\(before)」之前。")
        case .outOfOrder(nil, nil):
            localized("It's no longer in its pinned order.", "桌面偏离了固定顺序。")
        case let .otherDisplay(display):
            localized("It was pinned on \(expectedDisplayName) but is now on \(display).", "原先固定在 \(expectedDisplayName)，当前位于 \(display)。")
        case .missing:
            localized("This pinned desktop no longer exists on \(expectedDisplayName). It may have been closed in Mission Control.", "\(expectedDisplayName) 上已找不到此桌面，可能已在调度中心关闭。")
        }
    }
}

// MARK: - App settings

// Which corner of each desktop the name label sits in (Settings › Corner).
// Used by DesktopLabelManager in Overlays.swift.
nonisolated enum LabelCorner: String, Codable, CaseIterable, Identifiable, Sendable {
    case topLeft, topRight, bottomLeft, bottomRight
    var id: Self { self }
    var title: String {
        switch self {
        case .topLeft: localized("Top left", "左上角")
        case .topRight: localized("Top right", "右上角")
        case .bottomLeft: localized("Bottom left", "左下角")
        case .bottomRight: localized("Bottom right", "右下角")
        }
    }
    var isLeft: Bool { self == .topLeft || self == .bottomLeft }
    var isBottom: Bool { self == .bottomLeft || self == .bottomRight }
}

// Whether desktop labels sit on the wallpaper (behind windows) or float
// above windows (Settings › Layer).
nonisolated enum LabelLayer: String, Codable, CaseIterable, Identifiable, Sendable {
    case desktop, floating
    var id: Self { self }
    var title: String {
        switch self {
        case .desktop: localized("On wallpaper", "壁纸上方")
        case .floating: localized("Above windows", "窗口上方")
        }
    }
}

// Accessibility: text and icon size for the PANEL itself (Settings › Text size,
// or ⌘+ / ⌘− / ⌘0 while the panel is open). macOS doesn't let menu bar apps
// follow a system-wide text size, so SpaceKeeper offers its own. "Largest"
// doubles everything, meeting the WCAG 1.4.4 "resize text to 200 %" guideline.
nonisolated enum PanelTextSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard, large, extraLarge, largest
    var id: Self { self }
    var title: String {
        switch self {
        case .standard: localized("Standard", "标准")
        case .large: localized("Large", "大")
        case .extraLarge: localized("Extra large", "特大")
        case .largest: localized("Largest (200 %)", "最大 (200 %)")
        }
    }
    /// Multiplier applied to every font, icon and the panel width.
    var scale: CGFloat {
        switch self {
        case .standard: 1.0
        case .large: 1.3
        case .extraLarge: 1.6
        case .largest: 2.0
        }
    }
    var bigger: PanelTextSize { Self.allCases[min(Self.allCases.firstIndex(of: self)! + 1, Self.allCases.count - 1)] }
    var smaller: PanelTextSize { Self.allCases[max(Self.allCases.firstIndex(of: self)! - 1, 0)] }
}

// Accessibility: text size for the desktop labels and the switch banner
// (Settings › Label and banner size). Used in Overlays.swift.
nonisolated enum OverlayTextSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard, large, extraLarge
    var id: Self { self }
    var title: String {
        switch self {
        case .standard: localized("Standard", "标准")
        case .large: localized("Large", "大")
        case .extraLarge: localized("Extra large", "特大")
        }
    }
    var hudPoints: CGFloat {
        switch self {
        case .standard: 34
        case .large: 44
        case .extraLarge: 56
        }
    }
    var labelPoints: CGFloat {
        switch self {
        case .standard: 20
        case .large: 26
        case .extraLarge: 34
        }
    }
}

nonisolated enum BannerPosition: String, Codable, CaseIterable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight

    var title: String {
        switch self {
        case .topLeft: localized("Top left", "左上")
        case .top: localized("Top", "上方居中")
        case .topRight: localized("Top right", "右上")
        case .left: localized("Left", "左侧居中")
        case .center: localized("Center", "屏幕中央")
        case .right: localized("Right", "右侧居中")
        case .bottomLeft: localized("Bottom left", "左下")
        case .bottom: localized("Bottom", "下方居中")
        case .bottomRight: localized("Bottom right", "右下")
        }
    }

    func rect(in frame: CGRect, fitting size: CGSize) -> CGRect {
        let width = min(frame.width, size.width), height = min(frame.height, size.height)
        let x: CGFloat = switch self {
        case .topLeft, .left, .bottomLeft: frame.minX
        case .topRight, .right, .bottomRight: frame.maxX - width
        default: frame.midX - width / 2
        }
        let y: CGFloat = switch self {
        case .topLeft, .top, .topRight: frame.maxY - height
        case .bottomLeft, .bottom, .bottomRight: frame.minY
        default: frame.midY - height / 2
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

// Every user setting in one place. AppModel exposes each one as a property
// (e.g. AppModel.showHUD) so the switches in the panel can change it.
// The custom `init(from:)` below fills in a default for any setting that
// is missing from older saved data, so adding a new setting never wipes
// the user's existing choices.
nonisolated struct AppSettings: Codable, Hashable, Sendable {
    var currentDisplayOnly = false
    var showHUD = true
    var displayOrder: [String] = []

    func ordered(_ displays: [DisplaySpaces]) -> [DisplaySpaces] {
        displays.sorted {
            (displayOrder.firstIndex(of: $0.id) ?? Int.max) < (displayOrder.firstIndex(of: $1.id) ?? Int.max)
        }
    }

    // Swap connected neighbours without discarding a disconnected screen's slot.
    mutating func moveDisplay(_ id: String, by step: Int, in displays: [DisplaySpaces]) {
        let ids = ordered(displays).map(\.id)
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + step) else { return }
        for key in ids where !displayOrder.contains(key) { displayOrder.append(key) }
        if let a = displayOrder.firstIndex(of: id), let b = displayOrder.firstIndex(of: ids[index + step]) {
            displayOrder.swapAt(a, b)
        }
    }

    var missionNames = false
    var missionCentered = false
    var highlightLabel = false
    var usesLabelCue: Bool { showHUD && highlightLabel && showDesktopLabels }
    var bannerPosition: BannerPosition = .bottom
    var bannerPoints: Double = 34
    var showNameInMenuBar = true
    var showDesktopLabels = true
    var labelCorner: LabelCorner = .bottomLeft
    var labelLayer: LabelLayer = .desktop
    var labelOpacity: Double = 0.85
    var notifyPinMoves = false
    var openWithModifierTap = true   // double-tap ⌃ / ⌃⌥S on (old name kept so saved settings still load)
    var overlayTextSize: OverlayTextSize = .standard
    var panelTextSize: PanelTextSize = .standard

    enum CodingKeys: String, CodingKey {
        case displayOrder, bannerPosition, bannerPoints, highlightLabel, currentDisplayOnly, missionNames, missionCentered
        case showHUD, showNameInMenuBar, showDesktopLabels, labelCorner, labelLayer, labelOpacity, notifyPinMoves, openWithModifierTap, overlayTextSize, panelTextSize
    }

    init() {}

    // Tolerant decoding so new settings never wipe saved ones.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        currentDisplayOnly = try c.decodeIfPresent(Bool.self, forKey: .currentDisplayOnly) ?? false
        displayOrder = try c.decodeIfPresent([String].self, forKey: .displayOrder) ?? []
        missionNames = try c.decodeIfPresent(Bool.self, forKey: .missionNames) ?? false
        missionCentered = try c.decodeIfPresent(Bool.self, forKey: .missionCentered) ?? false
        highlightLabel = try c.decodeIfPresent(Bool.self, forKey: .highlightLabel) ?? false
        showHUD = try c.decodeIfPresent(Bool.self, forKey: .showHUD) ?? d.showHUD
        showNameInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showNameInMenuBar) ?? d.showNameInMenuBar
        showDesktopLabels = try c.decodeIfPresent(Bool.self, forKey: .showDesktopLabels) ?? d.showDesktopLabels
        labelCorner = try c.decodeIfPresent(LabelCorner.self, forKey: .labelCorner) ?? d.labelCorner
        labelLayer = try c.decodeIfPresent(LabelLayer.self, forKey: .labelLayer) ?? d.labelLayer
        labelOpacity = try c.decodeIfPresent(Double.self, forKey: .labelOpacity) ?? d.labelOpacity
        notifyPinMoves = try c.decodeIfPresent(Bool.self, forKey: .notifyPinMoves) ?? d.notifyPinMoves
        openWithModifierTap = try c.decodeIfPresent(Bool.self, forKey: .openWithModifierTap) ?? d.openWithModifierTap
        overlayTextSize = try c.decodeIfPresent(OverlayTextSize.self, forKey: .overlayTextSize) ?? d.overlayTextSize
        bannerPosition = try c.decodeIfPresent(BannerPosition.self, forKey: .bannerPosition) ?? .bottom
        let points = try c.decodeIfPresent(Double.self, forKey: .bannerPoints) ?? Double(overlayTextSize.hudPoints)
        bannerPoints = min(72, max(16, points))
        panelTextSize = try c.decodeIfPresent(PanelTextSize.self, forKey: .panelTextSize) ?? d.panelTextSize
    }
}

// MARK: - Persistence

// Saving and loading. Everything is turned into JSON text (or a simple
// dictionary) and stored in UserDefaults under the keys below. The ".v1"
// in each key is a version label, so a future format can use a new key.
enum Persistence {
    private static let configsKey = "spaceConfigs.v1"
    private static let settingsKey = "settings.v1"

    static func loadConfigs() -> [String: SpaceConfig] {
        guard let data = UserDefaults.standard.data(forKey: configsKey),
              let saved = try? JSONDecoder().decode([String: SpaceConfig].self, from: data)
        else { return [:] }
        // Tidy names saved before the length limit existed (or edited by hand).
        return saved.mapValues { config in
            var tidy = config
            tidy.name = SpaceConfig.cleanedName(config.name)
            return tidy
        }
    }

    static func save(_ configs: [String: SpaceConfig]) {
        if let data = try? JSONEncoder().encode(configs) {
            UserDefaults.standard.set(data, forKey: configsKey)
        }
    }

    private static let listOrderKey = "listOrder.v1"

    /// The user's own order for the SpaceKeeper list, per display (Space keys).
    static func loadListOrder() -> [String: [String]] {
        (UserDefaults.standard.dictionary(forKey: listOrderKey) as? [String: [String]]) ?? [:]
    }

    static func saveListOrder(_ order: [String: [String]]) {
        UserDefaults.standard.set(order, forKey: listOrderKey)
    }

    static func loadSettings() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: settingsKey),
              let value = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return AppSettings() }
        return value
    }

    static func save(_ settings: AppSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }
}

// Small helper: shortens long names with "…" (used in the menu bar).
extension String {
    func truncated(to length: Int) -> String {
        count > length ? String(prefix(length - 1)) + "…" : self
    }
}

// Local coordinates inside the transparent panel spanning the visible screen.
nonisolated enum SwitcherAnchor {
    static func center(buttonX: CGFloat, width: CGFloat, available: CGFloat) -> CGFloat {
        let inset = min(available / 2, width / 2 + 10)
        return min(available - inset, max(inset, buttonX))
    }
}

// AX uses top-left global coordinates. AppKit measures up from the primary
// screen's bottom edge, including on displays arranged above or to the left.
nonisolated struct ThumbnailSlot: Equatable, Sendable {
    let frame: CGRect
    let number: Int?

    // AX descriptions vary by language and can end with a selection state.
    static func desktopNumber(_ text: String) -> Int? {
        let value = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("desktop") || value.hasPrefix("桌面") else { return nil }
        return value.split(whereSeparator: { !$0.isNumber }).first.flatMap { Int($0) }
    }

    func appKitFrame(primaryTop: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
    }


}

extension DisplaySpaces {
    // Match by geometry, never by the user's presentation order. Keep
    // full-screen slots in the row so desktops after them don't shift.
    func matchedSlots(_ strips: [[ThumbnailSlot]], in screen: CGRect, primaryTop: CGFloat) -> [ThumbnailSlot]? {
        let candidates = strips.filter { strip in
            guard strip.count == spaces.count, !strip.isEmpty else { return false }
            return strip.allSatisfy { slot in
                let rect = slot.appKitFrame(primaryTop: primaryTop)
                return screen.contains(CGPoint(x: rect.midX, y: rect.midY))
            }
        }
        guard candidates.count == 1, let row = candidates.first else { return nil }
        let sorted = row.sorted { $0.frame.midX < $1.frame.midX }
        guard zip(sorted, sorted.dropFirst()).allSatisfy({ $0.frame.maxX <= $1.frame.minX + 2 }) else { return nil }
        let pairs = zip(spaces, sorted).filter { $0.0.kind == .desktop && $0.1.number != nil }
        guard pairs.allSatisfy({ $0.index == $1.number }) ||
              pairs.allSatisfy({ $0.desktopNumber == $1.number }) else { return nil }
        return sorted
    }
}

// Use a single baseline per physical screen. The selected item's AX outline
// can be taller than its neighbours. Slot centres, not text widths, determine X.
extension ThumbnailSlot {
    nonisolated static func activeScreens(backdrops: [CGRect], bars: [CGRect]) -> [CGRect] {
        backdrops.filter { screen in
            bars.contains { bar in
                abs(bar.minX - screen.minX) <= 1 && abs(bar.minY - screen.minY) <= 1 &&
                abs(bar.width - screen.width) <= 1 && bar.height > 0 && bar.height < screen.height / 2
            }
        }
    }

    // WindowManager reports the centre in AXPosition for mc.spaces.list
    // children. Even when folded it reports the full preview size.
    nonisolated static func windowManagerFrame(_ raw: CGRect, list: CGRect) -> CGRect {
        if list.height < raw.height {
            return CGRect(x: raw.minX - 16, y: list.maxY - 31, width: 32, height: 22)
        }
        return raw.offsetBy(dx: -raw.width / 2, dy: -raw.height / 2)
    }

    static func captionFrames(_ slots: [Self], screen: CGRect, primaryTop: CGFloat,
                              previews: [CGRect] = [], centered: Bool = false) -> [CGRect]? {
        var boxes = slots.map { $0.appKitFrame(primaryTop: primaryTop) }
        // AX centres include padding. Match the actual WindowManager tiles
        // one-to-one, ignoring unrelated windows and incomplete animations.
        let tiles = previews.filter { screen.contains(CGPoint(x: $0.midX, y: primaryTop - $0.midY)) }
            .sorted { $0.midX < $1.midX }
        let aligned = !tiles.isEmpty && tiles.count == slots.count && zip(tiles, slots).allSatisfy {
            abs($0.midX - $1.frame.midX) < 8 && abs($0.midY - $1.frame.midY) < 8 &&
            abs($0.width - $1.frame.width) < 4 && abs($0.height - $1.frame.height) < 4
        }
        if aligned {
            boxes = tiles.map { ThumbnailSlot(frame: $0, number: nil).appKitFrame(primaryTop: primaryTop) }
        }
        guard !boxes.isEmpty, boxes.allSatisfy({ $0.width > 0 && $0.height > 0 }) else { return nil }
        let h = boxes.map(\.height).sorted()[boxes.count / 2]
        let center = boxes.map(\.midY).sorted()[boxes.count / 2]
        let top = screen.maxY
        guard center <= top, center > top - screen.height * 0.35 else { return nil }
        let pitch = zip(boxes, boxes.dropFirst()).map { $1.midX - $0.midX }.min() ?? boxes[0].width
        guard pitch >= 30 else { return nil }
        // Some systems report a short text rect *below* an expanded preview.
        // Only the topmost text row is a collapsed strip.
        let compact = h < 44 && top - center <= 64
        let y: CGFloat
        if compact || (!centered && h < 44) {
            y = center
        } else if h < 44 {
            y = center + min(60, (top - center) * 0.5)
        } else {
            // The tile includes the system caption below the image.
            let imageCenter = center + (aligned ? 5 : 0)
            y = centered ? imageCenter : center - h / 2 + 12
        }
        // Only expanded titles need an offset below the preview.
        let coversTitle = compact || !centered
        let height: CGFloat = coversTitle ? 18 : 22
        let bottom = y - (!compact && coversTitle ? 2 : 0) - height / 2
        let width = compact ? min(57, pitch - 5) : pitch - 5
        let frames = boxes.map { box in
            // WindowManager tiles include 15 pt of gutter on each side.
            // Leave another 4 pt inside the image on either edge.
            let limit = aligned ? box.width - 38 : box.width - 8
            let available = h < 44 ? width : min(width, limit)
            let half = min(available / 2, box.midX - screen.minX, screen.maxX - box.midX)
            return CGRect(x: box.midX - half, y: bottom, width: half * 2, height: height)
        }
        guard frames.allSatisfy({ $0.size.width >= 25 }) else { return nil }
        return frames.allSatisfy { screen.contains($0) } ? frames : nil
    }

    // Without thumbnail geometry show a numbered legend, not guessed captions.
    static func legend(count: Int, screen: CGRect, safeTop: CGFloat) -> [CGRect] {
        guard count > 0 else { return [] }
        let pitch = min(124, (screen.width - 24) / CGFloat(count))
        guard pitch >= 34 else { return [] }
        let start = screen.midX - pitch * CGFloat(count) / 2
        let y = screen.maxY - max(44, safeTop + 6) - 22
        return (0..<count).map { CGRect(x: start + CGFloat($0) * pitch + 2, y: y, width: pitch - 4, height: 22) }
    }
}

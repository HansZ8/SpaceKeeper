// Run from repo root: swiftc Sources/SpaceKeeper/{Localization,Models}.swift Checks/main.swift -o .build/check && .build/check
import Foundation

func screen(_ id: String, _ current: UInt64) -> DisplaySpaces {
    let base: UInt64 = id == "A" ? 1 : 3
    let spaces = [base, base + 1].map { number in
        SpaceInfo(key: "space-\(number)", managedID: number, kind: .desktop,
                  index: Int(number - base + 1), position: Int(number - base),
                  desktopNumber: Int(number), displayID: id, displayName: id, appName: nil)
    }
    return DisplaySpaces(id: id, name: id, currentSpaceID: current, spaces: spaces)
}

let a = screen("A", 1), b = screen("B", 3)
let initial = SpaceSnapshot(displays: [a, b], activeSpaceID: 1)
let focus = SpaceSnapshot(displays: [a, b], activeSpaceID: 3)
let second = SpaceSnapshot(displays: [a, screen("B", 4)], activeSpaceID: 1)
let both = SpaceSnapshot(displays: [screen("A", 2), screen("B", 4)])
assert(initial.switches(since: .empty).isEmpty)
assert(focus.switches(since: initial).isEmpty)
assert(initial.visibleSpaces.map(\.managedID) == [1, 3])
assert(initial.isVisible(b.spaces[0]) && !initial.isVisible(b.spaces[1]))
assert(second.switches(since: initial).map(\.managedID) == [4])
assert(both.switches(since: initial).map(\.managedID) == [2, 4])
assert(initial.switches(since: SpaceSnapshot(displays: [a])).isEmpty)
assert(SpaceSnapshot(displays: [b, a]).switches(since: initial).isEmpty)
print("Display checks passed")

let frame = CGRect(x: -1920, y: -250, width: 1920, height: 1060)
let size = CGSize(width: 300, height: 100)
let rects = BannerPosition.allCases.map { $0.rect(in: frame, fitting: size) }
assert(rects.count == 9)
for (index, rect) in rects.enumerated() {
    assert(frame.contains(rect) && !rects.prefix(index).contains(rect))
}
assert(rects[0].minX == frame.minX && rects[0].maxY == frame.maxY)
assert(rects[4].midX == frame.midX && rects[4].midY == frame.midY)
assert(BannerPosition.bottomRight.rect(in: frame, fitting: CGSize(width: 3000, height: 2000)) == frame)
let decoder = JSONDecoder()
let legacy = Data(#"{"overlayTextSize":"large","showDesktopLabels":false}"#.utf8)
var preferences = try decoder.decode(AppSettings.self, from: legacy)
assert(preferences.bannerPoints == 44 && !preferences.showDesktopLabels)
preferences.bannerPoints = 18
preferences.bannerPosition = .topRight
let saved = try decoder.decode(AppSettings.self, from: JSONEncoder().encode(preferences))
assert(saved == preferences && saved.overlayTextSize == .large)
print("Banner layout and migration checks passed")

assert(!preferences.highlightLabel)
preferences.highlightLabel = true
assert(!preferences.usesLabelCue)
preferences.showDesktopLabels = true
assert(preferences.usesLabelCue)
preferences.showHUD = false
assert(!preferences.usesLabelCue)
print("Cue selection checks passed")

assert(!saved.currentDisplayOnly)
assert(initial.panelDisplays(onlyCurrent: false, openingID: "B") == [a, b])
assert(initial.panelDisplays(onlyCurrent: true, openingID: "b") == [b])
assert(focus.panelDisplays(onlyCurrent: true, openingID: "A") == [a])
assert(focus.panelDisplays(onlyCurrent: true, openingID: "unplugged") == [b])
assert(SpaceSnapshot.empty.panelDisplays(onlyCurrent: true, openingID: nil).isEmpty)
preferences.currentDisplayOnly = true
let restored = try decoder.decode(AppSettings.self, from: JSONEncoder().encode(preferences))
assert(restored.currentDisplayOnly && restored.highlightLabel)
print("Scope and settings checks passed")

assert(SwitcherAnchor.center(buttonX: 750, width: 300, available: 1100) == 750)
assert(SwitcherAnchor.center(buttonX: 1090, width: 300, available: 1100) == 940)
assert(SwitcherAnchor.center(buttonX: 2, width: 300, available: 1100) == 160)
assert(SwitcherAnchor.center(buttonX: 2, width: 1300, available: 1100) == 550)
print("Switcher anchor checks passed")

let left = CGRect(x: -1920, y: -250, width: 1920, height: 1060)
let slot = ThumbnailSlot(frame: CGRect(x: -1160, y: 300, width: 160, height: 90), number: 1)
let badge = ThumbnailSlot.captionFrames([slot], screen: left, primaryTop: 1080, centered: true)?.first
assert(badge?.midX == -1080 && badge?.midY == 735)
assert(ThumbnailSlot.captionFrames([slot], screen: CGRect(x: 0, y: 0, width: 1920, height: 1080), primaryTop: 1080) == nil)
let collapsed = ThumbnailSlot(frame: CGRect(x: -1160, y: 300, width: 160, height: 22), number: 1)
assert(ThumbnailSlot.captionFrames([collapsed], screen: left, primaryTop: 1080, centered: true)?.first?.maxY == 778)
let above = CGRect(x: 0, y: 1080, width: 1440, height: 900)
let upper = ThumbnailSlot(frame: CGRect(x: 300, y: -880, width: 120, height: 80), number: 2)
assert(ThumbnailSlot.captionFrames([upper], screen: above, primaryTop: 1080, centered: true)?.first?.midY == 1920)
assert(!restored.missionNames)
preferences.missionNames = true
let optedIn = try decoder.decode(AppSettings.self, from: JSONEncoder().encode(preferences))
assert(optedIn.missionNames)
print("Mission Control coordinate and opt-in checks passed")

let third = screen("C", 3)
assert(restored.displayOrder.isEmpty)
preferences.moveDisplay("B", by: -1, in: [a,b,third])
assert(preferences.ordered([third,a,b]) == [b,a,third])
preferences.moveDisplay("C", by: -1, in: [b,third])
let reordered = try decoder.decode(AppSettings.self, from: JSONEncoder().encode(preferences))
assert(reordered.ordered([a,b,third]) == [third,a,b])
assert(reordered.ordered([third,b]) == [third,b])
print("Display ordering checks passed")

assert(ThumbnailSlot.desktopNumber("桌面12，已选择") == 12)
assert(ThumbnailSlot.desktopNumber("Desktop 2") == 2)
assert(ThumbnailSlot.desktopNumber("App 2") == nil)
let neighbour = ThumbnailSlot(frame: slot.frame.offsetBy(dx: 174, dy: 0), number: nil)
assert(a.matchedSlots([[neighbour, slot]], in: left, primaryTop: 1080) == [slot, neighbour])
assert(a.matchedSlots([[slot]], in: left, primaryTop: 1080) == nil)
assert(a.matchedSlots([[slot,slot]], in: left, primaryTop: 1080) == nil)
assert(a.matchedSlots([[slot,upper]], in: left, primaryTop: 1080) == nil)
assert(a.matchedSlots([[slot,ThumbnailSlot(frame: neighbour.frame, number: 3)]], in: left, primaryTop: 1080) == nil)
print("AX matching checks passed")

// A selected thumbnail has an enlarged focus ring. Its neighbours must
// retain the same baseline and the half-pitch margins must never intersect.
let expanded = [0,1,2].map { i in
    let box = CGRect(x: 8 + 192 * i, y: 5, width: 160, height: 90)
    return ThumbnailSlot(frame: i == 1 ? box.insetBy(dx: -4, dy: -4).offsetBy(dx: 0, dy: 2) : box, number: i+3)
}
let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
let positions = ThumbnailSlot.captionFrames(expanded, screen: primary, primaryTop: 900, centered: true)!
assert(positions.map(\.midX) == [88,280,472])
assert(Set(positions.map(\.midY)) == [850])
let narrow = (0..<3).map { i in
    ThumbnailSlot(frame: CGRect(x: 16 + i * 62, y: 9, width: 32, height: 22), number: i+3)
}
let folded = ThumbnailSlot.captionFrames(narrow, screen: primary, primaryTop: 900, centered: true)!
assert(folded.map(\.midX) == [32,94,156])
assert(folded.allSatisfy { $0.midY == 880 && $0.height == 18 })
assert(zip(folded,folded.dropFirst()).allSatisfy { $0.maxX < $1.minX })
let legend = ThumbnailSlot.legend(count: 3, screen: left, safeTop: 32)
assert(legend.count == 3 && legend[1].midX == left.midX && legend.allSatisfy { left.contains($0) })
print("Mission Control expanded, compact and legend layouts passed")

// Actual WindowManager samples from a 2048×1152 display above the built-in panel.
let external = CGRect(x: -196, y: -1152, width: 2048, height: 1152)
let bar = CGRect(x: -196, y: -1152, width: 2048, height: 202)
assert(ThumbnailSlot.activeScreens(backdrops: [external], bars: []) == [])
assert(ThumbnailSlot.activeScreens(backdrops: [], bars: [bar]) == [])
assert(ThumbnailSlot.activeScreens(backdrops: [external], bars: [bar.offsetBy(dx: 0, dy: 1152)]) == [])
assert(ThumbnailSlot.activeScreens(backdrops: [external], bars: [bar]) == [external])
for compact in [true, false] {
    let list = CGRect(x: -196, y: -1152, width: 2048, height: compact ? 40 : 146)
    let xs: [CGFloat] = compact ? [766,828,890] : [636,828,1020]
    let items = xs.map { x in
        let raw = CGRect(x: x, y: compact ? -1184.5 : -1074.5, width: 190, height: 129)
        return ThumbnailSlot(frame: ThumbnailSlot.windowManagerFrame(raw, list: list), number: nil)
    }
    let screen = CGRect(x: -196, y: 982, width: 2048, height: 1152)
    let frames = ThumbnailSlot.captionFrames(items, screen: screen, primaryTop: 982, centered: true)!
    assert(frames.map(\.midX) == xs)
    assert(frames.allSatisfy { $0.midY == (compact ? 2114 : 2056.5) })
}
print("WindowManager visibility and dual-screen geometry passed")
assert(!restored.missionCentered)
preferences.missionCentered = true
let centeredSettings = try decoder.decode(AppSettings.self, from: JSONEncoder().encode(preferences))
assert(centeredSettings.missionCentered)
let builtIn = CGRect(x: 0, y: 0, width: 1512, height: 982)
let axItems = [670.5,841.0].map { x in
    ThumbnailSlot(frame: CGRect(x: x - 84.287, y: 31, width: 168.574, height: 129), number: nil)
}
let tiles = [754,584].map { CGRect(x: $0, y: 31, width: 170, height: 129) }
let covered = ThumbnailSlot.captionFrames(axItems, screen: builtIn, primaryTop: 982, previews: tiles)!
let middle = ThumbnailSlot.captionFrames(axItems, screen: builtIn, primaryTop: 982, previews: tiles, centered: true)!
assert(covered.map(\.midX) == [669,839] && covered.allSatisfy { $0.midY == 832 && $0.height == 18 && $0.minY == 823 })
assert(middle.map(\.midX) == [669,839] && middle.allSatisfy { $0.midY == 891.5 && $0.height == 22 })
print("System title coverage, window alignment and preference checks passed")

assert(covered.allSatisfy { $0.width == 132 })
assert(ThumbnailSlot.captionFrames(narrow, screen: primary, primaryTop: 900) == folded)
assert(folded.allSatisfy { $0.width <= 57 })

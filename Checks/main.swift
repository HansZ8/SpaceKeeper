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

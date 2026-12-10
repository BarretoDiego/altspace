// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// `SnapGeometry.selfTest()` — pure checks for the window modules, no AX, no screens touched.
/// The lead wires it to `--windows-selftest`:
///
///     let result = SnapGeometry.selfTest()
///     print(result.report)
///     exit(result.failures.isEmpty ? 0 : 1)
extension SnapGeometry {
    struct SelfTestResult {
        var passed = 0
        var failures: [String] = []
        var report: String {
            var lines = ["windows selftest: \(passed) passed, \(failures.count) failed"]
            lines += failures.prefix(60).map { "  FAIL \($0)" }
            return lines.joined(separator: "\n")
        }
    }

    /// Screens as (name, full frame, usable frame) in global Quartz coordinates. The primary is
    /// the 1470×956 notched panel; the others sit right, above, left and (portrait) far left with
    /// negative coordinates.
    static let selfTestScreens: [(String, CGRect, CGRect)] = [
        ("1470x956 notch (primary)", CGRect(x: 0, y: 0, width: 1470, height: 956), CGRect(x: 0, y: 38, width: 1470, height: 918)),
        ("1920x1080 right", CGRect(x: 1470, y: 0, width: 1920, height: 1080), CGRect(x: 1470, y: 25, width: 1920, height: 985)),
        ("2560x1440 above", CGRect(x: 0, y: -1440, width: 2560, height: 1440), CGRect(x: 0, y: -1415, width: 2560, height: 1415)),
        ("3440x1440 left", CGRect(x: -3440, y: 0, width: 3440, height: 1440), CGRect(x: -3440, y: 25, width: 3440, height: 1415)),
        ("1080x1920 portrait far-left", CGRect(x: -4520, y: -500, width: 1080, height: 1920), CGRect(x: -4520, y: -475, width: 1080, height: 1895)),
    ]

    static func selfTest() -> SelfTestResult {
        var r = SelfTestResult()
        func check(_ ok: Bool, _ message: @autoclosure () -> String) {
            if ok { r.passed += 1 } else { r.failures.append(message()) }
        }
        func near(_ a: CGFloat, _ b: CGFloat, _ tol: CGFloat = 1.01) -> Bool { abs(a - b) <= tol }

        let gapSets: [(String, SnapGaps)] = [
            ("no gaps", .none),
            ("gap10 edges", SnapGaps(inner: 10, top: 4, left: 6, bottom: 8, right: 2)),
        ]

        for (name, _, visible) in selfTestScreens {
            let portrait = visible.height > visible.width
            for (gapName, gaps) in gapSets {
                let tag = "[\(name), \(gapName)]"
                let box = container(visible, gaps: gaps)
                let inner = box.insetBy(dx: gaps.inner, dy: gaps.inner)
                // A window at 45% of the screen: big enough for Smaller to shrink it (minimum is 25%).
                let current = CGRect(x: visible.minX + 100, y: visible.minY + 80,
                                     width: (visible.width * 0.45).rounded(), height: (visible.height * 0.45).rounded())

                // Every action yields a sane frame inside the usable area (or nil by design).
                for action in SnapAction.allCases {
                    let result = frame(for: action, in: visible, current: current, gaps: gaps)
                    if [.restore, .nextDisplay, .previousDisplay].contains(action) {
                        check(result == nil, "\(tag) \(action) should be nil")
                        continue
                    }
                    guard let f = result else { check(false, "\(tag) \(action) nil"); continue }
                    check(f.width >= 1 && f.height >= 1, "\(tag) \(action) empty \(f)")
                    check(f.minX >= box.minX - 0.5 && f.maxX <= box.maxX + 0.5 && f.minY >= box.minY - 0.5
                          && f.maxY <= box.maxY + 0.5, "\(tag) \(action) \(f) outside \(box)")
                }

                func f(_ a: SnapAction, _ options: SnapGeometryOptions = .default) -> CGRect {
                    frame(for: a, in: visible, current: current, gaps: gaps, options: options) ?? .null
                }

                // Halves meet with exactly one inner gap and fill the width.
                let l = f(.leftHalf), rr = f(.rightHalf)
                check(near(l.minX, inner.minX) && near(rr.maxX, inner.maxX), "\(tag) halves edges \(l) \(rr)")
                check(near(rr.minX - l.maxX, gaps.inner), "\(tag) halves gap \(rr.minX - l.maxX)")
                check(near(l.height, inner.height) && near(l.width, rr.width, 1.5), "\(tag) halves size \(l) \(rr)")
                let t = f(.topHalf), b = f(.bottomHalf)
                check(near(t.minY, inner.minY) && near(b.maxY, inner.maxY) && near(b.minY - t.maxY, gaps.inner),
                      "\(tag) top/bottom \(t) \(b)")

                // Quarters tile the screen.
                let tl = f(.topLeft), tr = f(.topRight), bl = f(.bottomLeft), br = f(.bottomRight)
                check(near(tl.minX, inner.minX) && near(tl.minY, inner.minY), "\(tag) topLeft \(tl)")
                check(near(br.maxX, inner.maxX) && near(br.maxY, inner.maxY), "\(tag) bottomRight \(br)")
                check(near(tr.minX - tl.maxX, gaps.inner) && near(bl.minY - tl.maxY, gaps.inner), "\(tag) quarter gaps")

                // Thirds / fourths run along the long axis and tile it.
                let thirds = [f(.firstThird), f(.centerThird), f(.lastThird)]
                let fourths = [f(.firstFourth), f(.secondFourth), f(.thirdFourth), f(.lastFourth)]
                for (list, label) in [(thirds, "thirds"), (fourths, "fourths")] {
                    for i in 1..<list.count {
                        let step = portrait ? list[i].minY - list[i - 1].maxY : list[i].minX - list[i - 1].maxX
                        check(near(step, gaps.inner), "\(tag) \(label) gap \(i): \(step)")
                    }
                    if portrait {
                        check(near(list.first!.minY, inner.minY) && near(list.last!.maxY, inner.maxY), "\(tag) \(label) span")
                        check(near(list[0].width, inner.width), "\(tag) \(label) full width")
                    } else {
                        check(near(list.first!.minX, inner.minX) && near(list.last!.maxX, inner.maxX), "\(tag) \(label) span")
                        check(near(list[0].height, inner.height), "\(tag) \(label) full height")
                    }
                }
                let ftt = f(.firstTwoThirds), ltt = f(.lastTwoThirds), ctt = f(.centerTwoThirds)
                if portrait {
                    check(near(ftt.minY, inner.minY) && near(ltt.maxY, inner.maxY), "\(tag) two thirds \(ftt) \(ltt)")
                    check(near(ctt.midY, inner.midY, 2), "\(tag) center two thirds \(ctt)")
                } else {
                    check(near(ftt.minX, inner.minX) && near(ltt.maxX, inner.maxX), "\(tag) two thirds \(ftt) \(ltt)")
                    check(near(ctt.midX, inner.midX, 2), "\(tag) center two thirds \(ctt)")
                }
                check(near(f(.centerHalf).midX, inner.midX, 2) && near(f(.centerHalf).midY, inner.midY, 2), "\(tag) center half")

                // Sixths: six distinct, non-overlapping tiles.
                let sixths: [SnapAction] = [.topLeftSixth, .topCenterSixth, .topRightSixth,
                                            .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth]
                let six = sixths.map { f($0) }
                var overlap = false
                for i in 0..<six.count { for j in (i + 1)..<six.count where six[i].intersects(six[j]) {
                    if six[i].intersection(six[j]).width > 0.5 && six[i].intersection(six[j]).height > 0.5 { overlap = true }
                } }
                check(!overlap, "\(tag) sixths overlap")

                // Size actions.
                let m = f(.maximize)
                check(near(m.minX, inner.minX) && near(m.maxY, inner.maxY), "\(tag) maximize \(m)")
                var noGapMax = SnapGeometryOptions.default; noGapMax.gapsOnMaximize = false
                check(near(f(.maximize, noGapMax).width, box.width), "\(tag) maximize without gaps")
                let am = f(.almostMaximize)
                check(near(am.width, inner.width * 0.9, 1.5) && near(am.midX, inner.midX, 1.5) && near(am.midY, inner.midY, 1.5),
                      "\(tag) almostMaximize \(am)")
                let mh = f(.maximizeHeight)
                check(near(mh.minX, current.minX) && near(mh.width, current.width) && near(mh.height, inner.height),
                      "\(tag) maximizeHeight \(mh)")
                let larger = f(.larger), smaller = f(.smaller)
                check(larger.width > current.width && larger.height > current.height, "\(tag) larger \(larger)")
                // Rectangle parity (WN-21): the size step is the total change, half on each side.
                check(near(larger.width, current.width + 30) && near(larger.height, current.height + 30)
                      && near(larger.midX, current.midX, 1) && near(smaller.width, current.width - 30),
                      "\(tag) size step is total \(larger) \(smaller)")
                check(smaller.width < current.width && smaller.height < current.height, "\(tag) smaller \(smaller)")
                check(near(smaller.midX, current.midX, 1) && near(smaller.midY, current.midY, 1), "\(tag) smaller stays centered")
                let c = f(.center)
                check(c.size == current.size && near(c.midX, inner.midX, 1) && near(c.midY, inner.midY, 1), "\(tag) center \(c)")

                // Move to edge keeps size.
                let ml = f(.moveLeft), mr = f(.moveRight), mu = f(.moveUp), md = f(.moveDown)
                // Rectangle parity (WN-21): the window is centred on the other axis.
                check(ml.size == current.size && near(ml.minX, inner.minX) && near(ml.midY, inner.midY, 1), "\(tag) moveLeft \(ml)")
                check(mr.size == current.size && near(mr.maxX, inner.maxX) && near(mr.midY, inner.midY, 1), "\(tag) moveRight \(mr)")
                check(mu.size == current.size && near(mu.minY, inner.minY) && near(mu.midX, inner.midX, 1), "\(tag) moveUp \(mu)")
                check(md.size == current.size && near(md.maxY, inner.maxY), "\(tag) moveDown \(md)")

                // Cycling halves: 1/2 → 2/3 → 1/3.
                var cycle = SnapGeometryOptions.default
                cycle.cycle = 1
                let l23 = f(.leftHalf, cycle)
                check(near(l23.width, (box.width * 2 / 3).rounded() - gaps.inner * 1.5, 2), "\(tag) left 2/3 \(l23.width)")
                cycle.cycle = 2
                let r13 = f(.rightHalf, cycle)
                check(near(r13.maxX, inner.maxX) && r13.width < l.width, "\(tag) right 1/3 \(r13)")

                // Eighths (WN-23): eight tiles, no overlap, one inner gap between neighbours.
                let eight = SnapAction.eighthsOrder.map { f($0) }
                var eightOverlap = false
                for i in 0..<eight.count { for j in (i + 1)..<eight.count {
                    let x = eight[i].intersection(eight[j])
                    if !x.isNull, x.width > 0.5, x.height > 0.5 { eightOverlap = true }
                } }
                check(eight.count == 8 && !eightOverlap, "\(tag) eighths overlap")

                // WN-01: a drawn preset is top-left based, like the screen (y down), and keeps gaps.
                let topShare = frame(unit: CGRect(x: 0, y: 0, width: 1, height: 0.6), in: visible)
                check(near(topShare.minY, visible.minY) && near(topShare.height, visible.height * 0.6),
                      "\(tag) asymmetric preset \(topShare)")
                let tiled = frame(unit: CGRect(x: 0, y: 0, width: 1, height: 0.6), in: visible, gaps: gaps)
                check(near(tiled.minY, inner.minY) && near(tiled.minX, inner.minX) && tiled.maxY < visible.midY + visible.height * 0.11,
                      "\(tag) asymmetric preset with gaps \(tiled)")

                // A window bigger than the screen still fits after center/move.
                let huge = CGRect(x: visible.minX - 50, y: visible.minY - 50, width: visible.width + 400, height: visible.height + 400)
                if let hc = frame(for: .center, in: visible, current: huge, gaps: gaps) {
                    check(hc.width <= inner.width + 0.5 && hc.height <= inner.height + 0.5, "\(tag) huge center \(hc)")
                }
            }
        }

        // Next/previous display keeps relative geometry, both directions, across mixed sizes.
        for (i, (nameA, _, a)) in selfTestScreens.enumerated() {
            let (nameB, _, b) = selfTestScreens[(i + 1) % selfTestScreens.count]
            let window = CGRect(x: a.minX + a.width * 0.25, y: a.minY + a.height * 0.1, width: a.width * 0.5, height: a.height * 0.6)
            let there = frame(mapping: window, from: a, to: b)
            check(b.contains(there.insetBy(dx: 1, dy: 1)), "display \(nameA)→\(nameB) inside \(there)")
            check(near((there.minX - b.minX) / b.width, 0.25, 0.01) && near(there.width / b.width, 0.5, 0.01),
                  "display \(nameA)→\(nameB) relative x/w")
            let back = frame(mapping: there, from: b, to: a)
            check(approximatelyEqual(back, window, tolerance: 3), "display round trip \(nameA)↔\(nameB) \(back) vs \(window)")
        }
        // WN-21: Next display centres a window Snap did not place, keeping its size.
        for (i, (nameA, _, a)) in selfTestScreens.enumerated() {
            let (_, _, b) = selfTestScreens[(i + 1) % selfTestScreens.count]
            let window = CGRect(x: a.minX + 40, y: a.minY + 30, width: 700, height: 500)
            let there = frame(centering: window, on: b)
            check(there.size == window.size && near(there.midX, b.midX, 1) && near(there.midY, b.midY, 1),
                  "next display centres \(nameA) \(there)")
        }
                check(adjacentIndex(from: 0, count: 3, forward: false) == 2 && adjacentIndex(from: 2, count: 3, forward: true) == 0,
              "adjacentIndex wraps")

        // Fixed-size / minimum-size fitting anchors to the tile's side and stays on screen.
        let v = CGRect(x: -1920, y: -200, width: 1920, height: 1055)
        let leftTile = CGRect(x: v.minX, y: v.minY, width: v.width / 2, height: v.height)
        let rightTile = CGRect(x: v.midX, y: v.minY, width: v.width / 2, height: v.height)
        let big = CGSize(width: 1200, height: 700)
        let fl = fit(size: big, into: leftTile, within: v), fr = fit(size: big, into: rightTile, within: v)
        check(near(fl.minX, v.minX) && v.contains(fl), "fit left \(fl)")
        check(near(fr.maxX, v.maxX) && v.contains(fr), "fit right \(fr)")
        let fc = fit(size: CGSize(width: 300, height: 200), into: CGRect(x: v.midX - 320, y: v.minY, width: 640, height: v.height), within: v)
        check(near(fc.midX, v.midX, 1), "fit center \(fc)")

        // Snap areas: edges, corners, compounds, prior-based two thirds.
        let screen = CGRect(x: -2560, y: -1440, width: 2560, height: 1440)
        func edge(_ x: CGFloat, _ y: CGFloat) -> SnapEdge? {
            SnapAreaGeometry.edge(at: CGPoint(x: screen.minX + x, y: screen.minY + y), screenFrame: screen, margin: 5, corner: 20)
        }
        check(edge(1, 700) == .left && edge(2558, 700) == .right && edge(1200, 2) == .top && edge(1200, 1438) == .bottom,
              "edges \(String(describing: edge(1, 700)))")
        check(edge(2, 10) == .topLeft && edge(2556, 1436) == .bottomRight && edge(10, 1438) == .bottomLeft
              && edge(2550, 1) == .topRight, "corners")
        check(edge(500, 500) == nil, "middle is no edge")
        func act(_ choice: SnapAreaChoice, _ x: CGFloat, _ y: CGFloat, prior: SnapAction? = nil) -> SnapAction? {
            SnapAreaGeometry.action(for: choice, at: CGPoint(x: screen.minX + x, y: screen.minY + y),
                                    screenFrame: screen, shortEdge: 145, prior: prior)
        }
        check(act(.compound(.thirds), 100, 1439) == .firstThird && act(.compound(.thirds), 1280, 1439) == .centerThird
              && act(.compound(.thirds), 2500, 1439) == .lastThird, "thirds compound")
        check(act(.compound(.thirds), 1280, 1439, prior: .firstThird) == .firstTwoThirds
              && act(.compound(.thirds), 1280, 1439, prior: .lastThird) == .lastTwoThirds, "thirds widen toward center")
        // WN-13: Rectangle's −2/−3 give the top/bottom half near the corners; the quarters
        // variant is AltSpace's own compound.
        check(act(.compound(.leftTopBottomHalf), 0, 50) == .topHalf
              && act(.compound(.leftTopBottomHalf), 0, 700) == .leftHalf
              && act(.compound(.rightTopBottomHalf), 2559, 1400) == .bottomHalf, "side compound (Rectangle −2/−3)")
        check(act(.compound(.leftHalfCornerQuarters), 0, 50) == .topLeft
              && act(.compound(.rightHalfCornerQuarters), 2559, 1400) == .bottomRight
              && act(.compound(.leftHalfCornerQuarters), 0, 700) == .leftHalf, "side compound with quarters")
        check(SnapCompound.allCases.filter(\.isRectangleCompound).map(\.rawValue).sorted() == Array(-12 ... -2),
              "Rectangle compounds −2…−12")
        // WN-14: sixths and eighths reached by entering from a corner and sliding along the edge.
        check(act(.compound(.bottomSixths), 100, 1439) == .firstThird
              && act(.compound(.bottomSixths), 100, 1439, prior: .bottomLeft) == .bottomLeftSixth
              && act(.compound(.bottomSixths), 1280, 1439, prior: .bottomLeftSixth) == .bottomCenterSixth
              && act(.compound(.bottomSixths), 2500, 1439, prior: .bottomCenterSixth) == .bottomRightSixth,
              "bottom sixths incl. centre")
        check(act(.compound(.topSixths), 1280, 0) == .maximize
              && act(.compound(.topSixths), 100, 0, prior: .topLeft) == .topLeftSixth
              && act(.compound(.topSixths), 1280, 0, prior: .topLeftSixth) == .topCenterSixth
              && act(.compound(.topSixths), 2500, 0, prior: .topCenterSixth) == .topRightSixth, "top sixths incl. centre")
        check(act(.compound(.topEighths), 100, 0, prior: .topLeft) == .topLeftEighth
              && act(.compound(.topEighths), 900, 0, prior: .topLeftEighth) == .topCenterLeftEighth
              && act(.compound(.topEighths), 1500, 0, prior: .topCenterLeftEighth) == .topCenterRightEighth
              && act(.compound(.topEighths), 2500, 0, prior: .topCenterRightEighth) == .topRightEighth
              && act(.compound(.topEighths), 1280, 0) == .maximize, "top eighths")
        check(act(.compound(.bottomEighths), 100, 1439, prior: .bottomLeft) == .bottomLeftEighth
              && act(.compound(.bottomEighths), 2500, 1439, prior: .bottomCenterRightEighth) == .bottomRightEighth,
              "bottom eighths")

        // WN-19: where another display continues past an edge, that part is not a snap edge.
        let wide = CGRect(x: 0, y: 0, width: 3440, height: 1440)
        let side = CGRect(x: 3440, y: 206, width: 1920, height: 1080)
        func sharedEdge(_ p: CGPoint, _ f: CGRect) -> SnapEdge? {
            SnapAreaGeometry.edge(at: p, screenFrame: f, margin: 5, corner: 20, screens: [wide, side])
        }
        check(sharedEdge(CGPoint(x: 3439, y: 700), wide) == nil, "shared edge (wide→side) is not a snap area")
        check(sharedEdge(CGPoint(x: 3439, y: 100), wide) == .right, "unshared part of the same edge still snaps")
        check(sharedEdge(CGPoint(x: 3440, y: 700), side) == nil, "shared edge (side→wide) is not a snap area")
        check(sharedEdge(CGPoint(x: 5359, y: 700), side) == .right, "outer edge of the side display snaps")

        // WN-26: hysteresis keeps the area shown while the pointer rests on a boundary.
        func edgeAfter(_ previous: SnapEdge?, _ x: CGFloat, _ y: CGFloat) -> SnapEdge? {
            SnapAreaGeometry.edge(at: CGPoint(x: screen.minX + x, y: screen.minY + y), screenFrame: screen,
                                  margin: 5, corner: 20, previous: previous)
        }
        check(edgeAfter(nil, 1, 24) == .left && edgeAfter(.topLeft, 1, 24) == .topLeft
              && edgeAfter(.topLeft, 1, 30) == .left, "corner → edge hysteresis")
        check(edgeAfter(nil, 1, 17) == .topLeft && edgeAfter(.left, 1, 17) == .left
              && edgeAfter(.left, 1, 10) == .topLeft, "edge → corner hysteresis")
        let thirdZones = SnapAreaGeometry.zones(for: .thirds, visible: screen, current: .zero, gaps: .none, options: .default)
        let boundary = thirdZones[0].rect.maxX
        check(SnapAreaGeometry.zoneIndex(at: CGPoint(x: boundary + 3, y: screen.midY), in: thirdZones, previous: 0) == 0
              && SnapAreaGeometry.zoneIndex(at: CGPoint(x: boundary + 3, y: screen.midY), in: thirdZones, previous: nil) == 1
              && SnapAreaGeometry.zoneIndex(at: CGPoint(x: boundary + 9, y: screen.midY), in: thirdZones, previous: 0) == 1,
              "zone hysteresis")

        // Modifier layers: none = edges, ⌥ thirds, ⌃ sixths, ⌥⌃ eighths, with gaps.
        check(SnapZoneLayer.layer(option: false, control: false) == .edges
              && SnapZoneLayer.layer(option: true, control: false) == .thirds
              && SnapZoneLayer.layer(option: false, control: true) == .sixths
              && SnapZoneLayer.layer(option: true, control: true) == .eighths, "zone layers")
        let gapped = SnapGaps(inner: 10, top: 0, left: 0, bottom: 0, right: 0)
        let eighthZones = SnapAreaGeometry.zones(for: .eighths, visible: screen, current: .zero, gaps: gapped, options: .default)
        check(eighthZones.count == 8 && near(eighthZones[1].rect.minX - eighthZones[0].rect.maxX, 10),
              "eighth zones with gaps \(eighthZones.map(\.rect))")
        check(SnapAreaGeometry.zoneIndex(at: CGPoint(x: eighthZones[0].rect.maxX + 4, y: eighthZones[0].rect.midY),
                                         in: eighthZones, previous: nil) != nil, "a point in a gap still picks a zone")
        let portraitSixths = SnapZoneLayer.sixths.actions.map { $0.displayTitle(portrait: true) }
        check(Set(portraitSixths).count == 6 && SnapAction.topCenterSixth.displayTitle(portrait: false) == "Top Center Sixth",
              "portrait titles \(portraitSixths)")
        check(act(.compound(.fourths), 700, 1439) == .secondFourth, "fourths compound")
        check(act(.act(.almostMaximize), 1, 1) == .almostMaximize && act(.none, 1, 1) == nil, "plain choices")

        // Rectangle import with this Mac's kind of preferences.
        let prefs: [String: Any] = [
            "alternateDefaultShortcuts": true,
            "leftHalf": ["keyCode": 123, "modifierFlags": 1572864],
            "topLeft": ["keyCode": 123, "modifierFlags": 1703936],
            "bottomLeft": ["keyCode": 123, "modifierFlags": 1966080],
            "almostMaximize": ["keyCode": 3, "modifierFlags": 1835008],
            "center": ["keyCode": 125, "modifierFlags": 1966080],
            "smaller": [String: Any](),
            "toggleTodo": ["keyCode": 11, "modifierFlags": 786432],
            "subsequentExecutionMode": 1,
            "topLeftEighth": ["keyCode": 18, "modifierFlags": 1835008],
            "gapSize": 8,
            "almostMaximizeWidth": 0.8,
            "landscapeSnapAreas": "[2,{\"action\":2},5,{\"compound\":-3},6,{\"action\":13},4,{\"compound\":-2},7,{\"action\":29},3,{\"action\":16},1,{\"action\":15},8,{\"action\":14}]",
            "disabledApps": "[\"com.example.ignored\"]",
        ]
        var settings = SnapSettingsData()
        var shortcuts = SnapShortcutStore.defaults
        let report = SnapRectangleImport.parse(prefs, into: &settings, shortcuts: &shortcuts)
        func sc(_ a: SnapAction) -> SnapShortcut? { shortcuts.first { $0.action == a } }
        check(sc(.leftHalf)?.display == "⌥⌘←", "import leftHalf \(sc(.leftHalf)?.display ?? "nil")")
        check(sc(.topLeft)?.display == "⌥⇧⌘←", "import topLeft \(sc(.topLeft)?.display ?? "nil")")
        check(sc(.bottomLeft)?.display == "⌃⌥⇧⌘←", "import bottomLeft")
        check(sc(.almostMaximize)?.display == "⌃⌥⌘F", "import almostMaximize")
        check(sc(.center)?.display == "⌃⌥⇧⌘↓", "import center")
        check(sc(.smaller)?.keyCode == nil, "import keeps cleared shortcut cleared")
        check(sc(.firstThird)?.display == "⌃⌥D" && sc(.centerThird)?.display == "⌃⌥F", "import falls back to Rectangle defaults")
        check(report.unsupported.contains { $0.hasPrefix("toggleTodo") }, "import lists unsupported \(report.unsupported)")
        check(settings.repeatMode == .adjacentDisplay && settings.gaps.inner == 8 && settings.almostMaximizeWidth == 0.8,
              "import settings")
        check(settings.choice(for: .bottom, portrait: false) == .act(.almostMaximize)
              && settings.choice(for: .right, portrait: false) == .compound(.rightTopBottomHalf)
              && settings.choice(for: .left, portrait: false) == .compound(.leftTopBottomHalf), "import snap areas")
        check(sc(.topLeftEighth)?.display == "⌃⌥⌘1" && !report.unsupported.contains { $0.hasPrefix("topLeftEighth") },
              "import eighth shortcut")

        // WN-14: eighths compounds/actions import; anything without a counterpart is reported.
        var areaSettings = SnapSettingsData()
        var areaShortcuts = SnapShortcutStore.defaults
        let areaReport = SnapRectangleImport.parse([
            "landscapeSnapAreas": "[2,{\"compound\":-11},7,{\"compound\":-12},1,{\"action\":58},3,{\"action\":45},8,{\"compound\":-99}]",
            "subsequentExecutionMode": 3,
        ], into: &areaSettings, shortcuts: &areaShortcuts)
        check(areaSettings.choice(for: .top, portrait: false) == .compound(.topEighths)
              && areaSettings.choice(for: .bottom, portrait: false) == .compound(.bottomEighths)
              && areaSettings.choice(for: .topLeft, portrait: false) == .act(.topLeftEighth), "import eighths areas")
        check(areaReport.unsupported.contains { $0.contains("action 45") }
              && areaReport.unsupported.contains { $0.contains("compound -99") }, "import reports dropped areas \(areaReport.unsupported)")
        check(areaSettings.repeatMode == .adjacentDisplayOrCycle, "import repeat mode 3")
        var mode5 = SnapSettingsData()
        let mode5Report = SnapRectangleImport.parse(["subsequentExecutionMode": 5], into: &mode5, shortcuts: &areaShortcuts)
        check(mode5.repeatMode == .cycleSizes && mode5Report.unsupported.contains { $0.contains("mode 5") },
              "import reports degraded repeat mode")

        // WN-15: stock Rectangle ⌃⌥ arrows collide with AltSpace's own Space keys; reported, not hidden.
        let stock = SnapRectangleImport.stockDefaults(recommended: true)
        let stockItems = stock.map { SnapShortcut(action: $0.key, keyCode: $0.value.0, carbonFlags: $0.value.1, enabled: true) }
        let collisions = SnapRectangleImport.collisions(in: stockItems, against: ShortcutStore.defaults)
        check(collisions.contains { $0.action == .leftHalf } && collisions.contains { $0.action == .rightHalf },
              "import collisions \(collisions.map(\.action))")
        check(settings.ignoredApps == ["com.example.ignored"], "import ignored apps")

        // The shipped defaults equal what importing this Mac's Rectangle gives for the same actions.
        for action in [SnapAction.leftHalf, .topLeft, .bottomLeft, .almostMaximize, .center, .firstThird, .restore] {
            let ours = SnapShortcutStore.defaults.first { $0.action == action }
            check(ours?.display == sc(action)?.display, "default \(action) \(ours?.display ?? "-") vs import \(sc(action)?.display ?? "-")")
        }

        // WN-02: Drag's default combinations are not the modifiers of any stock Snap shortcut
        // (either Rectangle set) or of AltSpace's own table.
        let dragDefaults = DragShiftSettingsData()
        var usedModifiers = Set(SnapRectangleImport.stockDefaults(recommended: true).values.map(\.1))
        usedModifiers.formUnion(SnapRectangleImport.stockDefaults(recommended: false).values.map(\.1))
        usedModifiers.formUnion(SnapShortcutStore.defaults.map(\.carbonFlags))
        usedModifiers.formUnion(ShortcutStore.defaults.map(\.carbonFlags))
        check(!usedModifiers.contains(dragDefaults.move.modifiers) && !usedModifiers.contains(dragDefaults.resize.modifiers)
              && dragDefaults.move.mouseButton == .none && dragDefaults.resize.mouseButton != .none,
              "drag defaults free of shortcut modifiers")
        check(DragShiftModule.wantedKind(flags: dragDefaults.move.cgFlags, ownedLeft: true, ownedRight: false, keyBlocked: false,
                                         move: dragDefaults.move, resize: dragDefaults.resize) == .resize
              && DragShiftModule.wantedKind(flags: dragDefaults.move.cgFlags, ownedLeft: false, ownedRight: false, keyBlocked: false,
                                            move: dragDefaults.move, resize: dragDefaults.resize) == .move,
              "default drag: keys move, keys + button resize")

        // WN-03/04: a button trigger counts only for a press the tap took with the modifiers held,
        // and a typed key blocks the gesture until the modifiers change.
        let clickMove = DragShiftTrigger(enabled: true, modifiers: dragDefaults.move.modifiers, mouseButton: .left)
        let held = clickMove.cgFlags
        let noResize = DragShiftTrigger(modifiers: 0)
        check(DragShiftModule.wantedKind(flags: held, ownedLeft: false, ownedRight: false, keyBlocked: false,
                                         move: clickMove, resize: noResize) == nil
              && DragShiftModule.wantedKind(flags: held, ownedLeft: true, ownedRight: false, keyBlocked: false,
                                            move: clickMove, resize: noResize) == .move
              && DragShiftModule.wantedKind(flags: held, ownedLeft: true, ownedRight: false, keyBlocked: true,
                                            move: clickMove, resize: noResize) == nil
              && DragShiftModule.wantedKind(flags: held, ownedLeft: true, ownedRight: false,
                                            keyBlocked: false, move: clickMove, resize: DragShiftTrigger(modifiers: 0)) == .move
              && DragShiftModule.wantedKind(flags: [], ownedLeft: false, ownedRight: false, keyBlocked: false,
                                            move: dragDefaults.move, resize: dragDefaults.resize) == nil,
              "drag trigger state")

        // WN-25: when an app refuses the size, the edges not being dragged stay put.
        let wantedFrame = CGRect(x: 100, y: 100, width: 300, height: 200)
        check(DragShiftGeometry.origin(for: wantedFrame, actualSize: CGSize(width: 400, height: 250),
                                       anchor: .init(horizontal: -1, vertical: -1)) == CGPoint(x: 0, y: 50)
              && DragShiftGeometry.origin(for: wantedFrame, actualSize: CGSize(width: 400, height: 250),
                                          anchor: .init(horizontal: 1, vertical: 1)) == CGPoint(x: 100, y: 100),
              "resize anchor read-back")

        // Drag module geometry.
        let start = CGRect(x: 100, y: 100, width: 600, height: 400)
        check(DragShiftGeometry.anchor(for: CGPoint(x: 110, y: 110), in: start) == .init(horizontal: -1, vertical: -1), "anchor TL")
        check(DragShiftGeometry.anchor(for: CGPoint(x: 690, y: 300), in: start) == .init(horizontal: 1, vertical: 0), "anchor right edge")
        let grown = DragShiftGeometry.resized(start, anchor: .init(horizontal: 1, vertical: 1), delta: CGPoint(x: 50, y: 30))
        check(grown == CGRect(x: 100, y: 100, width: 650, height: 430), "resize BR \(grown)")
        let shrunk = DragShiftGeometry.resized(start, anchor: .init(horizontal: -1, vertical: 0), delta: CGPoint(x: 900, y: 0))
        check(shrunk.width == DragShiftGeometry.minimumSize.width && shrunk.maxX == start.maxX, "resize min \(shrunk)")
        let neighbour = CGRect(x: 720, y: 50, width: 500, height: 600)
        let snapped = DragShiftGeometry.snap(start.offsetBy(dx: 14, dy: 0), edges: .all, windows: [neighbour], screens: [],
                                             threshold: 10, moving: true)
        check(snapped.frame.maxX == neighbour.minX && snapped.guides.count == 1, "snap to neighbour \(snapped.frame)")
        let far = DragShiftGeometry.snap(start.offsetBy(dx: -40, dy: 0), edges: .all, windows: [neighbour], screens: [],
                                         threshold: 10, moving: true)
        check(far.frame == start.offsetBy(dx: -40, dy: 0) && far.guides.isEmpty, "no snap when far")
        let resizeSnap = DragShiftGeometry.snap(CGRect(x: 100, y: 100, width: 612, height: 400), edges: [.right], windows: [neighbour],
                                                screens: [], threshold: 10, moving: false)
        check(resizeSnap.frame.maxX == neighbour.minX && resizeSnap.frame.minX == 100, "resize edge snap \(resizeSnap.frame)")

        // NAT-06: never two window managers at once. A module runs only when on and its
        // competitor is not running; turning it on is refused while the competitor runs.
        typealias RunState = WindowModules.RunState
        check(RunState.of(enabled: false, competitorRunning: false) == .off
              && RunState.of(enabled: false, competitorRunning: true) == .off
              && RunState.of(enabled: true, competitorRunning: false) == .on
              && RunState.of(enabled: true, competitorRunning: true) == .paused,
              "module run state table")
        check(RunState.canTurnOn(competitorRunning: false) && !RunState.canTurnOn(competitorRunning: true),
              "turning on refused while the competitor runs")
        check(WindowModules.Module.snap.competitorBundleIDs.contains(WindowModules.rectangleBundleID)
              && WindowModules.Module.snap.competitorBundleIDs.contains(WindowModules.rectangleProBundleID)
              && WindowModules.Module.drag.competitorBundleIDs == [WindowModules.swiftShiftBundleID],
              "competitor bundle ids")

        // NAT-07: macOS tiling preferences. Absent keys are macOS's default (on); 0/false is off.
        let absent = NativeTiling.state(windowManager: { _ in nil }, dock: { _ in nil })
        check(absent == .allOn, "native tiling: absent keys read as on \(absent)")
        let wmOff: [String: Any] = [NativeTiling.edgeTilingKey: NSNumber(value: false),
                                    NativeTiling.topFillKey: NSNumber(value: 0),
                                    NativeTiling.optionAcceleratorKey: "0"]
        let dockOff: [String: Any] = [NativeTiling.topDragMissionControlKey: NSNumber(value: false)]
        check(NativeTiling.state(windowManager: { wmOff[$0] }, dock: { dockOff[$0] }) == .allOff,
              "native tiling: explicit off values read as off")
        let mixed = NativeTiling.state(windowManager: { [NativeTiling.edgeTilingKey: NSNumber(value: true),
                                                         NativeTiling.topFillKey: NSNumber(value: false)][$0] },
                                       dock: { dockOff[$0] })
        check(mixed == NativeTiling.State(edgeTiling: true, topFill: false, optionAccelerator: true, topDragMissionControl: false),
              "native tiling: mixed \(mixed)")
        check(NativeTiling.snapNotice(for: .allOff) == nil && NativeTiling.snapNotice(for: .allOn) != nil,
              "native tiling notice only when something is left to macOS")

        // Decision table: which parts of a drag Snap may act on, for every combination.
        let sides: [SnapEdge] = [.left, .right, .topLeft, .topRight, .bottomLeft, .bottomRight]
        for bits in 0..<16 {
            let native = NativeTiling.State(edgeTiling: bits & 1 != 0, topFill: bits & 2 != 0,
                                            optionAccelerator: bits & 4 != 0, topDragMissionControl: bits & 8 != 0)
            let tag = "[native \(bits)]"
            for edge in sides {
                check(SnapDragGate.allowsEdge(edge, native: native) == !native.edgeTiling, "\(tag) \(edge) follows edge tiling")
            }
            check(SnapDragGate.allowsEdge(.top, native: native) == !(native.topFill || native.topDragMissionControl),
                  "\(tag) top edge free only when neither fill nor Mission Control")
            check(SnapDragGate.allowsEdge(.bottom, native: native), "\(tag) bottom edge always Snap's")
            check(SnapDragGate.allowsLayer(.sixths, native: native) && SnapDragGate.allowsLayer(.edges, native: native),
                  "\(tag) ⌃ sixths always Snap's")
            check(SnapDragGate.allowsLayer(.thirds, native: native) == !native.optionAccelerator
                  && SnapDragGate.allowsLayer(.eighths, native: native) == !native.optionAccelerator,
                  "\(tag) ⌥ layers follow the ⌥ accelerator")
            check(SnapDragGate.inert(option: true, native: native) == native.optionAccelerator
                  && !SnapDragGate.inert(option: false, native: native),
                  "\(tag) ⌥ hands the drag to macOS only with the accelerator on")
            // Every edge allowed by the gate must be one macOS leaves alone (no double tile).
            for edge in SnapEdge.allCases where SnapDragGate.allowsEdge(edge, native: native) {
                let nativeActs: Bool
                switch edge {
                case .top: nativeActs = native.topFill || native.topDragMissionControl
                case .bottom: nativeActs = false
                default: nativeActs = native.edgeTiling
                }
                check(!nativeActs, "\(tag) \(edge) would double-tile")
            }
        }
        check(SnapEdge.allCases.allSatisfy { SnapDragGate.allowsEdge($0, native: .allOff) }
              && SnapZoneLayer.allCases.allSatisfy { SnapDragGate.allowsLayer($0, native: .allOff) },
              "tiling off: every Snap area and layer works")

        return r
    }
}

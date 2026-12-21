import Foundation
import simd

/// Two windows, whichever comes first.
struct WindowPair: Hashable, Sendable {
    let first: String, second: String

    init(_ a: String, _ b: String) { (first, second) = a < b ? (a, b) : (b, a) }

    func contains(_ agentID: String) -> Bool { first == agentID || second == agentID }
}

/// The windows of one row on their circle round the user: how much of it they need, how near the row can
/// come before it is full, and where they stand so that none bumps into the next.
///
/// Angles are about the middle of the level rows rest at, where the user last arranged the windows from.
/// They do not follow every movement of the head, so a user who leans does not make windows jostle.
struct RowCircle: Equatable, Sendable {
    struct Window: Equatable, Sendable {
        let agentID: String
        /// From the middle of the level.
        var offset: SIMD3<Float>
        /// Half the window's own size, in meters.
        let half: SIMD2<Float>
        /// The distance the Settings tabs extend beyond the leading edge, in meters.
        let leadingWidth: Float
        /// Whether it stays at its distance as the row comes nearer or goes out.
        var isFixed = false
        /// Where it stands round the user whatever the others need, as an azimuth: the window in the hand,
        /// which the others make room for.
        var pinned: Float?
    }

    /// The least room between neighbors, seen from the middle.
    static let gap = Double(SpatialTurntableController.tileRowSmallestGap)
    static let gapMarkerMargin: Float = 3 * .pi / 180
    /// An open sector is both substantial in angle and clearly separated from the next gap.
    private static let openSectorMinimum: Float = .pi / 4

    struct Gap: Equatable {
        let start: Float
        let end: Float
        var width: Float { end - start }
    }

    /// One gap per window, from its clockwise edge to the next window's leading edge.
    /// Edge offsets are relative to each window's displayed center.
    func gaps(edges: [(left: Float, right: Float)]) -> [Gap] {
        windows.indices.map { left in
            let right = (left + 1) % windows.count
            let start = Float(azimuths[left])
            return Gap(start: start + edges[left].right, end: start + Float(round(left, to: right)) + edges[right].left)
        }
    }

    struct GapPlan: Equatable {
        let index: Int
        let openSector: Int?
        let reference: Float
        let share: Float
        var target: Float { reference + share }
    }

    static func openSector(in gaps: [Gap]) -> Int? {
        let positive = gaps.indices.filter { gaps[$0].width > 0 }.sorted { gaps[$0].width < gaps[$1].width }
        guard let largest = positive.last, positive.count >= 2 else { return nil }
        let second = gaps[positive[positive.count - 2]].width
        return gaps[largest].width > max(openSectorMinimum, 2 * second) ? largest : nil
    }

    /// Leave out a single dominant open sector and use the mean of the other ordinary
    /// gaps as the reference. On a full circle the selected gap gets its share too.
    static func gapPlans(_ gaps: [Gap]) -> [GapPlan] {
        let positive = gaps.indices.filter { gaps[$0].width > 0 }.sorted { gaps[$0].width < gaps[$1].width }
        guard positive.count >= 2 else { return [] }
        let openSector = openSector(in: gaps)
        let ordinary = positive.filter { $0 != openSector }
        guard ordinary.count >= 2 else { return [] }
        let total = ordinary.reduce(Float(0)) { $0 + gaps[$1].width }
        return ordinary.compactMap { index in
            let width = gaps[index].width
            let reference = (total - width) / Float(ordinary.count - 1)
            guard width > reference + gapMarkerMargin else { return nil }
            let share = openSector == nil ? (width - reference) / Float(gaps.count) : 0
            return GapPlan(index: index, openSector: openSector, reference: reference, share: share)
        }
    }

    /// Round to the right from straight behind.
    let windows: [Window]
    private let azimuths: [Double]
    private let eyeHeight: Float
    /// How much nearer to each other each two may be than their sizes need, because the user put one
    /// over the other: in radians, by their places in `windows`.
    private let overlaps: [[Double]]
    /// The room to either side of a pinned window.
    var pinnedGap = RowCircle.gap

    init(_ windows: [Window], eyeHeight: Float, overlap: (WindowPair) -> Float?) {
        let sorted = windows.map { (window: $0, azimuth: Double(SpatialTurntableController.horizontalAzimuth(of: $0.offset))) }
            .sorted { ($0.azimuth, $0.window.agentID) < ($1.azimuth, $1.window.agentID) }
        self.windows = sorted.map(\.window)
        self.eyeHeight = eyeHeight
        azimuths = sorted.map(\.azimuth)
        overlaps = sorted.map { a in
            sorted.map { b in a.window.agentID == b.window.agentID ? 0 : Double(overlap(WindowPair(a.window.agentID, b.window.agentID)) ?? 0) }
        }
    }

    // MARK: - Room

    /// How far round to each side a window reaches, at the corners that tilt toward the user.
    static func reach(_ half: SIMD2<Float>, leadingWidth: Float, distance: Float, rise: Float) -> (left: Float, right: Float) {
        let near = distance - half.y * abs(sin(atan2(rise, distance)))
        return (atan2(half.x + leadingWidth, near), atan2(half.x, near))
    }

    /// Where a window at `offset` is with the row `multiplier` times as far round the user, at its own
    /// height, and no nearer across than `nearestAcross` lets it come.
    static func place(_ offset: SIMD3<Float>, times multiplier: Float, nearest: Float) -> SIMD3<Float> {
        let own = SIMD2(offset.x, offset.z), across = own * multiplier, distance = simd_length(across)
        let least = nearestAcross(own: simd_length(own), height: offset.y, nearest: nearest)
        guard distance < least else { return SIMD3(across.x, offset.y, across.y) }
        let near = distance > 1e-4 ? across * (least / distance) : SIMD2(0, -least)
        return SIMD3(near.x, offset.y, near.y)
    }

    /// How near round the user, across, a window `height` above the middle of the level may come: as near
    /// as keeps it `nearest` from that middle. One higher or lower than `nearest` cannot come that near
    /// the head, and comes no nearer across than `nearest`. Only pulling past the end brings one nearer
    /// than that, and then by less than `longestOverpull` lets it: one whose own place is nearer still is
    /// overhead or underfoot by the user's hand, and stays there.
    static func nearestAcross(own: Float, height: Float, nearest: Float) -> Float {
        if abs(height) < nearest { return (nearest * nearest - height * height).squareRoot() }
        return own < nearest * exp(-SpatialTurntableController.longestOverpull) ? own : nearest
    }

    /// How far each window reaches to either side with the row `multiplier` times as far away, drawn at
    /// the given size and forward travel in meters.
    func reaches(times multiplier: Float, nearest: Float, effects: [SIMD2<Float>]) -> [(left: Double, right: Double)] {
        zip(windows, effects).map { window, view in
            let place = Self.place(window.offset, times: window.isFixed ? 1 : multiplier, nearest: nearest)
            let distance = hypot(place.x, place.z), rise = place.y - eyeHeight
            let radius = hypot(distance, rise)
            let travel = min(max(view.y, 0), max(radius - SpatialTurntableController.headClearance, 0))
            let factor = radius > 0 ? 1 - travel / radius : 1
            let reach = Self.reach(window.half * view.x, leadingWidth: window.leadingWidth * view.x,
                                   distance: distance * factor, rise: rise * factor)
            return (Double(reach.left), Double(reach.right))
        }
    }

    /// How far round to the right of window `i` window `j` is.
    private func round(_ i: Int, to j: Int) -> Double { azimuths[j] - azimuths[i] + (j > i ? 0 : 2 * .pi) }

    /// How far round to the right of window `i` window `j` has to be.
    private func room(_ i: Int, to j: Int, _ reaches: [(left: Double, right: Double)]) -> Double {
        max(reaches[i].right + reaches[j].left + (windows[i].pinned == nil && windows[j].pinned == nil ? Self.gap : pinnedGap)
            - (round(i, to: j) <= .pi ? overlaps[i][j] : 0), 0)
    }

    /// How much of the circle the windows need, next to each other at the smallest gap: the longest way
    /// round from one to another, since a small window in front of a wide one may need no room itself.
    func needed(_ reaches: [(left: Double, right: Double)]) -> Double {
        let count = windows.count
        let widths = reaches.map { $0.left + $0.right }
        guard count > 1, let widest = widths.indices.max(by: { widths[$0] < widths[$1] }) else { return 0 }
        var longest = [Double](repeating: 0, count: count + 1)
        for step in 1...count {
            let to = (widest + step) % count
            for earlier in max(0, step - count + 1)..<step {
                let from = (widest + earlier) % count
                longest[step] = max(longest[step], longest[earlier] + room(from, to: to, reaches))
            }
        }
        return longest[count]
    }

    /// The least multiple of its distance, from `least` up, at which the whole row fits round the user
    /// wherever they face: `seen` gives each window's size with the head toward one direction.
    func leastMultiplier(
        from least: Float, nearest: Float, drawnEffects: [SIMD2<Float>], seen: (SIMD3<Float>) -> [SIMD2<Float>]
    ) -> Float {
        guard windows.count > 1 else { return least }
        // The windows take the most room with the head toward one of them, or between two.
        let directions = windows.map { simd_normalize($0.offset - SIMD3(0, eyeHeight, 0)) }
        let facings = directions + zip(directions, directions.dropFirst() + directions.prefix(1)).compactMap { a, b in
            let middle = a + b
            return simd_length(middle) > 0.01 ? simd_normalize(middle) : nil
        }
        let views = [drawnEffects] + facings.map(seen)
        func fits(_ multiplier: Float) -> Bool {
            views.allSatisfy { needed(reaches(times: multiplier, nearest: nearest, effects: $0)) <= 2 * .pi }
        }
        return Self.leastFittingMultiplier(from: least, fits: fits) ?? max(least, 1)
    }

    /// Least outward scale that fits, when the starting layout needs more room.
    static func leastFittingMultiplier(from least: Float, fits: (Float) -> Bool) -> Float? {
        if fits(least) { return least }
        var low = least, high = max(2 * least, 1)
        while !fits(high) {
            (low, high) = (high, 2 * high)
            // Nothing but what stays at its distance fills it.
            guard high < 1024 else { return nil }
        }
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if fits(middle) { high = middle } else { low = middle }
        }
        return high
    }

    // MARK: - Places

    /// How far round to the right of its own place each window stands, so that each has its room: the
    /// least there can be, all together, which keeps them in order. They go round the sides and on behind
    /// only as far as that takes. Where the whole circle has too little, they share what there is.
    func spread(_ reaches: [(left: Double, right: Double)]) -> [Double] {
        let count = windows.count
        var moved = zip(windows, azimuths).map { window, azimuth in
            window.pinned.map { Double(SpatialTurntableController.shortestAngleDelta(from: Float(azimuth), to: $0)) } ?? 0
        }
        guard count > 1 else { return moved }
        let share = min(2 * .pi / max(needed(reaches), 1e-6) * (1 - 1e-7), 1)
        var pairs: [(left: Int, right: Int, missing: Double, push: Double)] = []
        for left in 0..<count {
            for right in 0..<count where right != left {
                pairs.append((left, right, room(left, to: right, reaches) * share - round(left, to: right), 0))
            }
        }
        guard pairs.contains(where: { $0.missing - moved[$0.right] + moved[$0.left] > 1e-7 }) else { return moved }
        // How much each gives way: a pinned one not at all.
        let gives = windows.map { $0.pinned == nil ? 1.0 : 0 }
        // The nearest point to everything in its own place that gives every pair its room (Hildreth's
        // method): each pair pushes its two apart by what is missing, and takes back what it need not have.
        for _ in 0..<2000 {
            var most = 0.0
            for index in pairs.indices {
                let pair = pairs[index], give = gives[pair.left] + gives[pair.right]
                guard give > 0 else { continue }
                let push = max((pair.missing - moved[pair.right] + moved[pair.left]) / give, -pair.push)
                guard push != 0 else { continue }
                pairs[index].push += push
                moved[pair.right] += push * gives[pair.right]
                moved[pair.left] -= push * gives[pair.left]
                most = max(most, abs(push))
            }
            if most < 1e-8 { break }
        }
        return moved
    }

    /// The way round, as an azimuth, a window would have of its own for it to stand `azimuth` round among
    /// these windows, which stand `moved` from theirs: as far between the same two.
    func own(_ azimuth: Float, among moved: [Double]) -> Float {
        guard windows.count > 1, moved.contains(where: { abs($0) > 1e-6 }) else { return azimuth }
        func turn(_ angle: Double) -> Double { let turn = angle.truncatingRemainder(dividingBy: 2 * .pi); return turn < 0 ? turn + 2 * .pi : turn }
        let stand = zip(azimuths, moved).map { $0 + $1 }
        let left = stand.indices.min { turn(Double(azimuth) - stand[$0]) < turn(Double(azimuth) - stand[$1]) }!
        let right = (left + 1) % windows.count
        let between = turn(stand[right] - stand[left])
        let share = between > 1e-6 ? turn(Double(azimuth) - stand[left]) / between : 0
        return Float(azimuths[left] + share * round(left, to: right))
    }
}

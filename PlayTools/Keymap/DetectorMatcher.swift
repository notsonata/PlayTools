//
//  DetectorMatcher.swift
//  PlayTools
//
//  Decides whether a screen detector's region looks like its reference captures.
//
//  Game UI sits on top of a moving game world, so a plain colour comparison fails as soon as the
//  ground behind a menu icon changes. Matching therefore leans on the region's outlines: the
//  direction of strong edges, which belong to the UI and stay put whatever is behind it. Edges
//  are weighted by strength, so crisp UI outlines count more than soft background detail. With
//  several reference captures, only edges and colours present in all of them are used, which
//  drops the background entirely. Colour is compared only where it is stable, ignoring the
//  pixels that differ most.
//
//  Solid UI that doesn't move (menus, dialog boxes, icons on opaque panels) can instead be compared
//  pixel by pixel: every stable pixel's colour against the live region, ignoring the pixels that
//  differ between reference captures. That tells apart icons with the same outline but a different
//  glyph, and fails as it should on see-through HUD, whose pixels change with the world behind it.
//
//  Plain Swift on RGB byte grids, so it can be tested without a screen.
//

// swiftlint:disable file_length
import CoreGraphics
import Foundation

/// A pixel on a stable edge, with the edge's direction (unit vector) and strength
struct ReferenceEdge {
    let index: Int
    let dirX: Float
    let dirY: Float
    let weight: Float
}

struct DetectorReference {
    let width: Int
    let height: Int
    /// Pixels on a stable edge, with their reference direction (unit vector) and weight
    fileprivate let edges: [ReferenceEdge]
    fileprivate let edgeWeight: Float
    /// Mean colour per pixel
    fileprivate let colours: [Float]
    /// Pixels whose colour is the same in every reference capture (all pixels with one capture)
    fileprivate let stablePixels: [Int]
    fileprivate let samples: Int

    /// Edge strength (Sobel, 0–255 luminance) that counts as an outline
    static let edgeThreshold: Float = 70
    /// Fewer stable edge pixels than this and the region is judged by colour alone
    static let minimumEdges = 8

    // swiftlint:disable:next function_body_length
    init?(samples: [Data], width: Int, height: Int) {
        let count = width * height
        let usable = samples.filter { $0.count == count * 3 }
        guard width >= 3, height >= 3, !usable.isEmpty else { return nil }
        self.width = width
        self.height = height
        self.samples = usable.count

        let rgbs = usable.map { DetectorMatcher.floats($0) }
        let gradients = rgbs.map { DetectorMatcher.gradient($0, width, height) }

        // Edges strong in every capture and pointing the same way in every capture
        var edges: [ReferenceEdge] = []
        var totalWeight: Float = 0
        for index in 0..<count {
            let first = gradients[0]
            let magnitude = hypot(first.gradX[index], first.gradY[index])
            guard magnitude >= DetectorReference.edgeThreshold else { continue }
            let dirX = first.gradX[index] / magnitude, dirY = first.gradY[index] / magnitude
            var weakest = magnitude
            var consistent = true
            for other in gradients.dropFirst() {
                let otherMagnitude = hypot(other.gradX[index], other.gradY[index])
                let cosine = otherMagnitude > 0
                    ? abs(other.gradX[index] * dirX + other.gradY[index] * dirY) / otherMagnitude : 0
                if otherMagnitude < DetectorReference.edgeThreshold || cosine < 0.8 {
                    consistent = false
                    break
                }
                weakest = min(weakest, otherMagnitude)
            }
            if consistent {
                edges.append(ReferenceEdge(index: index, dirX: dirX, dirY: dirY, weight: weakest))
                totalWeight += weakest
            }
        }
        self.edges = edges
        edgeWeight = totalWeight

        var colours = [Float](repeating: 0, count: count * 3)
        for rgb in rgbs {
            for index in 0..<(count * 3) {
                colours[index] += rgb[index] / Float(rgbs.count)
            }
        }
        self.colours = colours

        // With several captures, colours that change between them are background
        if rgbs.count > 1 {
            stablePixels = (0..<count).filter { pixel in
                rgbs.allSatisfy { rgb in
                    (0..<3).allSatisfy { channel in
                        abs(rgb[pixel * 3 + channel] - colours[pixel * 3 + channel]) < 28
                    }
                }
            }
        } else {
            stablePixels = Array(0..<count)
        }
    }

    var hasEdges: Bool { edges.count >= DetectorReference.minimumEdges }
}

/// A live picture's colours and edges, worked out once so a detector can be tried at many places in it
struct DetectorLive {
    let width: Int
    let height: Int
    fileprivate let rgb: [Float]
    fileprivate let gradX: [Float]
    fileprivate let gradY: [Float]

    /// `edges`: work out edges too. Comparing pixels doesn't need them.
    init?(_ data: Data, width: Int, height: Int, edges: Bool = true) {
        guard width >= 3, height >= 3, data.count == width * height * 3 else { return nil }
        self.width = width
        self.height = height
        rgb = DetectorMatcher.floats(data)
        guard edges else {
            gradX = []
            gradY = []
            return
        }
        let gradient = DetectorMatcher.gradient(rgb, width, height)
        gradX = gradient.gradX
        gradY = gradient.gradY
    }
}

/// A detector's region placed in a live picture, with its top left corner at `left`, `top`
private struct PlacedRegion {
    let picture: DetectorLive
    let left: Int
    let top: Int
    let width: Int
    let height: Int

    init?(_ picture: DetectorLive, column: Int, row: Int, _ reference: DetectorReference) {
        guard column >= 0, row >= 0, column + reference.width <= picture.width,
              row + reference.height <= picture.height else { return nil }
        self.picture = picture
        left = column
        top = row
        width = reference.width
        height = reference.height
    }

    /// Index in the picture of the region's pixel at `column`, `row`
    func index(_ column: Int, _ row: Int) -> Int {
        (row + top) * picture.width + column + left
    }
}

enum DetectorMatcher {
    struct Score {
        /// Share of the reference outline found now, weighted by edge strength (nil without edges)
        let edges: Double?
        /// Colour difference beside the outline, on whichever side matches best (nil without edges)
        let outlineColour: Double?
        /// Average colour difference of the most similar stable pixels, 0 (same) to 1 (nil if unused)
        let colour: Double?
        let matches: Bool
        /// One number to show: 0 is identical, 1 is nothing alike
        let difference: Double
        /// Comparing pixels: share of stable pixels that look the same, here or one pixel off
        var pixels: Double?
        /// Comparing pixels: share that look the same right here, so the place lined up exactly wins a tie
        var exactPixels: Double?
        /// Found by searching: how far from where it's expected, in capture pixels
        var offset: CGVector?

        /// 0 (nothing alike) to 1 (identical), to show how close the detector is to matching
        var likeness: Double { pixels ?? 1 - difference }
        /// `likeness` in whole percent, rounded down so it never shows the limit before reaching it
        var percent: Int { Int((likeness * 100).rounded(.down)) }
        /// `offset` rounded to whole pixels, nil when the region was judged where it's expected
        var movedBy: (dx: Int, dy: Int)? {
            guard let offset = offset else { return nil }
            let moved = (dx: Int(offset.dx.rounded()), dy: Int(offset.dy.rounded()))
            return moved.dx == 0 && moved.dy == 0 ? nil : moved
        }
    }

    /// Calibrated on UI drawn over grass, cobblestone, sky, dark rooms and foliage: real matches
    /// found at least 0.87 of the outline with the colour beside it within 0.12, and a dimmed
    /// icon 0.79; the same backgrounds without the icon never passed 0.65 of the outline.
    struct Tolerance {
        /// Least share of the reference outline that must be present
        let edges: Double
        /// Largest colour difference beside the outline
        let side: Double
        /// Share of the outline that counts as a match even if the colours beside it changed,
        /// for UI that's dimmed, like a skill on cooldown
        let clearOutline: Double
        /// Largest colour difference for regions without outlines
        let colour: Double

        static let strict = Tolerance(edges: 0.8, side: 0.12, clearOutline: 0.9, colour: 0.07)
        static let normal = Tolerance(edges: 0.7, side: 0.15, clearOutline: 0.77, colour: 0.11)
        static let loose = Tolerance(edges: 0.66, side: 0.17, clearOutline: 0.72, colour: 0.17)

        /// Set to compare pixel by pixel instead of by outlines
        var pixels: PixelTolerance?
    }

    /// Share of stable pixels used for colour: the rest, the most different, are ignored
    private static let colourKeep = 0.7

    static func score(_ live: Data, against reference: DetectorReference, tolerance: Tolerance) -> Score? {
        guard let picture = DetectorLive(live, width: reference.width, height: reference.height,
                                         edges: tolerance.pixels == nil) else { return nil }
        return score(picture, column: 0, row: 0, against: reference, tolerance: tolerance)
    }

    /// Scores the detector's region placed with its top left corner at `column`, `row` of a live picture
    static func score(_ picture: DetectorLive, column: Int, row: Int,
                      against reference: DetectorReference, tolerance: Tolerance) -> Score? {
        guard let placed = PlacedRegion(picture, column: column, row: row, reference) else { return nil }
        if let pixels = tolerance.pixels {
            return pixelScore(placed, reference, pixels)
        }

        var edgeScore: Double?
        var outlineScore: Double?
        if reference.hasEdges {
            var found: Float = 0
            var sideTotal: Float = 0
            for edge in reference.edges {
                if edgePresent(edge, placed) {
                    found += edge.weight
                }
                sideTotal += sideDifference(edge, placed, reference) * edge.weight
            }
            edgeScore = Double(found / max(reference.edgeWeight, 1))
            outlineScore = Double(sideTotal / max(reference.edgeWeight, 1))
        }

        // Colour: always for regions without outlines, and where several captures agree on it
        var colourScore: Double?
        let useColour = !reference.hasEdges || (reference.samples > 1 && reference.stablePixels.count >= 10)
        if useColour, !reference.stablePixels.isEmpty {
            var differences: [Float] = []
            differences.reserveCapacity(reference.stablePixels.count)
            for pixel in reference.stablePixels {
                differences.append(colourDifference(pixel, placed, reference))
            }
            differences.sort()
            let kept = max(Int(Double(differences.count) * colourKeep), 1)
            colourScore = Double(differences[0..<kept].reduce(0, +) / Float(kept))
        }

        var matches = true
        var difference = 0.0
        if let edgeScore = edgeScore, let outlineScore = outlineScore {
            // The outline must be there, and the UI beside it must look the same. A very clear
            // outline is enough on its own.
            let outlineMatches = edgeScore >= tolerance.edges && outlineScore <= tolerance.side
            matches = outlineMatches || edgeScore >= tolerance.clearOutline
            difference = max(1 - edgeScore, min(outlineScore / (tolerance.side * 2), 1))
        }
        if let colourScore = colourScore {
            // Alongside outlines, colour is checked only where several captures agree on it, so
            // it's the UI's own colour and can be held to the same limit
            let limit = tolerance.colour
            matches = matches && colourScore <= limit
            difference = max(difference, min(colourScore / (limit * 2), 1))
        }
        return Score(edges: edgeScore, outlineColour: outlineScore, colour: colourScore, matches: matches,
                     difference: difference)
    }

    /// A quick likeness for searching, higher is closer: the share of the outline found, or for
    /// regions without outlines how close the colours are
    static func quickLikeness(_ picture: DetectorLive, column: Int, row: Int,
                              against reference: DetectorReference, pixels: PixelTolerance? = nil) -> Double? {
        guard let placed = PlacedRegion(picture, column: column, row: row, reference) else { return nil }
        if let pixels = pixels {
            return quickPixelLikeness(placed, reference, pixels)
        }
        if reference.hasEdges {
            var found: Float = 0
            for edge in reference.edges where edgePresent(edge, placed) {
                found += edge.weight
            }
            return Double(found / max(reference.edgeWeight, 1))
        }
        guard !reference.stablePixels.isEmpty else { return nil }
        var total: Float = 0
        for pixel in reference.stablePixels {
            total += colourDifference(pixel, placed, reference)
        }
        return 1 - Double(total / Float(reference.stablePixels.count))
    }

    private static func colourDifference(_ pixel: Int, _ placed: PlacedRegion,
                                         _ reference: DetectorReference) -> Float {
        let base = pixel * 3
        let live = placed.index(pixel % reference.width, pixel / reference.width) * 3
        let red = abs(placed.picture.rgb[live] - reference.colours[base])
        let green = abs(placed.picture.rgb[live + 1] - reference.colours[base + 1])
        let blue = abs(placed.picture.rgb[live + 2] - reference.colours[base + 2])
        return (red + green + blue) / 765
    }

    /// The reference edge is in the live picture: strong enough and lined up the same way, at its
    /// pixel or one pixel either side across it (captures can be scaled a little differently).
    /// Either side may be brighter, since the world behind a see-through outline can be lighter or darker.
    private static func edgePresent(_ edge: ReferenceEdge, _ placed: PlacedRegion) -> Bool {
        let width = placed.width, height = placed.height
        let column = edge.index % width, row = edge.index / width
        let stepX = Int(edge.dirX.rounded()), stepY = Int(edge.dirY.rounded())
        for offset in [0, 1, -1] {
            let col = column + stepX * offset, line = row + stepY * offset
            // The region's own border has no edges, as when it's sampled on its own
            guard col >= 1, line >= 1, col < width - 1, line < height - 1 else { continue }
            let index = placed.index(col, line)
            let gradX = placed.picture.gradX[index], gradY = placed.picture.gradY[index]
            let magnitude = hypot(gradX, gradY)
            guard magnitude >= DetectorReference.edgeThreshold * 0.6 else { continue }
            if abs(gradX * edge.dirX + gradY * edge.dirY) / magnitude >= 0.8 {
                return true
            }
        }
        return false
    }

    /// Colour difference just beside an outline, on the side that matches better: one side of a
    /// UI outline is the UI itself, which looks the same whatever the world behind it is doing
    private static func sideDifference(_ edge: ReferenceEdge, _ placed: PlacedRegion,
                                       _ reference: DetectorReference) -> Float {
        let width = placed.width, height = placed.height
        let column = edge.index % width, row = edge.index / width
        let stepX = Int(edge.dirX.rounded()), stepY = Int(edge.dirY.rounded())
        var best: Float = 1
        for offset in [-1, 1] {
            let col = column + stepX * offset, line = row + stepY * offset
            guard col >= 0, line >= 0, col < width, line < height else { continue }
            best = min(best, colourDifference(line * width + col, placed, reference))
        }
        return best
    }

    // MARK: - Image helpers

    fileprivate static func liveIndex(_ pixel: Int, _ placed: PlacedRegion, _ reference: DetectorReference) -> Int {
        placed.index(pixel % reference.width, pixel / reference.width)
    }

    /// Per pixel, the strongest edge of the three colour channels, so an outline shows up even
    /// where it's as bright as what's behind it but a different colour
    fileprivate static func gradient(_ rgb: [Float], _ width: Int, _ height: Int) -> (gradX: [Float], gradY: [Float]) {
        let count = width * height
        var channels: [[Float]] = [[], [], []]
        for channel in 0..<3 {
            channels[channel].reserveCapacity(count)
            for pixel in 0..<count {
                channels[channel].append(rgb[pixel * 3 + channel])
            }
        }
        let sobels = channels.map { sobel($0, width, height) }
        var gradX = [Float](repeating: 0, count: count)
        var gradY = [Float](repeating: 0, count: count)
        for pixel in 0..<count {
            var best: Float = -1
            for channelGradient in sobels {
                let magnitude = hypot(channelGradient.gradX[pixel], channelGradient.gradY[pixel])
                if magnitude > best {
                    best = magnitude
                    gradX[pixel] = channelGradient.gradX[pixel]
                    gradY[pixel] = channelGradient.gradY[pixel]
                }
            }
        }
        return (gradX, gradY)
    }

    fileprivate static func floats(_ data: Data) -> [Float] {
        data.map { Float($0) }
    }

    fileprivate static func luminance(_ rgb: [Float]) -> [Float] {
        var lum: [Float] = []
        lum.reserveCapacity(rgb.count / 3)
        for base in stride(from: 0, to: rgb.count, by: 3) {
            let red: Float = 0.299 * rgb[base]
            let green: Float = 0.587 * rgb[base + 1]
            let blue: Float = 0.114 * rgb[base + 2]
            lum.append(red + green + blue)
        }
        return lum
    }

    /// Sobel gradients, scaled so a hard black-to-white step reads about 255
    fileprivate static func sobel(_ lum: [Float], _ width: Int, _ height: Int) -> (gradX: [Float], gradY: [Float]) {
        var gradX = [Float](repeating: 0, count: lum.count)
        var gradY = [Float](repeating: 0, count: lum.count)
        guard width >= 3, height >= 3 else { return (gradX, gradY) }
        func at(_ col: Int, _ row: Int) -> Float { lum[row * width + col] }
        for row in 1..<(height - 1) {
            for col in 1..<(width - 1) {
                let right: Float = at(col + 1, row - 1) + 2 * at(col + 1, row) + at(col + 1, row + 1)
                let left: Float = at(col - 1, row - 1) + 2 * at(col - 1, row) + at(col - 1, row + 1)
                let below: Float = at(col - 1, row + 1) + 2 * at(col, row + 1) + at(col + 1, row + 1)
                let above: Float = at(col - 1, row - 1) + 2 * at(col, row - 1) + at(col + 1, row - 1)
                gradX[row * width + col] = (right - left) / 4
                gradY[row * width + col] = (below - above) / 4
            }
        }
        return (gradX, gradY)
    }
}

// MARK: - Comparing pixels

extension DetectorMatcher {
    /// Calibrated offline on a 44×44 region around an opaque icon, captured three times over
    /// changing game world: on new backgrounds, with compression-like noise and shifted a pixel, at
    /// least 99.3% of its stable pixels matched (95.3% shifted half a pixel, which only Exact
    /// refuses); the same icon with its glyph flipped at most 91.7%; world without the icon at most
    /// 48%. See-through HUD captured once matched only 27–99%, so it's left to outlines.
    struct PixelTolerance {
        /// Largest difference per colour channel (0–255) for a pixel to count as the same
        let channel: Float
        /// Least share of the stable pixels that must be the same
        let share: Double

        static let strict = PixelTolerance(channel: 15, share: 0.97)
        static let normal = PixelTolerance(channel: 26, share: 0.95)
        static let loose = PixelTolerance(channel: 38, share: 0.93)
    }

    /// Fewer stable pixels than this and there's nothing to compare
    static let minimumPixels = 10

    fileprivate static func pixelScore(_ placed: PlacedRegion, _ reference: DetectorReference,
                                       _ limits: PixelTolerance) -> Score {
        let stable = reference.stablePixels
        guard stable.count >= minimumPixels else {
            return Score(edges: nil, outlineColour: nil, colour: nil, matches: false, difference: 1,
                         pixels: 0, exactPixels: 0)
        }
        var exact = 0
        var nearby = 0
        for pixel in stable {
            if same(pixel, at: liveIndex(pixel, placed, reference), placed, reference, limits) {
                exact += 1
            } else if sameNearby(pixel, placed, reference, limits) {
                nearby += 1
            }
        }
        let total = Double(stable.count)
        let share = Double(exact + nearby) / total
        return Score(edges: nil, outlineColour: nil, colour: nil, matches: share >= limits.share,
                     difference: 1 - share, pixels: share, exactPixels: Double(exact) / total)
    }

    /// Share of stable pixels the same right here, for the search's coarse pass
    fileprivate static func quickPixelLikeness(_ placed: PlacedRegion, _ reference: DetectorReference,
                                               _ limits: PixelTolerance) -> Double? {
        let stable = reference.stablePixels
        guard stable.count >= minimumPixels else { return nil }
        var exact = 0
        for pixel in stable where same(pixel, at: liveIndex(pixel, placed, reference), placed, reference, limits) {
            exact += 1
        }
        return Double(exact) / Double(stable.count)
    }

    /// The reference pixel's colour is within the limit on every channel at this live pixel
    private static func same(_ pixel: Int, at live: Int, _ placed: PlacedRegion,
                             _ reference: DetectorReference, _ limits: PixelTolerance) -> Bool {
        let base = pixel * 3, index = live * 3
        let rgb = placed.picture.rgb, colours = reference.colours
        return abs(rgb[index] - colours[base]) <= limits.channel
            && abs(rgb[index + 1] - colours[base + 1]) <= limits.channel
            && abs(rgb[index + 2] - colours[base + 2]) <= limits.channel
    }

    /// The reference pixel's colour is at a live pixel next to it, inside the region: captures can be
    /// a pixel off, or scaled a little differently
    private static func sameNearby(_ pixel: Int, _ placed: PlacedRegion, _ reference: DetectorReference,
                                   _ limits: PixelTolerance) -> Bool {
        let column = pixel % reference.width, row = pixel / reference.width
        for line in max(row - 1, 0)...min(row + 1, reference.height - 1) {
            for col in max(column - 1, 0)...min(column + 1, reference.width - 1)
            where col != column || line != row {
                if same(pixel, at: placed.index(col, line), placed, reference, limits) {
                    return true
                }
            }
        }
        return false
    }
}

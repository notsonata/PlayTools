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
//  Plain Swift on RGB byte grids, so it can be tested without a screen.
//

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
    }

    /// Share of stable pixels used for colour: the rest, the most different, are ignored
    private static let colourKeep = 0.7

    static func score(_ live: Data, against reference: DetectorReference, tolerance: Tolerance) -> Score? {
        let count = reference.width * reference.height
        guard live.count == count * 3 else { return nil }
        let rgb = floats(live)

        var edgeScore: Double?
        var outlineScore: Double?
        if reference.hasEdges {
            let gradient = gradient(rgb, reference.width, reference.height)
            var found: Float = 0
            var sideTotal: Float = 0
            for edge in reference.edges {
                if edgePresent(edge, in: gradient, reference) {
                    found += edge.weight
                }
                sideTotal += sideDifference(edge, rgb, reference) * edge.weight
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
                let base = pixel * 3
                let red = abs(rgb[base] - reference.colours[base])
                let green = abs(rgb[base + 1] - reference.colours[base + 1])
                let blue = abs(rgb[base + 2] - reference.colours[base + 2])
                differences.append((red + green + blue) / 765)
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

    /// The reference edge is in the live picture: strong enough and lined up the same way, at its
    /// pixel or one pixel either side across it (captures can be scaled a little differently).
    /// Either side may be brighter, since the world behind a see-through outline can be lighter or darker.
    private static func edgePresent(_ edge: ReferenceEdge,
                                    in gradient: (gradX: [Float], gradY: [Float]),
                                    _ reference: DetectorReference) -> Bool {
        let width = reference.width, height = reference.height
        let column = edge.index % width, row = edge.index / width
        let stepX = Int(edge.dirX.rounded()), stepY = Int(edge.dirY.rounded())
        for offset in [0, 1, -1] {
            let col = column + stepX * offset, line = row + stepY * offset
            guard col >= 0, line >= 0, col < width, line < height else { continue }
            let index = line * width + col
            let gradX = gradient.gradX[index], gradY = gradient.gradY[index]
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
    private static func sideDifference(_ edge: ReferenceEdge,
                                       _ rgb: [Float], _ reference: DetectorReference) -> Float {
        let width = reference.width, height = reference.height
        let column = edge.index % width, row = edge.index / width
        let stepX = Int(edge.dirX.rounded()), stepY = Int(edge.dirY.rounded())
        var best: Float = 1
        for offset in [-1, 1] {
            let col = column + stepX * offset, line = row + stepY * offset
            guard col >= 0, line >= 0, col < width, line < height else { continue }
            let base = (line * width + col) * 3
            let red = abs(rgb[base] - reference.colours[base])
            let green = abs(rgb[base + 1] - reference.colours[base + 1])
            let blue = abs(rgb[base + 2] - reference.colours[base + 2])
            best = min(best, (red + green + blue) / 765)
        }
        return best
    }

    // MARK: - Image helpers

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

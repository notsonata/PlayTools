//
//  DetectorSearch.swift
//  PlayTools
//
//  Finds a screen detector's region in a window of another shape than its reference captures.
//  LayoutFit says where the UI should be; games don't all place their HUD the same way, so the
//  region is also looked for a little around that place: coarsely first, then pixel by pixel
//  around the best places. A place found that way only counts if it matches and is clearly
//  better than any other place, so a repeated icon or a busy background isn't mistaken for it.
//
//  Plain Swift on CGImages, so it can be tested without a screen.
//

// Adapted from Mulg (https://github.com/k-war-meltdown/Mulg), AGPL-3.0

import CoreGraphics
import Foundation

enum DetectorSearch {
    /// How far from the expected place to look, in window heights
    static let radius: CGFloat = 0.05
    /// How much smaller the best place's difference must be than any other place's
    static let margin = 0.06
    /// Coarse step in cells. The matcher accepts outlines one pixel off, so every third place is enough.
    static let coarseStep = 3
    /// Best coarse places looked at pixel by pixel
    static let peakCount = 4

    struct Found {
        /// Where the region was judged, in fractions of the picture
        let rect: CGRect
        let score: DetectorMatcher.Score
    }

    /// Scores the region where it was found before (`hint`) and where it's expected; if neither
    /// matches and `search` is on, looks around the expected place. Nil if nothing could be sampled.
    static func locate(_ reference: DetectorReference, tolerance: DetectorMatcher.Tolerance,
                       at place: (expected: CGRect, hint: CGRect?), search: Bool, in image: CGImage) -> Found? {
        let expected = place.expected
        var atExpected: Found?
        let places = place.hint.map { $0 == expected ? [expected] : [$0, expected] } ?? [expected]
        for rect in places {
            guard let data = sample(image, rect: rect, columns: reference.width, rows: reference.height),
                  let score = DetectorMatcher.score(data, against: reference, tolerance: tolerance) else { continue }
            if score.matches {
                return Found(rect: rect, score: score)
            }
            if rect == expected {
                atExpected = Found(rect: rect, score: score)
            }
        }
        guard search else { return atExpected }
        return searchAround(expected, reference, tolerance, in: image) ?? atExpected
    }

    // MARK: - Searching

    private struct Candidate {
        let column: Int
        let row: Int
        let likeness: Double
    }

    private struct Refined {
        let column: Int
        let row: Int
        let score: DetectorMatcher.Score
    }

    /// The search window around the expected region: its rectangle in pixels and the cells around
    /// the region on each side, in the region's own cell size
    private struct Window {
        let pixels: CGRect
        let columns: Int
        let rows: Int
        let cellWidth: CGFloat
        let cellHeight: CGFloat

        init?(around expected: CGRect, _ reference: DetectorReference, in image: CGImage) {
            let imageWidth = CGFloat(image.width), imageHeight = CGFloat(image.height)
            let region = CGRect(x: expected.minX * imageWidth, y: expected.minY * imageHeight,
                                width: expected.width * imageWidth, height: expected.height * imageHeight)
            cellWidth = region.width / CGFloat(reference.width)
            cellHeight = region.height / CGFloat(reference.height)
            guard cellWidth > 0.1, cellHeight > 0.1 else { return nil }
            let reach = DetectorSearch.radius * imageHeight
            func cells(_ room: CGFloat, _ cell: CGFloat) -> Int {
                Int((min(reach, max(room, 0)) / cell).rounded(.down))
            }
            let left = cells(region.minX, cellWidth), right = cells(imageWidth - region.maxX, cellWidth)
            let top = cells(region.minY, cellHeight), bottom = cells(imageHeight - region.maxY, cellHeight)
            columns = reference.width + left + right
            rows = reference.height + top + bottom
            pixels = CGRect(x: region.minX - CGFloat(left) * cellWidth, y: region.minY - CGFloat(top) * cellHeight,
                            width: CGFloat(columns) * cellWidth, height: CGFloat(rows) * cellHeight)
        }
    }

    /// Looks around the expected place, without first checking it (see `locate`)
    static func searchAround(_ expected: CGRect, _ reference: DetectorReference,
                             _ tolerance: DetectorMatcher.Tolerance, in image: CGImage) -> Found? {
        guard let window = Window(around: expected, reference, in: image),
              let data = sample(image, pixels: window.pixels, columns: window.columns, rows: window.rows),
              let picture = DetectorLive(data, width: window.columns, height: window.rows,
                                         edges: tolerance.pixels == nil) else { return nil }
        let peaks = coarsePeaks(picture, reference, tolerance)
        let refined = peaks.compactMap { refine($0, picture, reference, tolerance) }
            .sorted { $0.score.difference < $1.score.difference }
        guard let best = refined.first, best.score.matches else { return nil }
        // Two coarse places can refine to the same spot, or next to it: that's the match itself,
        // not a rival, so the runner-up is the best place clearly apart from it
        let apart = separation(reference)
        let runnerUp = refined.dropFirst().first {
            max(abs($0.column - best.column), abs($0.row - best.row)) > apart
        }?.score.difference ?? 1
        guard runnerUp - best.score.difference >= margin else { return nil }
        let imageWidth = CGFloat(image.width), imageHeight = CGFloat(image.height)
        let originX: CGFloat = window.pixels.minX + CGFloat(best.column) * window.cellWidth
        let originY: CGFloat = window.pixels.minY + CGFloat(best.row) * window.cellHeight
        let rect = CGRect(x: originX / imageWidth, y: originY / imageHeight,
                          width: expected.width, height: expected.height)
        return Found(rect: rect, score: best.score)
    }

    /// The best places on a coarse grid, each clearly apart from the others
    private static func coarsePeaks(_ picture: DetectorLive, _ reference: DetectorReference,
                                    _ tolerance: DetectorMatcher.Tolerance) -> [Candidate] {
        let lastColumn = picture.width - reference.width, lastRow = picture.height - reference.height
        var candidates: [Candidate] = []
        for row in steps(to: lastRow) {
            for column in steps(to: lastColumn) {
                if let likeness = DetectorMatcher.quickLikeness(picture, column: column, row: row,
                                                                against: reference, pixels: tolerance.pixels) {
                    candidates.append(Candidate(column: column, row: row, likeness: likeness))
                }
            }
        }
        let apart = separation(reference)
        var peaks: [Candidate] = []
        for candidate in candidates.sorted(by: { $0.likeness > $1.likeness }) {
            let separate = peaks.allSatisfy {
                max(abs($0.column - candidate.column), abs($0.row - candidate.row)) > apart
            }
            if separate {
                peaks.append(candidate)
                if peaks.count == peakCount { break }
            }
        }
        return peaks
    }

    /// Places this close (in cells) to a better one are the same place, a little off
    private static func separation(_ reference: DetectorReference) -> Int {
        max(2, Int(Double(min(reference.width, reference.height)) * 0.35))
    }

    private static func steps(to last: Int) -> [Int] {
        guard last > 0 else { return [0] }
        var values = Array(stride(from: 0, through: last, by: coarseStep))
        if values.last != last {
            values.append(last)
        }
        return values
    }

    /// The best place pixel by pixel around a coarse one
    private static func refine(_ peak: Candidate, _ picture: DetectorLive, _ reference: DetectorReference,
                               _ tolerance: DetectorMatcher.Tolerance) -> Refined? {
        var best: Refined?
        let reach = coarseStep - 1
        for row in (peak.row - reach)...(peak.row + reach) {
            for column in (peak.column - reach)...(peak.column + reach) {
                guard let score = DetectorMatcher.score(picture, column: column, row: row,
                                                        against: reference, tolerance: tolerance) else { continue }
                if best.map({ better(score, than: $0.score) }) ?? true {
                    best = Refined(column: column, row: row, score: score)
                }
            }
        }
        return best
    }

    /// Smaller difference wins. Comparing pixels, places a pixel off often tie, as pixels may match
    /// their neighbour: then the place where more match right where they are wins.
    private static func better(_ score: DetectorMatcher.Score, than other: DetectorMatcher.Score) -> Bool {
        if score.difference != other.difference {
            return score.difference < other.difference
        }
        return (score.exactPixels ?? 0) > (other.exactPixels ?? 0)
    }

    // MARK: - Sampling

    /// RGB colours of `rect` (fractions of the image) in a `columns` × `rows` grid
    static func sample(_ image: CGImage, rect: CGRect, columns: Int, rows: Int) -> Data? {
        let imageWidth = CGFloat(image.width), imageHeight = CGFloat(image.height)
        return sample(image, pixels: CGRect(x: rect.minX * imageWidth, y: rect.minY * imageHeight,
                                            width: rect.width * imageWidth, height: rect.height * imageHeight),
                      columns: columns, rows: rows)
    }

    /// RGB colours of `pixels` in a `columns` × `rows` grid. Unlike rounding the rectangle to whole
    /// pixels, each cell covers exactly its share, so places a fraction of a pixel apart line up.
    static func sample(_ image: CGImage, pixels: CGRect, columns: Int, rows: Int) -> Data? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let crop = pixels.insetBy(dx: -1, dy: -1).integral.intersection(bounds)
        guard pixels.width > 0, pixels.height > 0, !crop.isEmpty, columns > 0, rows > 0,
              let region = image.cropping(to: crop),
              let context = CGContext(data: nil, width: columns, height: rows, bitsPerComponent: 8,
                                      bytesPerRow: columns * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let scaleX = CGFloat(columns) / pixels.width, scaleY = CGFloat(rows) / pixels.height
        // The context counts up from the bottom; the image's rows count down from the top
        let drawX: CGFloat = (crop.minX - pixels.minX) * scaleX
        let drawY: CGFloat = CGFloat(rows) - (crop.maxY - pixels.minY) * scaleY
        context.draw(region, in: CGRect(x: drawX, y: drawY, width: crop.width * scaleX, height: crop.height * scaleY))
        guard let raw = context.data else { return nil }
        let rgba = raw.bindMemory(to: UInt8.self, capacity: columns * rows * 4)
        var rgb = Data(count: columns * rows * 3)
        rgb.withUnsafeMutableBytes { out in
            for index in 0..<(columns * rows) {
                out[index * 3] = rgba[index * 4]
                out[index * 3 + 1] = rgba[index * 4 + 1]
                out[index * 3 + 2] = rgba[index * 4 + 2]
            }
        }
        return rgb
    }
}

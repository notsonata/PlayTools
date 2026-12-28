//
//  LayoutFit.swift
//  PlayTools
//
//  Keeps keymap elements and screen detectors on the game's HUD when the window's shape changes.
//
//  Positions are fractions of the window's width and height, so on their own they stretch with the
//  window. Games don't stretch their HUD: they keep buttons at a distance from an edge or the centre,
//  measured in window heights. So each position is attached to the left edge, centre or right edge,
//  and to the top, centre or bottom, and keeps its distance from them in heights; sizes follow the
//  height. A window narrower than the layout shrinks it all so it still fits the width.
//
//  Plain Swift, so it can be tested without a screen.
//

// Adapted from Mulg (https://github.com/k-war-meltdown/Mulg), AGPL-3.0

import CoreGraphics

struct LayoutFit {
    enum Horizontal: String, Codable, CaseIterable {
        case left, center, right

        var position: CGFloat {
            switch self {
            case .left: return 0
            case .center: return 0.5
            case .right: return 1
            }
        }
    }

    enum Vertical: String, Codable, CaseIterable {
        case top, center, bottom

        var position: CGFloat {
            switch self {
            case .top: return 0
            case .center: return 0.5
            case .bottom: return 1
            }
        }
    }

    /// Aspects closer than this (relative) are the same: positions are used as they are
    static let sameAspect = 0.005
    /// Within this many window heights of the middle, an element stays with the centre
    static let centreBand: CGFloat = 0.2

    /// Width / height of the window the layout was made in
    let reference: Double
    /// Width / height of the window now
    let viewport: Double

    /// Nil when there's nothing to do: no reference aspect, an unusable one, or the same aspect
    init?(from reference: Double?, to viewport: Double) {
        guard let reference = reference, reference.isFinite, viewport.isFinite, reference > 0, viewport > 0,
              abs(reference / viewport - 1) > LayoutFit.sameAspect else { return nil }
        self.reference = reference
        self.viewport = viewport
    }

    /// How much the layout shrinks: only when the window is narrower than the layout
    var scale: CGFloat { CGFloat(min(1, viewport / reference)) }
    /// A horizontal distance (fraction of the width) now, per fraction of the reference width
    private var horizontalFactor: CGFloat { CGFloat(reference / viewport) * scale }
    /// Sizes are fractions of the longer side
    private var sizeFactor: CGFloat { CGFloat(max(reference, 1) / max(viewport, 1)) * scale }

    // MARK: - Anchors

    /// The edge or centre a position stays with. `aspect` is the window's the position is in.
    static func horizontal(_ xCoord: CGFloat, aspect: Double) -> Horizontal {
        if abs(xCoord - 0.5) * CGFloat(aspect) < centreBand {
            return .center
        }
        return xCoord < 0.5 ? .left : .right
    }

    static func vertical(_ yCoord: CGFloat) -> Vertical {
        if yCoord < 0.35 {
            return .top
        }
        return yCoord > 0.65 ? .bottom : .center
    }

    // MARK: - Points

    func fittedX(_ xCoord: CGFloat, _ anchor: Horizontal) -> CGFloat {
        LayoutFit.unit(anchor.position + (xCoord - anchor.position) * horizontalFactor)
    }

    func fittedY(_ yCoord: CGFloat, _ anchor: Vertical) -> CGFloat {
        LayoutFit.unit(anchor.position + (yCoord - anchor.position) * scale)
    }

    func unfittedX(_ xCoord: CGFloat, _ anchor: Horizontal) -> CGFloat {
        LayoutFit.unit(unclampedX(xCoord, anchor))
    }

    func unfittedY(_ yCoord: CGFloat, _ anchor: Vertical) -> CGFloat {
        LayoutFit.unit(unclampedY(yCoord, anchor))
    }

    private func unclampedX(_ xCoord: CGFloat, _ anchor: Horizontal) -> CGFloat {
        anchor.position + (xCoord - anchor.position) / horizontalFactor
    }

    private func unclampedY(_ yCoord: CGFloat, _ anchor: Vertical) -> CGFloat {
        anchor.position + (yCoord - anchor.position) / scale
    }

    /// The anchor a placed position is stored with: the nearest one, unless going back through it lands
    /// outside the reference window and is cut off, which would move the element when it's loaded again.
    /// Then another anchor that fits, or, when the shapes are so different that none does, the one
    /// that cuts off least.
    private static func placement<Anchor: CaseIterable>(_ nearest: Anchor, stored: (Anchor) -> CGFloat) -> Anchor {
        func cutOff(_ anchor: Anchor) -> CGFloat {
            let value = stored(anchor)
            return max(0, -value, value - 1)
        }
        let fits: CGFloat = 1e-9
        if cutOff(nearest) <= fits {
            return nearest
        }
        return Anchor.allCases.min { cutOff($0) < cutOff($1) } ?? nearest
    }

    private static func unit(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), 1)
    }

    // MARK: - Keymap elements

    /// Where an element of the reference layout goes in the window now. The anchors used are kept
    /// on it, so moving it back with `unfitted` is exact.
    func fitted(_ transform: KeyModelTransform) -> KeyModelTransform {
        let horizontal = transform.horizontalAnchor ?? LayoutFit.horizontal(transform.xCoord, aspect: reference)
        let vertical = transform.verticalAnchor ?? LayoutFit.vertical(transform.yCoord)
        var fitted = transform
        fitted.xCoord = fittedX(transform.xCoord, horizontal)
        fitted.yCoord = fittedY(transform.yCoord, vertical)
        fitted.size = transform.size * sizeFactor
        fitted.horizontalAnchor = horizontal
        fitted.verticalAnchor = vertical
        return fitted
    }

    /// An element as it's shown now, back in the reference layout. An element without anchors
    /// (new, or moved in the editor) gets them from where it is now, and keeps them, so it comes
    /// back exactly where it was put. Anchors the reference layout would work out anyway are left out.
    func unfitted(_ transform: KeyModelTransform) -> KeyModelTransform {
        let horizontal = transform.horizontalAnchor ?? LayoutFit.placement(
            LayoutFit.horizontal(transform.xCoord, aspect: viewport)) { unclampedX(transform.xCoord, $0) }
        let vertical = transform.verticalAnchor ?? LayoutFit.placement(
            LayoutFit.vertical(transform.yCoord)) { unclampedY(transform.yCoord, $0) }
        var stored = transform
        stored.xCoord = unfittedX(transform.xCoord, horizontal)
        stored.yCoord = unfittedY(transform.yCoord, vertical)
        stored.size = transform.size / sizeFactor
        let inferredHorizontal = LayoutFit.horizontal(stored.xCoord, aspect: reference)
        stored.horizontalAnchor = inferredHorizontal == horizontal ? nil : horizontal
        stored.verticalAnchor = LayoutFit.vertical(stored.yCoord) == vertical ? nil : vertical
        return stored
    }

    // MARK: - Detector regions

    /// A region of the reference window (fractions of it) in the window now: its centre keeps its
    /// distance from an edge or the centre, and its size follows the height
    func fitted(_ rect: CGRect) -> CGRect {
        let horizontal = LayoutFit.horizontal(rect.midX, aspect: reference)
        let vertical = LayoutFit.vertical(rect.midY)
        let width: CGFloat = rect.width * horizontalFactor
        let height: CGFloat = rect.height * scale
        let centreX: CGFloat = fittedX(rect.midX, horizontal)
        let centreY: CGFloat = fittedY(rect.midY, vertical)
        return CGRect(x: centreX - width / 2, y: centreY - height / 2, width: width, height: height)
    }
}

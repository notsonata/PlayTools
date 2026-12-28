//
//  ScreenDetection.swift
//  PlayTools
//
//  Screen detectors: small parts of the game screen that only look a certain way in one situation,
//  like a combat skill bar or a cutscene's skip button. A few times a second the game window is
//  captured and each detector is checked. A detector can
//    - switch to a keymap while it's on screen (the keymap from before comes back after),
//    - show the pointer while it's on screen,
//    - be the condition of keymap elements, which only work (and only show a label) while it's on screen.
//

// swiftlint:disable file_length
import CoreGraphics
import Foundation

struct ScreenDetector: Codable, Equatable {
    enum Match: String, Codable, CaseIterable {
        case strict, normal, loose

        var tolerance: DetectorMatcher.Tolerance {
            switch self {
            case .strict: return .strict
            case .normal: return .normal
            case .loose: return .loose
            }
        }

        var pixelTolerance: DetectorMatcher.PixelTolerance {
            switch self {
            case .strict: return .strict
            case .normal: return .normal
            case .loose: return .loose
            }
        }

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Match(rawValue: raw) ?? .normal
        }
    }

    var id: String
    var name: String
    /// Region in the game window, as fractions of its width and height
    var originX: Double
    var originY: Double
    var width: Double
    var height: Double
    /// Size of the colour grids in `samples`
    var columns: Int
    var rows: Int
    /// RGB colours of the region in each reference capture, `columns` × `rows`
    var samples: [Data]
    var match: Match?
    /// Keymap to use while this is on screen
    var keymap: String?
    /// Show the pointer while this is on screen
    var showsPointer: Bool?
    /// Width / height of the captures `samples` came from. In captures of another shape the region is
    /// placed the way the game's HUD moves, and looked for around there (see LayoutFit, DetectorSearch).
    /// Missing: the region stretches with the window.
    var captureAspect: Double?
    /// How the region is compared: nil or "edges" by its outlines (see-through HUD over the game),
    /// "pixels" colour by colour (solid menus and dialogs that don't move)
    var method: String?

    static let pixelsMethod = "pixels"

    var rect: CGRect { CGRect(x: originX, y: originY, width: width, height: height) }
    /// Made while captures came out empty (a bug in an earlier build): it can't match anything real
    var hasEmptyCaptures: Bool { samples.allSatisfy { sample in sample.allSatisfy { $0 == 0 } } }
    var comparesPixels: Bool { method == ScreenDetector.pixelsMethod }
    var tolerance: DetectorMatcher.Tolerance {
        var tolerance = (match ?? .normal).tolerance
        if comparesPixels {
            tolerance.pixels = (match ?? .normal).pixelTolerance
        }
        return tolerance
    }
}

/// The screen-trigger format before detectors, kept to read older files
struct LegacyScreenTrigger: Codable {
    var id: String
    var keymap: String
    var originX: Double
    var originY: Double
    var width: Double
    var height: Double
    var columns: Int
    var rows: Int
    var sample: Data
}

enum DetectorSampler {
    /// Captures are scaled to this width, so live captures and snapshots are compared the same way
    static let captureWidth = 960
    private static let maxCells = 48

    /// Width / height of a capture
    static func aspect(of image: CGImage) -> Double {
        Double(image.width) / Double(max(image.height, 1))
    }

    static func normalized(_ image: CGImage) -> CGImage? {
        guard image.width > captureWidth else { return image }
        let height = max(Int(CGFloat(image.height) * CGFloat(captureWidth) / CGFloat(image.width)), 1)
        guard let context = bitmap(width: captureWidth, height: height) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: captureWidth, height: height))
        return context.makeImage()
    }

    /// Grid size for a region of a normalized image: about one cell per pixel, at most 48 a side
    static func grid(for rect: CGRect, in image: CGImage) -> (columns: Int, rows: Int) {
        let width = max(rect.width * CGFloat(image.width), 1)
        let height = max(rect.height * CGFloat(image.height), 1)
        let scale = min(1, CGFloat(maxCells) / max(width, height))
        return (max(Int((width * scale).rounded()), 3), max(Int((height * scale).rounded()), 3))
    }

    /// RGB colours of `rect` (fractions of the image) in a `columns` × `rows` grid
    static func sample(_ image: CGImage, rect: CGRect, columns: Int, rows: Int) -> Data? {
        let pixels = CGRect(x: rect.minX * CGFloat(image.width), y: rect.minY * CGFloat(image.height),
                            width: rect.width * CGFloat(image.width), height: rect.height * CGFloat(image.height))
            .integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !pixels.isEmpty, columns > 0, rows > 0,
              let region = image.cropping(to: pixels),
              let context = bitmap(width: columns, height: rows) else { return nil }
        context.interpolationQuality = .high
        context.draw(region, in: CGRect(x: 0, y: 0, width: columns, height: rows))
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

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}

/// Matching references are built once per detector and kept until its captures change
final class DetectorReferences {
    /// A reference and what it was built from, to notice when the detector is captured again
    private struct Cached {
        let columns: Int
        let rows: Int
        let rect: CGRect
        let samples: [Data]
        let reference: DetectorReference
    }
    private var cache: [String: Cached] = [:]
    private let lock = NSLock()

    /// Where a detector was found in captures of another shape (`size`), and when it was last looked for
    private struct Placement { let size: CGSize; var found: CGRect?; var searched: Date? }
    private var placements: [String: Placement] = [:]
    /// A detector that isn't where it's expected is looked for around there at most this often
    static let searchInterval: TimeInterval = 1.5

    /// A detector that didn't match where it's expected, and may be looked for around there
    private struct Waiting {
        let detector: ScreenDetector
        let reference: DetectorReference
        let expected: CGRect
        let searched: Date?
    }

    func reference(for detector: ScreenDetector) -> DetectorReference? {
        lock.lock()
        defer { lock.unlock() }
        // Captures are compared in full: Data's hash only covers the first 80 bytes, so a capture
        // replaced by one that starts the same, or any capture but the first, kept the old reference
        if let cached = cache[detector.id], cached.columns == detector.columns, cached.rows == detector.rows,
           cached.rect == detector.rect, cached.samples == detector.samples {
            return cached.reference
        }
        guard let reference = DetectorReference(samples: detector.samples, width: detector.columns,
                                                height: detector.rows) else { return nil }
        cache[detector.id] = Cached(columns: detector.columns, rows: detector.rows, rect: detector.rect,
                                    samples: detector.samples, reference: reference)
        // Where the old captures were found says nothing about the new ones
        placements[detector.id] = nil
        return reference
    }

    /// How each detector scores in a normalized capture. Every detector is checked where it's expected
    /// (or was last found); of those that aren't there, only the one that waited longest is looked for
    /// around there, so many detectors don't make a capture slow. `searchNow` looks for all of them
    /// without waiting for `searchInterval`.
    func scores(_ detectors: [ScreenDetector], in image: CGImage,
                searchNow: Bool = false) -> [String: DetectorMatcher.Score] {
        var scores: [String: DetectorMatcher.Score] = [:]
        var waiting: [Waiting] = []
        let size = CGSize(width: image.width, height: image.height)
        let now = Date()
        for detector in detectors {
            guard let reference = reference(for: detector) else { continue }
            guard let fit = LayoutFit(from: detector.captureAspect, to: DetectorSampler.aspect(of: image)) else {
                guard let live = DetectorSampler.sample(image, rect: detector.rect,
                                                        columns: detector.columns, rows: detector.rows),
                      let score = DetectorMatcher.score(live, against: reference,
                                                        tolerance: detector.tolerance) else { continue }
                scores[detector.id] = score
                continue
            }
            let expected = fit.fitted(detector.rect)
            let placement = self.placement(of: detector.id, size: size)
            let found = DetectorSearch.locate(reference, tolerance: detector.tolerance,
                                              at: (expected, placement.found), search: false, in: image)
            let due = placement.searched.map { now.timeIntervalSince($0) >= DetectorReferences.searchInterval }
            if let found = found, found.score.matches {
                remember(detector.id, size: size, found: found.rect, searched: placement.searched)
            } else if searchNow || due ?? true {
                waiting.append(Waiting(detector: detector, reference: reference, expected: expected,
                                       searched: placement.searched))
            }
            if let found = found {
                scores[detector.id] = DetectorReferences.score(found, expected: expected, in: image)
            }
        }
        // Never searched first, then the longest ago; a tie goes to the first in the list
        let longestWaiting = waiting.min { ($0.searched ?? .distantPast) < ($1.searched ?? .distantPast) }
        for item in searchNow ? waiting : longestWaiting.map({ [$0] }) ?? [] {
            let detector = item.detector
            let found = DetectorSearch.searchAround(item.expected, item.reference, detector.tolerance, in: image)
            remember(detector.id, size: size,
                     found: found?.rect ?? placement(of: detector.id, size: size).found, searched: now)
            if let found = found {
                scores[detector.id] = DetectorReferences.score(found, expected: item.expected, in: image)
            }
        }
        return scores
    }

    /// The score, with how far from where it's expected the region was judged, in capture pixels
    private static func score(_ found: DetectorSearch.Found, expected: CGRect,
                              in image: CGImage) -> DetectorMatcher.Score {
        var score = found.score
        if found.rect != expected {
            let moveX: CGFloat = (found.rect.minX - expected.minX) * CGFloat(image.width)
            let moveY: CGFloat = (found.rect.minY - expected.minY) * CGFloat(image.height)
            score.offset = CGVector(dx: moveX, dy: moveY)
        }
        return score
    }

    private func placement(of id: String, size: CGSize) -> Placement {
        lock.lock()
        defer { lock.unlock() }
        return placements[id].flatMap { $0.size == size ? $0 : nil } ?? Placement(size: size)
    }

    private func remember(_ id: String, size: CGSize, found: CGRect?, searched: Date?) {
        lock.lock()
        placements[id] = Placement(size: size, found: found, searched: searched)
        lock.unlock()
    }

    /// Where a detector's region is in a window or capture of this shape: where it was last found,
    /// or where it's expected
    func region(of detector: ScreenDetector, aspect: Double) -> CGRect {
        guard let fit = LayoutFit(from: detector.captureAspect, to: aspect) else { return detector.rect }
        lock.lock()
        let placement = placements[detector.id]
        lock.unlock()
        if let placement = placement, let found = placement.found,
           LayoutFit(from: Double(placement.size.width / placement.size.height), to: aspect) == nil {
            return found
        }
        return fit.fitted(detector.rect)
    }
}

final class ScreenDetection {
    static let shared = ScreenDetection()

    private static let interval: TimeInterval = 0.3
    private static let askedKey = "PlayTools.ScreenCaptureAsked"

    private let queue = DispatchQueue(label: "playtools.screendetection", qos: .utility)
    let references = DetectorReferences()
    private var timer: Timer?
    private var busy = false

    /// Detectors on screen now. Read from the touch queue, so guarded by a lock.
    private var detected: Set<String> = []
    private let detectedLock = NSLock()
    /// Raw result of the previous poll: a change only counts once two polls agree. Nil after a pause,
    /// when what was seen before it can't confirm what's seen after.
    private var previousRaw: Set<String>?
    /// How each detector checked scored in the latest poll, to show how close it is to matching.
    /// Main thread only.
    private(set) var lastScores: [String: DetectorMatcher.Score] = [:]

    /// Keymap to go back to when no detector wants a keymap any more
    private var baseKeymap: String?
    /// Keymap that a detector switched to
    private var activeKeymap: String?
    /// Detector whose keymap `activeKeymap` is. Main thread only.
    private(set) var keymapDetector: String?
    /// What's on screen changed during a hold layer: the keymap is chosen once the hold ends
    private var keymapPending = false
    /// The pointer was shown by a detector
    private var pointerShown = false

    func forgetScore(id: String) {
        lastScores[id] = nil
    }

    func isDetected(_ id: String) -> Bool {
        detectedLock.lock()
        defer { detectedLock.unlock() }
        return detected.contains(id)
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: ScreenDetection.interval, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Ask right after launch, never in the middle of playing
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            self.askForPermissionAtLaunch()
        }
    }

    /// Asks the first time the game runs with keymapping, and again on later launches only if
    /// this game has detectors that can't work without it
    private func askForPermissionAtLaunch() {
        guard let plugin = AKInterface.shared, !plugin.screenCaptureAllowed else { return }
        let askedBefore = UserDefaults.standard.bool(forKey: ScreenDetection.askedKey)
        guard !askedBefore || !KeymapBindings.shared.detectors.isEmpty else { return }
        UserDefaults.standard.set(true, forKey: ScreenDetection.askedKey)
        // PlayCover's setup screen explains it when PlayCover takes the request: no hint on top
        AKInterface.requestScreenCaptureAccess { handled in
            guard !handled else { return }
            Toast.showHint(title: ScreenDetection.permissionTitle, text: [ScreenDetection.permissionText])
        }
    }

    /// Detectors that do something now: switch keymaps, show the pointer, or enable an element
    private func usefulDetectors() -> [ScreenDetector] {
        // Trying detectors out: check them all
        if KeymapBindings.shared.showDetectionStatus {
            return KeymapBindings.shared.detectors
        }
        let used = keymap.currentKeymap.conditionIDs
        return KeymapBindings.shared.detectors.filter { detector in
            (detector.keymap.map { keymap.hasKeymap(named: $0) } ?? false)
                || (detector.showsPointer ?? false)
                || used.contains(detector.id)
        }
    }

    private func poll() {
        guard !busy else { return }
        guard KeymapBindings.shared.detectionEnabled,
              !editor.editorMode, !(mode == .off), !(mode == .textInput), !(mode == .editor),
              let plugin = AKInterface.shared else {
            previousRaw = nil
            return
        }
        let detectors = usefulDetectors()
        guard !detectors.isEmpty else {
            update(raw: [], polled: [], scores: [:])
            return
        }
        // Without permission there's nothing to do. The request happens at launch, not here.
        guard plugin.screenCaptureAllowed else { return }

        busy = true
        plugin.captureWindow(maxWidth: DetectorSampler.captureWidth) { image in
            self.queue.async {
                let scores = image.flatMap(DetectorSampler.normalized).map {
                    self.references.scores(detectors, in: $0)
                }
                DispatchQueue.main.async {
                    self.busy = false
                    if let scores = scores {
                        let raw = Set(scores.filter { $0.value.matches }.keys)
                        self.update(raw: raw, polled: Set(detectors.map(\.id)), scores: scores)
                    }
                }
            }
        }
    }

    /// `polled`: the detectors this poll checked. `raw`: those of them that matched.
    private func update(raw: Set<String>, polled: Set<String>, scores: [String: DetectorMatcher.Score]) {
        lastScores = scores
        detectedLock.lock()
        let before = detected
        // Detectors no longer checked (their keymap isn't shown now) aren't known to be on screen
        var now = before.intersection(polled)
        // A detector appears or disappears only when two polls in a row agree, so a flicker
        // (an explosion, a passing character) doesn't switch anything
        if let previous = previousRaw {
            for id in polled where raw.contains(id) == previous.contains(id) {
                if raw.contains(id) {
                    now.insert(id)
                } else {
                    now.remove(id)
                }
            }
        }
        detected = now
        detectedLock.unlock()
        previousRaw = raw

        // Only the scores changed: redraw the status line, now that `detected` is current. A change
        // in what's on screen redraws everything below instead.
        let holdEnded = keymapPending && !KeymapBindings.shared.isHolding
        guard now != before || holdEnded else {
            InGameLabels.shared.refreshStatusIfChanged()
            return
        }
        applyKeymap(detected: now)
        applyPointer(detected: now)
        InGameLabels.shared.refresh()
    }

    private func applyKeymap(detected: Set<String>) {
        guard !KeymapBindings.shared.isHolding else {
            keymapPending = true
            return
        }
        keymapPending = false
        let current = keymap.currentKeymapName
        // Switched by hand since: that choice wins
        if let active = activeKeymap, active != current {
            activeKeymap = nil
            baseKeymap = nil
            keymapDetector = nil
        }
        let candidates = KeymapBindings.shared.detectors
            .filter { detected.contains($0.id) && ($0.keymap.map { keymap.hasKeymap(named: $0) } ?? false) }
        // The detector whose keymap is shown keeps it while it's on screen; otherwise the first in the
        // list wins. Not the best score: scores wobble from capture to capture, and Shapes and Pixels
        // scores aren't on the same scale, so detectors on screen together would take turns.
        let winner = candidates.first { $0.id == keymapDetector } ?? candidates.first

        if let winner = winner, let target = winner.keymap {
            guard target != current else {
                // Another detector of the same keymap took over
                keymapDetector = activeKeymap == target ? winner.id : keymapDetector
                return
            }
            if activeKeymap == nil {
                baseKeymap = current
            }
            activeKeymap = target
            keymapDetector = winner.id
            KeymapBindings.shared.switchKeymap(to: target, announce: true)
        } else if activeKeymap != nil, let base = baseKeymap {
            activeKeymap = nil
            baseKeymap = nil
            keymapDetector = nil
            KeymapBindings.shared.switchKeymap(to: base, announce: true)
        }
    }

    private func applyPointer(detected: Set<String>) {
        let wantsPointer = KeymapBindings.shared.detectors.contains {
            ($0.showsPointer ?? false) && detected.contains($0.id)
        }
        if wantsPointer, !pointerShown {
            pointerShown = true
            if mode == .cameraRotate {
                mode.set(.arbitraryClick)
            }
        } else if !wantsPointer, pointerShown {
            pointerShown = false
            // Hide it again only if nothing else changed the mode meanwhile
            if mode == .arbitraryClick && ActionDispatcher.cursorHideNecessary {
                mode.set(.cameraRotate)
            }
        }
    }

    static let permissionTitle = NSLocalizedString(
        "autoSwitch.permission.title", tableName: "Playtools",
        value: "Screen Recording needed", comment: "")
    static let permissionText = NSLocalizedString(
        "autoSwitch.permission.text", tableName: "Playtools",
        value: "Screen detection and snapshots look at the game screen. In System Settings › Privacy & Security › "
            + "Screen & System Audio Recording, allow PlayCover, then reopen PlayCover and the game.", comment: "")
}

extension KeymappingData {
    /// Detectors that elements of this keymap depend on
    var conditionIDs: Set<String> {
        var ids = Set<String>()
        buttonModels.forEach { if let id = $0.activeWhen { ids.insert(id) } }
        draggableButtonModels.forEach { if let id = $0.activeWhen { ids.insert(id) } }
        joystickModel.forEach { if let id = $0.activeWhen { ids.insert(id) } }
        mouseAreaModel.forEach { if let id = $0.activeWhen { ids.insert(id) } }
        labelModels?.forEach { if let id = $0.activeWhen { ids.insert(id) } }
        return ids
    }
}

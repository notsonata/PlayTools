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

    var rect: CGRect { CGRect(x: originX, y: originY, width: width, height: height) }
    /// Made while captures came out empty (a bug in an earlier build): it can't match anything real
    var hasEmptyCaptures: Bool { samples.allSatisfy { sample in sample.allSatisfy { $0 == 0 } } }
    var tolerance: DetectorMatcher.Tolerance { (match ?? .normal).tolerance }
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
    private var cache: [String: (key: String, reference: DetectorReference)] = [:]
    private let lock = NSLock()

    func reference(for detector: ScreenDetector) -> DetectorReference? {
        let firstHash = detector.samples.first?.hashValue ?? 0
        let key = "\(detector.columns)x\(detector.rows):\(detector.samples.count):\(firstHash)"
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[detector.id], cached.key == key {
            return cached.reference
        }
        guard let reference = DetectorReference(samples: detector.samples, width: detector.columns,
                                                height: detector.rows) else { return nil }
        cache[detector.id] = (key, reference)
        return reference
    }

    /// How each detector scores in a normalized capture
    func scores(_ detectors: [ScreenDetector], in image: CGImage) -> [String: DetectorMatcher.Score] {
        var scores: [String: DetectorMatcher.Score] = [:]
        for detector in detectors {
            guard let reference = reference(for: detector),
                  let live = DetectorSampler.sample(image, rect: detector.rect,
                                                    columns: detector.columns, rows: detector.rows),
                  let score = DetectorMatcher.score(live, against: reference,
                                                    tolerance: detector.tolerance) else { continue }
            scores[detector.id] = score
        }
        return scores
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
    /// Raw result of the previous poll: a change only counts once two polls agree
    private var previousRaw: Set<String> = []

    /// Keymap to go back to when no detector wants a keymap any more
    private var baseKeymap: String?
    /// Keymap that a detector switched to
    private var activeKeymap: String?
    /// The pointer was shown by a detector
    private var pointerShown = false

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
        plugin.requestScreenCaptureAccess()
        Toast.showHint(title: ScreenDetection.permissionTitle, text: [ScreenDetection.permissionText])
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
        guard !busy, KeymapBindings.shared.detectionEnabled,
              !editor.editorMode, !(mode == .off), !(mode == .textInput), !(mode == .editor),
              let plugin = AKInterface.shared else { return }
        let detectors = usefulDetectors()
        guard !detectors.isEmpty else {
            update(raw: [], scores: [:])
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
                        self.update(raw: raw, scores: scores)
                    }
                }
            }
        }
    }

    private func update(raw: Set<String>, scores: [String: DetectorMatcher.Score]) {
        // A detector appears or disappears only when two polls in a row agree, so a flicker
        // (an explosion, a passing character) doesn't switch anything
        detectedLock.lock()
        let before = detected
        var now = before
        for id in raw.union(before).union(previousRaw) where raw.contains(id) == previousRaw.contains(id) {
            if raw.contains(id) {
                now.insert(id)
            } else {
                now.remove(id)
            }
        }
        detected = now
        detectedLock.unlock()
        previousRaw = raw

        guard now != before else { return }
        applyKeymap(detected: now, scores: scores)
        applyPointer(detected: now)
        InGameLabels.shared.refresh()
    }

    private func applyKeymap(detected: Set<String>, scores: [String: DetectorMatcher.Score]) {
        guard !KeymapBindings.shared.isHolding else { return }
        let current = keymap.currentKeymapName
        // Switched by hand since: that choice wins
        if let active = activeKeymap, active != current {
            activeKeymap = nil
            baseKeymap = nil
        }
        let wanted = KeymapBindings.shared.detectors
            .filter { detected.contains($0.id) && ($0.keymap.map { keymap.hasKeymap(named: $0) } ?? false) }
            .min { (scores[$0.id]?.difference ?? 1) < (scores[$1.id]?.difference ?? 1) }?
            .keymap

        if let target = wanted {
            guard target != current else { return }
            if activeKeymap == nil {
                baseKeymap = current
            }
            activeKeymap = target
            KeymapBindings.shared.switchKeymap(to: target, announce: true)
        } else if activeKeymap != nil, let base = baseKeymap {
            activeKeymap = nil
            baseKeymap = nil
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

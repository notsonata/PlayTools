//
//  ScreenTriggers.swift
//  PlayTools
//
//  Automatic keymap switching. A screen trigger is a small patch of the game screen that only
//  looks a certain way in one situation, for example a combat skill bar. A few times a second the
//  game window is captured, and when a trigger's patch looks like it did when it was made, its
//  keymap is used. When nothing matches any more, the keymap from before comes back.
//

import CoreGraphics
import Foundation

struct ScreenTrigger: Codable, Equatable {
    enum Match: String, Codable, CaseIterable {
        case strict, normal, loose

        /// Largest average colour difference (0 to 1) that still counts as a match
        var tolerance: Double {
            switch self {
            case .strict: return 0.06
            case .normal: return 0.11
            case .loose: return 0.18
            }
        }

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Match(rawValue: raw) ?? .normal
        }
    }

    var id: String
    /// Keymap to use while this trigger matches
    var keymap: String
    /// Region in the game window, as fractions of its width and height
    var originX: Double
    var originY: Double
    var width: Double
    var height: Double
    /// Size of the colour grid in `sample`
    var columns: Int
    var rows: Int
    /// RGB colours of the region when the trigger was made, `columns` × `rows`
    var sample: Data
    var match: Match?

    var rect: CGRect { CGRect(x: originX, y: originY, width: width, height: height) }
    var tolerance: Double { (match ?? .normal).tolerance }
}

enum TriggerSampler {
    /// Captures are scaled to this width, so live captures and snapshots are compared the same way
    static let captureWidth = 480
    private static let maxCells = 16

    static func normalized(_ image: CGImage) -> CGImage? {
        guard image.width > captureWidth else { return image }
        let height = max(Int(CGFloat(image.height) * CGFloat(captureWidth) / CGFloat(image.width)), 1)
        guard let context = bitmap(width: captureWidth, height: height) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: captureWidth, height: height))
        return context.makeImage()
    }

    /// Grid size for a region of a normalized image: about one cell per pixel, at most 16 a side
    static func grid(for rect: CGRect, in image: CGImage) -> (columns: Int, rows: Int) {
        let width = max(rect.width * CGFloat(image.width), 1)
        let height = max(rect.height * CGFloat(image.height), 1)
        let scale = min(1, CGFloat(maxCells) / max(width, height))
        return (max(Int((width * scale).rounded()), 1), max(Int((height * scale).rounded()), 1))
    }

    /// Average RGB colours of `rect` (fractions of the image) in a `columns` × `rows` grid
    static func sample(_ image: CGImage, rect: CGRect, columns: Int, rows: Int) -> Data? {
        let pixels = CGRect(x: rect.minX * CGFloat(image.width), y: rect.minY * CGFloat(image.height),
                            width: rect.width * CGFloat(image.width), height: rect.height * CGFloat(image.height))
            .integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !pixels.isEmpty, columns > 0, rows > 0,
              let region = image.cropping(to: pixels),
              let context = bitmap(width: columns, height: rows) else { return nil }
        context.interpolationQuality = .medium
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

    /// Average colour difference from 0 (same) to 1, or nil if the samples can't be compared
    static func difference(_ first: Data, _ second: Data) -> Double? {
        guard first.count == second.count, !first.isEmpty else { return nil }
        var total = 0
        first.withUnsafeBytes { lhs in
            second.withUnsafeBytes { rhs in
                for index in 0..<first.count {
                    total += abs(Int(lhs[index]) - Int(rhs[index]))
                }
            }
        }
        return Double(total) / Double(first.count * 255)
    }

    /// How different a trigger's region looks in a normalized capture now
    static func difference(of trigger: ScreenTrigger, in image: CGImage) -> Double? {
        guard let now = sample(image, rect: trigger.rect, columns: trigger.columns, rows: trigger.rows) else {
            return nil
        }
        return difference(trigger.sample, now)
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}

final class AutoSwitcher {
    static let shared = AutoSwitcher()

    private static let interval: TimeInterval = 0.3
    /// Polls in a row that must agree before switching, so a flicker doesn't switch
    private static let confirmations = 2

    private let queue = DispatchQueue(label: "playtools.autoswitch", qos: .utility)
    private var timer: Timer?
    private var busy = false
    private static let askedKey = "PlayTools.ScreenCaptureAsked"

    private var candidate: String?
    private var candidateCount = 0
    /// Keymap to go back to when nothing matches any more
    private var base: String?
    /// Keymap that auto switching moved to
    private var active: String?

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: AutoSwitcher.interval, repeats: true) { [weak self] _ in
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
    /// this game has screen triggers that can't work without it
    private func askForPermissionAtLaunch() {
        guard let plugin = AKInterface.shared, !plugin.screenCaptureAllowed else { return }
        let askedBefore = UserDefaults.standard.bool(forKey: AutoSwitcher.askedKey)
        guard !askedBefore || !KeymapBindings.shared.allTriggers.isEmpty else { return }
        UserDefaults.standard.set(true, forKey: AutoSwitcher.askedKey)
        plugin.requestScreenCaptureAccess()
        Toast.showHint(title: AutoSwitcher.permissionTitle, text: [AutoSwitcher.permissionText])
    }

    private func poll() {
        guard !busy, KeymapBindings.shared.autoSwitchEnabled,
              !editor.editorMode, !KeymapBindings.shared.isHolding,
              !(mode == .off), !(mode == .textInput), !(mode == .editor),
              let plugin = AKInterface.shared else { return }
        let triggers = KeymapBindings.shared.allTriggers.filter { keymap.hasKeymap(named: $0.keymap) }
        guard !triggers.isEmpty else { return }

        // Without permission there's nothing to do. The request happens at launch, not here.
        guard plugin.screenCaptureAllowed else { return }

        busy = true
        plugin.captureWindow(maxWidth: TriggerSampler.captureWidth) { image in
            self.queue.async {
                let match = image.flatMap { AutoSwitcher.bestMatch(triggers, in: $0) }
                DispatchQueue.main.async {
                    self.busy = false
                    if image != nil {
                        self.apply(match)
                    }
                }
            }
        }
    }

    private static func bestMatch(_ triggers: [ScreenTrigger], in image: CGImage) -> String? {
        guard let image = TriggerSampler.normalized(image) else { return nil }
        var best: (keymap: String, difference: Double)?
        for trigger in triggers {
            guard let difference = TriggerSampler.difference(of: trigger, in: image),
                  difference <= trigger.tolerance else { continue }
            if best == nil || difference < best!.difference {
                best = (trigger.keymap, difference)
            }
        }
        return best?.keymap
    }

    private func apply(_ match: String?) {
        if match == candidate {
            candidateCount += 1
        } else {
            candidate = match
            candidateCount = 1
        }
        guard candidateCount >= AutoSwitcher.confirmations else { return }

        let current = keymap.currentKeymapName
        // Switched by hand since: that choice wins
        if let active = active, active != current {
            self.active = nil
            base = nil
        }

        if let target = match {
            guard target != current else { return }
            if active == nil {
                base = current
            }
            active = target
            KeymapBindings.shared.switchKeymap(to: target, announce: true)
        } else if active != nil, let base = base {
            active = nil
            self.base = nil
            KeymapBindings.shared.switchKeymap(to: base, announce: true)
        }
    }

    static let permissionTitle = NSLocalizedString(
        "autoSwitch.permission.title", tableName: "Playtools",
        value: "Screen Recording needed", comment: "")
    static let permissionText = NSLocalizedString(
        "autoSwitch.permission.text", tableName: "Playtools",
        value: "Auto switching and snapshots look at the game screen. In System Settings › Privacy & Security › "
            + "Screen & System Audio Recording, allow PlayCover, then reopen PlayCover and the game.", comment: "")
}

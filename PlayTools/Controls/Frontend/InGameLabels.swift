//
//  InGameLabels.swift
//  PlayTools
//
//  Key names on the game screen while playing, for elements marked "Show label while playing".
//  They sit in a view on top of the game's window that ignores input, so touches and clicks
//  reach the game as before.
//

import UIKit

final class InGameLabels {
    static let shared = InGameLabels()
    private static let enabledKey = "PlayTools.InGameLabels"

    /// Master switch for all labels while playing. On unless turned off in the editor.
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            shared.refresh()
        }
    }

    private struct Item {
        let text: String
        let center: CGPoint
        /// Element diameter, to put the text under it
        let size: CGFloat
        /// Text centred on the point (joystick directions, text labels) instead of under a dot
        let centred: Bool
        /// Bigger text, for text labels
        var fontSize: CGFloat = 11
    }

    /// Font size of a text label: follows its size, within reason
    static func textLabelFontSize(_ size: CGFloat) -> CGFloat {
        min(max(size.absoluteSize * 0.35, 10), 48)
    }

    private var overlay: UIView?
    private var retries = 0
    /// The detection status on screen, to redraw only when it changes
    private var shownStatus: String?

    func hide() {
        overlay?.removeFromSuperview()
        shownStatus = nil
    }

    /// After a detection poll: redraws if the detection status shown would read differently
    func refreshStatusIfChanged() {
        guard KeymapBindings.shared.showDetectionStatus || shownStatus != nil,
              InGameLabels.detectionStatus() != shownStatus else { return }
        refresh()
    }

    /// Shows the current keymap's labels, or hides them in the editor or when there are none
    func refresh() {
        guard PlaySettings.shared.keymapping, InGameLabels.enabled, !editor.editorMode else {
            hide()
            return
        }
        let items = InGameLabels.items(in: keymap.currentKeymap)
        let status = InGameLabels.detectionStatus()
        guard !items.isEmpty || status != nil else {
            hide()
            return
        }
        // Right after the editor closes the game's window may not be key yet: try again shortly
        guard let window = screen.keyWindow else {
            if retries < 10 {
                retries += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.refresh() }
            }
            return
        }
        retries = 0

        let overlay = self.overlay ?? UIView()
        overlay.isUserInteractionEnabled = false
        overlay.backgroundColor = .clear
        overlay.frame = window.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.subviews.forEach { $0.removeFromSuperview() }
        for item in items {
            InGameLabels.addViews(for: item, to: overlay)
        }
        if let status = status {
            InGameLabels.addStatus(status, to: overlay)
        }
        shownStatus = status
        if overlay.superview !== window {
            overlay.removeFromSuperview()
            window.addSubview(overlay)
        }
        window.bringSubviewToFront(overlay)
        self.overlay = overlay
    }

    private static func items(in data: KeymappingData) -> [Item] {
        var items: [Item] = []
        // Shown while playing, and its detector (if it has one) is on screen
        func shown(_ display: ElementDisplay?, _ condition: String?) -> Bool {
            guard display?.inGame ?? false else { return false }
            // A detector deleted since counts as always
            guard let id = condition, KeymapBindings.shared.detector(id: id) != nil else { return true }
            return ScreenDetection.shared.isDetected(id)
        }
        func point(_ transform: KeyModelTransform) -> CGPoint {
            CGPoint(x: transform.xCoord.absoluteX, y: transform.yCoord.absoluteY)
        }

        for button in data.buttonModels where shown(button.display, button.activeWhen) {
            let extra = button.behavior?.label ?? ""
            items.append(Item(text: extra.isEmpty ? button.keyName : "\(button.keyName) \(extra)",
                              center: point(button.transform), size: button.transform.size.absoluteSize,
                              centred: false))
        }
        for button in data.draggableButtonModels where shown(button.display, button.activeWhen) {
            items.append(Item(text: KeyCodeNames.keyCodes[button.keyCode] ?? button.keyName,
                              center: point(button.transform), size: button.transform.size.absoluteSize,
                              centred: false))
        }
        for camera in data.mouseAreaModel where shown(camera.display, camera.activeWhen) {
            items.append(Item(text: camera.keyName, center: point(camera.transform),
                              size: camera.transform.size.absoluteSize, centred: false))
        }
        for label in data.labelModels ?? [] where shown(label.display, label.activeWhen) {
            items.append(Item(text: label.text, center: point(label.transform), size: 0, centred: true,
                              fontSize: textLabelFontSize(label.transform.size)))
        }
        for stick in data.joystickModel where shown(stick.display, stick.activeWhen) {
            let center = point(stick.transform)
            let size = stick.transform.size.absoluteSize
            if JoystickModel.isAnalog(stick) {
                items.append(Item(text: stick.keyName, center: center, size: size, centred: false))
                continue
            }
            // Where the editor draws the four direction keys
            let offset = size * 0.26
            let keys = [(stick.upKeyCode, CGPoint(x: 0, y: -offset)), (stick.downKeyCode, CGPoint(x: 0, y: offset)),
                        (stick.leftKeyCode, CGPoint(x: -offset, y: 0)), (stick.rightKeyCode, CGPoint(x: offset, y: 0))]
            for (code, shift) in keys {
                items.append(Item(text: KeyCodeNames.keyCodes[code] ?? "?",
                                  center: CGPoint(x: center.x + shift.x, y: center.y + shift.y),
                                  size: 0, centred: true))
            }
        }
        return items
    }

    /// "On screen: …" with how alike each detector looked in the latest check, when trying
    /// detectors out, or nil when that's off
    private static func detectionStatus() -> String? {
        guard KeymapBindings.shared.showDetectionStatus else { return nil }
        guard KeymapBindings.shared.detectionEnabled else { return "Screen detection is off" }
        let detectors = KeymapBindings.shared.detectors
        // The detector whose keymap is shown is marked with it
        let names = detectors.filter { ScreenDetection.shared.isDetected($0.id) }.map { detector -> String in
            guard detector.id == ScreenDetection.shared.keymapDetector, let name = detector.keymap else {
                return detector.name
            }
            return "\(detector.name) → \(name)"
        }
        let onScreen = names.isEmpty ? "On screen: nothing" : "On screen: " + names.joined(separator: ", ")
        let scores = ScreenDetection.shared.lastScores
        let details = detectors.map { detector -> String in
            guard let score = scores[detector.id] else { return "\(detector.name) –" }
            var detail = "\(detector.name) \(score.matches ? "✓" : "✗") \(score.percent)%"
            if let moved = score.movedBy {
                detail += " (moved \(moved.dx), \(moved.dy) px)"
            }
            return detail
        }
        return details.isEmpty ? onScreen : onScreen + "  ·  " + details.joined(separator: "  ")
    }

    private static func addStatus(_ text: String, to view: UIView) {
        let label = UILabel()
        label.text = "  \(text)  "
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .black
        label.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.9)
        label.layer.cornerRadius = 6
        label.layer.masksToBounds = true
        label.numberOfLines = 0
        let size = label.sizeThatFits(CGSize(width: view.bounds.width - 40, height: 200))
        label.frame = CGRect(x: (view.bounds.width - size.width) / 2, y: 8, width: size.width, height: size.height + 6)
        view.addSubview(label)
    }

    private static func addViews(for item: Item, to window: UIView) {
        let caption = UILabel()
        caption.text = " \(item.text) "
        caption.font = .systemFont(ofSize: item.fontSize, weight: .semibold)
        caption.textColor = .white
        caption.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        caption.layer.cornerRadius = 4
        caption.layer.masksToBounds = true
        caption.alpha = 0.9
        let size = caption.sizeThatFits(CGSize(width: 200, height: 40))
        let width = size.width + 4
        let height = size.height + 2

        if item.centred {
            caption.frame = CGRect(x: item.center.x - width / 2, y: item.center.y - height / 2,
                                   width: width, height: height)
        } else {
            let dotSize: CGFloat = 6
            let dot = UIView(frame: CGRect(x: item.center.x - dotSize / 2, y: item.center.y - dotSize / 2,
                                           width: dotSize, height: dotSize))
            dot.backgroundColor = UIColor.white.withAlphaComponent(0.8)
            dot.layer.cornerRadius = dotSize / 2
            dot.layer.borderColor = UIColor.black.withAlphaComponent(0.5).cgColor
            dot.layer.borderWidth = 1
            window.addSubview(dot)
            caption.frame = CGRect(x: item.center.x - width / 2, y: item.center.y + item.size / 2 + 2,
                                   width: width, height: height)
        }
        window.addSubview(caption)
    }
}

//
//  InGameLabels.swift
//  PlayTools
//
//  Key names on the game screen while playing, for elements marked "Show label while playing".
//  They sit in their own window, which never takes clicks and never becomes the key window,
//  so touches and clicks reach the game as before.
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
        /// Text centred on the point (joystick directions) instead of under a dot
        let centred: Bool
    }

    private var window: PassthroughWindow?

    func hide() {
        window?.isHidden = true
    }

    /// Shows the current keymap's labels, or hides them in the editor or when there are none
    func refresh() {
        guard PlaySettings.shared.keymapping, InGameLabels.enabled, !editor.editorMode else {
            hide()
            return
        }
        let items = InGameLabels.items(in: keymap.currentKeymap)
        guard !items.isEmpty, let scene = InGameLabels.scene() else {
            hide()
            return
        }
        let window = self.window ?? makeWindow(scene)
        window.subviews.forEach { $0.removeFromSuperview() }
        for item in items {
            InGameLabels.addViews(for: item, to: window)
        }
        window.isHidden = false
    }

    private func makeWindow(_ scene: UIWindowScene) -> PassthroughWindow {
        let window = PassthroughWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
        window.backgroundColor = .clear
        window.isUserInteractionEnabled = false
        self.window = window
        return window
    }

    private static func scene() -> UIWindowScene? {
        screen.windowScene ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    private static func items(in data: KeymappingData) -> [Item] {
        var items: [Item] = []
        func shown(_ display: ElementDisplay?) -> Bool { display?.inGame ?? false }
        func point(_ transform: KeyModelTransform) -> CGPoint {
            CGPoint(x: transform.xCoord.absoluteX, y: transform.yCoord.absoluteY)
        }

        for button in data.buttonModels where shown(button.display) {
            let extra = button.behavior?.label ?? ""
            items.append(Item(text: extra.isEmpty ? button.keyName : "\(button.keyName) \(extra)",
                              center: point(button.transform), size: button.transform.size.absoluteSize,
                              centred: false))
        }
        for button in data.draggableButtonModels where shown(button.display) {
            items.append(Item(text: KeyCodeNames.keyCodes[button.keyCode] ?? button.keyName,
                              center: point(button.transform), size: button.transform.size.absoluteSize,
                              centred: false))
        }
        for camera in data.mouseAreaModel where shown(camera.display) {
            items.append(Item(text: camera.keyName, center: point(camera.transform),
                              size: camera.transform.size.absoluteSize, centred: false))
        }
        for stick in data.joystickModel where shown(stick.display) {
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

    private static func addViews(for item: Item, to window: UIWindow) {
        let caption = UILabel()
        caption.text = " \(item.text) "
        caption.font = .systemFont(ofSize: 11, weight: .semibold)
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

/// A window that is only for showing things: it never becomes key and never takes a click
final class PassthroughWindow: UIWindow {
    override var canBecomeKey: Bool { false }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        nil
    }
}

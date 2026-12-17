//
//  Button.swift
//  PlayTools
//
//  Created by 许沂聪 on 2023/12/25.
//

import Foundation

class ButtonModel: ControlModel<Button> {

    override init(data: Button) {
        super.init(data: data)
        self.setKey(code: data.keyCode, name: data.keyName)
    }

    func save() -> Button {
        data
    }

    override func setKey(code: Int, name: String) {
        var buttonData = data
        buttonData.keyCode = code
        buttonData.keyName = name
        data = buttonData
        updateTitle()
    }

    func setBehavior(_ behavior: ButtonBehavior?) {
        data.behavior = behavior
        updateTitle()
    }

    /// Hold -> tap -> double tap -> toggle -> turbo -> swipe -> hold
    func cycleBehavior() {
        let kinds = ButtonBehavior.Kind.allCases
        let current = data.behavior?.kind ?? .hold
        let next = kinds[((kinds.firstIndex(of: current) ?? 0) + 1) % kinds.count]
        data.behavior = next == .hold ? nil : ButtonBehavior(kind: next, direction: data.behavior?.direction)
        updateTitle()
        Toast.showHint(title: behaviorName(next))
    }

    /// Turns a swipe 45° clockwise. Makes the button a swipe if it isn't one yet.
    func rotateSwipe() {
        var behavior = data.behavior ?? ButtonBehavior(kind: .swipe, direction: -1)
        if behavior.kind != .swipe {
            behavior = ButtonBehavior(kind: .swipe, direction: -1)
        }
        behavior.direction = (behavior.direction ?? 0) + 1
        behavior.direction = behavior.swipeDirection
        data.behavior = behavior
        updateTitle()
    }

    private func updateTitle() {
        let label = data.behavior?.label ?? ""
        button.setTitle(label.isEmpty ? data.keyName : "\(data.keyName) \(label)", for: UIControl.State.normal)
    }

    private func behaviorName(_ kind: ButtonBehavior.Kind) -> String {
        switch kind {
        case .hold: return "Hold: touches while the key is held"
        case .tap: return "Tap: one tap per press"
        case .doubleTap: return "Double tap: two taps per press"
        case .toggle: return "Toggle: press to touch, press again to let go"
        case .turbo: return "Turbo: taps repeatedly while held"
        case .swipe:
            let arrow = ButtonBehavior.arrows[data.behavior?.swipeDirection ?? 0]
            return "Swipe \(arrow): ⌘J turns it, ⌘↑/⌘↓ sets its length"
        }
    }
}

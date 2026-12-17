//
//  TextLabel.swift
//  PlayTools
//
//  A text label: words on screen, like "dodge" next to a game button. Pressing keys doesn't
//  change it, and it never touches the screen.
//

import Foundation

class TextLabelModel: ControlModel<TextLabel> {
    override init(data: TextLabel) {
        super.init(data: data)
        button.setTitle(data.text, for: .normal)
    }

    func save() -> TextLabel {
        data
    }

    func setText(_ text: String) {
        data.text = text
        button.setTitle(text, for: .normal)
    }

    // Always shown as text
    override var showsLabel: Bool { true }

    // Keys pressed while it's selected don't do anything
    override func setKey(code: Int, name: String) {}

    override func setSize(_ size: CGFloat) {
        super.setSize(size)
        button.applyStyle()
    }

    override func resize(down: Bool) {
        super.resize(down: down)
        button.applyStyle()
    }
}

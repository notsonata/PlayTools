//
//  EditorElement.swift
//  PlayTools
//
//  Created by 许沂聪 on 2023/12/26.
//

import Foundation
class Element: UIButton {
    /// Set right after the element is made; whether it's a child changes how it looks
    weak var model: ControlElement? {
        didSet { applyStyle() }
    }

    private let caption = UILabel()
    private let dot = UIView()
    private var isSelectedElement = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    func commonInit() {
        addTarget(editor.view, action: #selector(editor.view.pressed(sender:)), for: .touchUpInside)
        let recognizer = UIPanGestureRecognizer(target: editor.view, action: #selector(editor.view.dragged(_:)))
        addGestureRecognizer(recognizer)
        isUserInteractionEnabled = true
        clipsToBounds = true
        titleLabel?.minimumScaleFactor = 0.01
        titleLabel?.numberOfLines = 2
        titleLabel?.adjustsFontSizeToFitWidth = true
        titleLabel?.textAlignment = .center
        configuration?.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2)

        caption.font = .systemFont(ofSize: 11, weight: .semibold)
        caption.textColor = .white
        caption.textAlignment = .center
        caption.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        caption.layer.cornerRadius = 4
        caption.layer.masksToBounds = true
        caption.isUserInteractionEnabled = false
        dot.backgroundColor = UIColor.white.withAlphaComponent(0.85)
        dot.layer.borderColor = UIColor.black.withAlphaComponent(0.5).cgColor
        dot.layer.borderWidth = 1
        dot.isUserInteractionEnabled = false
        addSubview(dot)
        addSubview(caption)
        applyStyle()
        update()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    /// Joystick directions and drag keys sit inside their parent
    private var isChild: Bool { model is ChildButtonModel }
    /// A text label is only its text, centred
    private var isText: Bool { model is TextLabelModel }

    /// Shown as a small dot with the key name under it instead of a filled circle,
    /// so the game stays visible while editing. Set per element.
    private var labelMode: Bool { model?.showsLabel ?? false }

    func applyStyle() {
        let labels = labelMode
        backgroundColor = labels ? .clear : UIColor.gray.withAlphaComponent(0.8)
        setTitleColor(labels ? .clear : .white, for: .normal)
        caption.isHidden = !labels
        dot.isHidden = !labels || isChild || isText
        caption.font = .systemFont(ofSize: isText ? min(max(bounds.width * 0.35, 10), 48) : 11, weight: .semibold)
        clipsToBounds = !labels && !(self is JoystickElement)
        applyBorder()
        setNeedsLayout()
    }

    override func setTitle(_ title: String?, for state: UIControl.State) {
        super.setTitle(title, for: state)
        caption.text = title.map { " \($0) " }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard labelMode else { return }
        bringSubviewToFront(caption)
        let size = caption.sizeThatFits(CGSize(width: 200, height: 40))
        let width = size.width + 4
        let height = size.height + 2
        if isChild || isText {
            // Inside a joystick or drag button, the label sits where the key is
            caption.frame = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                                   width: width, height: height)
        } else {
            caption.frame = CGRect(x: bounds.midX - width / 2, y: bounds.maxY + 2, width: width, height: height)
        }
        let dotSize: CGFloat = 8
        dot.frame = CGRect(x: bounds.midX - dotSize / 2, y: bounds.midY - dotSize / 2,
                           width: dotSize, height: dotSize)
        dot.layer.cornerRadius = dotSize / 2
    }

    // The label hangs below the element: clicking it selects the element too
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if labelMode, !caption.isHidden, caption.frame.contains(point) {
            return true
        }
        return super.point(inside: point, with: event)
    }

    func update() {
        layer.cornerRadius = 0.5 * bounds.size.width
    }

    func setCenterXY(newX: CGFloat, newY: CGFloat) {
        self.center = CGPoint(x: newX, y: newY)
    }

    func setSize(newSize: CGFloat) {
        let center = self.center
        setWidth(width: newSize)
        setHeight(height: newSize)
        self.center = center
        update()
    }

    func focus(_ focus: Bool) {
        isSelectedElement = focus
        applyBorder()
        setNeedsDisplay()
    }

    private func applyBorder() {
        if isSelectedElement {
            layer.borderWidth = 3
            layer.borderColor = UIColor.systemPink.cgColor
        } else if labelMode && !isChild {
            // A faint outline shows where the touch area is without covering the game
            layer.borderWidth = 1
            layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
        } else {
            layer.borderWidth = 0
        }
    }
}

extension UIView {
    func setX(xCoord: CGFloat) {
        self.center = CGPoint(x: xCoord, y: self.center.y)
    }

    func setY(yCoord: CGFloat) {
        self.center = CGPoint(x: self.center.x, y: yCoord)
    }

    func setWidth(width: CGFloat) {
        var frame: CGRect = self.frame
        frame.size.width = width
        self.frame = frame
    }

    func setHeight(height: CGFloat) {
        var frame: CGRect = self.frame
        frame.size.height = height
        self.frame = frame
    }
}

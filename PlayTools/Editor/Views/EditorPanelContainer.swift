//
//  EditorPanelContainer.swift
//  PlayTools
//
//  Holds the floating editor panel. Dragging its header moves it; it stays on screen.
//

import UIKit

final class EditorPanelContainer: UIView {
    /// Called with the new origin when a drag ends
    var onMoved: ((CGPoint) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        layer.cornerRadius = 12
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.35
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 4)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag(_:))))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // Only the header drags the panel, so sliders and lists inside it still work
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer.view === self, gestureRecognizer is UIPanGestureRecognizer {
            return gestureRecognizer.location(in: self).y <= EditorFloatingPanel.headerHeight
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    @objc private func drag(_ recognizer: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        let translation = recognizer.translation(in: parent)
        center = CGPoint(x: center.x + translation.x, y: center.y + translation.y)
        recognizer.setTranslation(.zero, in: parent)
        clampToSuperview()
        if recognizer.state == .ended || recognizer.state == .cancelled {
            onMoved?(frame.origin)
        }
    }

    /// Keeps at least the header on screen
    func clampToSuperview() {
        guard let bounds = superview?.bounds else { return }
        var origin = frame.origin
        origin.x = min(max(origin.x, 0), max(bounds.width - frame.width, 0))
        origin.y = min(max(origin.y, 0), max(bounds.height - EditorFloatingPanel.headerHeight, 0))
        frame.origin = origin
    }
}

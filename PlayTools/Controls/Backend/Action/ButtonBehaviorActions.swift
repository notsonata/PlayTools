//
//  ButtonBehaviorActions.swift
//  PlayTools
//
//  Button mappings that do more than touch while held: taps, toggles, turbo and swipes.
//  All touches run on the touch queue, like the other actions.
//

import Foundation
import UIKit

extension ButtonAction {
    /// The action for a button mapping, chosen by its behavior
    static func make(data: Button) -> ButtonAction {
        switch data.behavior?.kind ?? .hold {
        case .hold: return ButtonAction(data: data)
        case .tap: return TapButtonAction(button: data, taps: 1)
        case .doubleTap: return TapButtonAction(button: data, taps: 2)
        case .toggle: return ToggleButtonAction(button: data)
        case .turbo: return TurboButtonAction(button: data)
        case .swipe: return SwipeButtonAction(button: data)
        }
    }

    static func point(of data: Button) -> CGPoint {
        CGPoint(x: data.transform.xCoord.absoluteX, y: data.transform.yCoord.absoluteY)
    }
}

/// One or more quick taps per press, however long the key is held
final class TapButtonAction: ButtonAction {
    private static let touchDuration = 0.04
    private static let gap = 0.08
    private let taps: Int

    init(button: Button, taps: Int) {
        self.taps = taps
        super.init(keyCode: button.keyCode, keyName: button.keyName, point: ButtonAction.point(of: button))
    }

    override func update(pressed: Bool) {
        guard pressed, id == nil else { return }
        tap(remaining: taps)
    }

    private func tap(remaining: Int) {
        guard remaining > 0 else { return }
        Toucher.touchcam(point: point, phase: .began, tid: &id, actionName: "TapButton", keyName: keyName)
        PlayInput.touchQueue.asyncAfter(deadline: .now() + TapButtonAction.touchDuration) { [weak self] in
            guard let self = self else { return }
            Toucher.touchcam(point: self.point, phase: .ended, tid: &self.id,
                             actionName: "TapButton", keyName: self.keyName)
            guard remaining > 1 else { return }
            PlayInput.touchQueue.asyncAfter(deadline: .now() + TapButtonAction.gap) { [weak self] in
                self?.tap(remaining: remaining - 1)
            }
        }
    }
}

/// First press touches and stays down, the next press lets go
final class ToggleButtonAction: ButtonAction {
    init(button: Button) {
        super.init(keyCode: button.keyCode, keyName: button.keyName, point: ButtonAction.point(of: button))
    }

    override func update(pressed: Bool) {
        guard pressed else { return }
        let phase: UITouch.Phase = id == nil ? .began : .ended
        Toucher.touchcam(point: point, phase: phase, tid: &id, actionName: "ToggleButton", keyName: keyName)
    }
}

/// Taps repeatedly while the key is held
final class TurboButtonAction: ButtonAction {
    private static let interval = 0.07
    private static let touchDuration = 0.03
    private var timer: DispatchSourceTimer?

    init(button: Button) {
        super.init(keyCode: button.keyCode, keyName: button.keyName, point: ButtonAction.point(of: button))
    }

    override func update(pressed: Bool) {
        if pressed {
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: PlayInput.touchQueue)
            timer.schedule(deadline: .now(), repeating: TurboButtonAction.interval)
            timer.setEventHandler { [weak self] in self?.pulse() }
            self.timer = timer
            timer.resume()
        } else {
            stop()
        }
    }

    override func invalidate() {
        stop()
    }

    private func pulse() {
        guard id == nil else { return }
        Toucher.touchcam(point: point, phase: .began, tid: &id, actionName: "TurboButton", keyName: keyName)
        PlayInput.touchQueue.asyncAfter(deadline: .now() + TurboButtonAction.touchDuration) { [weak self] in
            guard let self = self else { return }
            Toucher.touchcam(point: self.point, phase: .ended, tid: &self.id,
                             actionName: "TurboButton", keyName: self.keyName)
        }
    }

    private func stop() {
        timer?.cancel()
        timer = nil
        Toucher.touchcam(point: point, phase: .ended, tid: &id, actionName: "TurboButton", keyName: keyName)
    }
}

/// Swipes from the button in its direction. The swipe is longer the bigger the button is.
final class SwipeButtonAction: ButtonAction {
    private static let duration = 0.12
    private static let steps = 6
    private let end: CGPoint

    init(button: Button) {
        let start = ButtonAction.point(of: button)
        let length = max(button.transform.size.absoluteSize * 3, 80)
        let angle = CGFloat(button.behavior?.swipeDirection ?? 0) * .pi / 4
        // Direction 0 is up, and screen coordinates grow downwards
        end = CGPoint(x: start.x + sin(angle) * length, y: start.y - cos(angle) * length)
        super.init(keyCode: button.keyCode, keyName: button.keyName, point: start)
    }

    override func update(pressed: Bool) {
        guard pressed, id == nil else { return }
        Toucher.touchcam(point: point, phase: .began, tid: &id, actionName: "SwipeButton", keyName: keyName)

        let steps = SwipeButtonAction.steps
        for step in 1...steps {
            let progress = CGFloat(step) / CGFloat(steps)
            let position = CGPoint(x: point.x + (end.x - point.x) * progress,
                                   y: point.y + (end.y - point.y) * progress)
            let phase: UITouch.Phase = step == steps ? .ended : .moved
            let delay = SwipeButtonAction.duration * Double(progress)
            PlayInput.touchQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self else { return }
                Toucher.touchcam(point: position, phase: phase, tid: &self.id,
                                 actionName: "SwipeButton", keyName: self.keyName)
            }
        }
    }

    override func invalidate() {
        Toucher.touchcam(point: end, phase: .ended, tid: &id, actionName: "SwipeButton", keyName: keyName)
    }
}

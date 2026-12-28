//
//  TouchscreenControllerEventAdapter.swift
//  PlayTools
//
//  Created by 许沂聪 on 2023/9/16.
//

import Foundation
import GameController

// Controller events handler when keymap is on

public class TouchscreenControllerEventAdapter: ControllerEventAdapter {

    // Static, like the held buttons: a new adapter on each mode change mustn't forget a held direction
    static private var directionPadXValue: Float = 0,
                       directionPadYValue: Float = 0
    static private var thumbstickCursorControl: [String: ThumbstickCursorControl] = [:]
    /// Controller buttons held down and sticks away from centre, so a controller that disconnects
    /// mid-press lets go. Kept across mode changes, like the presses themselves.
    static private var heldButtons = Set<String>()
    /// Controller buttons held down now, by name
    static var heldButtonNames: Set<String> { heldButtons }
    /// Sticks away from centre, with their last tilt, so a keymap change can send the tilt to the new
    /// mapping and a disconnect can recentre them
    static private var tiltedSticks: [String: CGVector] = [:]

    // Adapted from Mulg (https://github.com/k-war-meltdown/Mulg), AGPL-3.0
    /// Releases every button a disconnected controller held and recentres its sticks.
    /// Call on the main queue, where controller input arrives.
    static public func releaseHeldInputs(dispatch: Bool) {
        let buttons = heldButtons
        heldButtons.removeAll()
        directionPadXValue = 0
        directionPadYValue = 0
        guard dispatch else {
            // Other modes released the touches when they started; only a held key or a hold binding
            // the buttons started is left to undo
            for name in buttons {
                ActionDispatcher.forgetHeldKey(name)
            }
            releaseSticks()
            return
        }
        for name in buttons {
            _ = ActionDispatcher.dispatch(key: name, pressed: false)
        }
        releaseSticks()
    }

    /// Recentres every tilted stick and forgets it: on a disconnect, and when mapping stops, as the stick's
    /// return to centre won't be seen
    static public func releaseSticks() {
        for name in tiltedSticks.keys {
            recentre(name)
        }
        tiltedSticks.removeAll()
    }

    /// The keymap changed under a tilted stick: send the tilt to its new mapping, as held keys are pressed
    /// again. The rebuild already released the old touches; only a camera poller is left to stop, and it
    /// never drives a joystick. Call on the main queue.
    static public func rebindSticks() {
        for (name, tilt) in tiltedSticks {
            thumbstickCursorControl[name]?.stop()
            route(name, tilt)
        }
    }

    /// Stops a stick's poller, then resets the joystick it drives now, if any. Both run on the touch queue
    /// after every sample queued before, and the reset runs at once there, so the (0, 0) always comes after
    /// the last tilt, whether a poller or a direct dispatch delivered it. A camera needs no reset.
    static private func recentre(_ name: String) {
        thumbstickCursorControl[name]?.stop()
        PlayInput.touchQueue.async(qos: .userInteractive) {
            _ = ActionDispatcher.dispatch(key: name, valueX: 0, valueY: 0, to: .joystick)
        }
    }

    /// Sends a tilt to whatever the stick maps to now: directly to a joystick, through a poller to a camera
    static private func route(_ name: String, _ tilt: CGVector) {
        let dispatchType = ActionDispatcher.getDispatchPriority(key: name)
        if dispatchType == nil {
            return
        } else if dispatchType == .DEFAULT {
            _ = ActionDispatcher.dispatch(key: name, valueX: tilt.dx, valueY: tilt.dy)
        } else {
            if thumbstickCursorControl[name] == nil {
                thumbstickCursorControl[name] = ThumbstickCursorControl(name)
            }
            thumbstickCursorControl[name]!.update(velocityX: tilt.dx * 6, velocityY: tilt.dy * 6)
        }
    }

    public func handleValueChanged(_ profile: GCExtendedGamepad, _ element: GCControllerElement) {
        let name: String = element.aliases.first!
        if let buttonElement = element as? GCControllerButtonInput {
            if buttonElement.isPressed {
                TouchscreenControllerEventAdapter.heldButtons.insert(name)
            } else {
                TouchscreenControllerEventAdapter.heldButtons.remove(name)
            }
            _ = ActionDispatcher.dispatch(key: name, pressed: buttonElement.isPressed)
        } else if let dpadElement = element as? GCControllerDirectionPad {
            handleDirectionPad(profile, dpadElement)
        } else {
            Toast.showOver(msg: "unrecognised controller element input happens")
        }
    }

    private func handleDirectionPad(_ profile: GCExtendedGamepad, _ dpad: GCControllerDirectionPad) {
        let name = dpad.aliases.first!
        let xAxis = dpad.xAxis, yAxis = dpad.yAxis
        if name == "Direction Pad" {
            let lastX = TouchscreenControllerEventAdapter.directionPadXValue
            let lastY = TouchscreenControllerEventAdapter.directionPadYValue
            if (xAxis.value > 0) != (lastX > 0) {
                handleValueChanged(profile, dpad.right)
            }
            if (xAxis.value < 0) != (lastX < 0) {
                handleValueChanged(profile, dpad.left)
            }
            if (yAxis.value > 0) != (lastY > 0) {
                handleValueChanged(profile, dpad.up)
            }
            if (yAxis.value < 0) != (lastY < 0) {
                handleValueChanged(profile, dpad.down)
            }
            TouchscreenControllerEventAdapter.directionPadXValue = xAxis.value
            TouchscreenControllerEventAdapter.directionPadYValue = yAxis.value
            return
        }
        handleStick(name, xAxis, yAxis)
    }

    private func handleStick(_ name: String, _ xAxis: GCControllerAxisInput, _ yAxis: GCControllerAxisInput) {
        let tilt = CGVector(dx: CGFloat(xAxis.value), dy: CGFloat(yAxis.value))
        if tilt == .zero {
            // Recentre whatever received the tilt, even if the keymap changed since
            if TouchscreenControllerEventAdapter.tiltedSticks.removeValue(forKey: name) != nil {
                TouchscreenControllerEventAdapter.recentre(name)
            }
            return
        }
        TouchscreenControllerEventAdapter.tiltedSticks[name] = tilt
        TouchscreenControllerEventAdapter.route(name, tilt)
    }

}

/// Moves a camera for as long as a stick is tilted. Its state belongs to the touch queue, where it polls,
/// so a stop queued there is final: no sample can follow it.
class ThumbstickCursorControl {
    private var thumbstickVelocity: CGVector = CGVector.zero,
                thumbstickPolling: Bool = false,
                key: String

    init(_ key: String) {
        self.key = key
    }

    static private func isVectorSignificant(_ vector: CGVector) -> Bool {
        return vector.dx.magnitude + vector.dy.magnitude > 0.2
    }

    public func update(velocityX: CGFloat, velocityY: CGFloat) {
        PlayInput.touchQueue.async(qos: .userInteractive) {
            self.thumbstickVelocity.dx = velocityX
            self.thumbstickVelocity.dy = velocityY
            if !self.thumbstickPolling {
                self.thumbstickPolling = true
                self.thumbstickPoll()
            }
        }
    }

    public func stop() {
        update(velocityX: 0, velocityY: 0)
    }

    private func thumbstickPoll() {
        // Only ever a camera: if the keymap now maps the stick to a joystick, the poller stops
        if !ThumbstickCursorControl.isVectorSignificant(self.thumbstickVelocity)
            || !ActionDispatcher.dispatch(key: key, valueX: thumbstickVelocity.dx, valueY: thumbstickVelocity.dy,
                                          to: .camera) {
            self.thumbstickPolling = false
            return
        }
        PlayInput.touchQueue.asyncAfter(
            deadline: DispatchTime.now() + 0.017, execute: self.thumbstickPoll)
    }
}

extension TouchscreenControllerEventAdapter {
    /// The editor saw `element` let go: forget it here too, so its first press after the editor closes
    /// is seen as a press. Whatever is still down stays as it is. Call on the main queue.
    static func forgetReleased(_ element: GCControllerElement) {
        if let button = element as? GCControllerButtonInput, !button.isPressed, let name = button.aliases.first {
            heldButtons.remove(name)
        }
        guard let dpad = element as? GCControllerDirectionPad, dpad.aliases.first == "Direction Pad" else {
            return
        }
        let xValue = dpad.xAxis.value
        let yValue = dpad.yAxis.value
        let xStillDown = (directionPadXValue > 0 && xValue > 0) || (directionPadXValue < 0 && xValue < 0)
        let yStillDown = (directionPadYValue > 0 && yValue > 0) || (directionPadYValue < 0 && yValue < 0)
        if !xStillDown {
            directionPadXValue = 0
        }
        if !yStillDown {
            directionPadYValue = 0
        }
        for direction in [dpad.up, dpad.down, dpad.left, dpad.right] where !direction.isPressed {
            if let name = direction.aliases.first {
                heldButtons.remove(name)
            }
        }
    }
}

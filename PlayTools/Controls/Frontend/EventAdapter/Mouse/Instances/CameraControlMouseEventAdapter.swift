//
//  CameraControlMouseEventAdapter.swift
//  PlayTools
//
//  Created by 许沂聪 on 2023/9/16.
//

import Foundation

// Mouse events handler when cursor is locked and keyboard mapping is on

public class CameraControlMouseEventAdapter: MouseEventAdapter {
    public func handleScrollWheel(deltaX: CGFloat, deltaY: CGFloat) -> Bool {
        _ = ActionDispatcher.dispatch(key: KeyCodeNames.scrollWheelScale, valueX: deltaX, valueY: deltaY)
        // I dont know why but this is the logic before the refactor.
        // Might be a mistake but keeping it for now
        return true
    }

    public func handleMove(deltaX: CGFloat, deltaY: CGFloat) -> Bool {
        let sensy = CGFloat(PlaySettings.shared.sensitivity * 0.6)
        let cgDx = deltaX * sensy,
            cgDy = -deltaY * sensy
        return ActionDispatcher.dispatch(key: KeyCodeNames.mouseMove, valueX: cgDx, valueY: cgDy)
    }

    public func handleLeftButton(pressed: Bool) -> Bool {
        handleButton(KeyCodeNames.leftMouseButton, pressed: pressed)
    }

    public func handleOtherButton(id: Int, pressed: Bool) -> Bool {
        handleButton(EditorMouseEventAdapter.getMouseButtonName(id), pressed: pressed)
    }

    // Adapted from Mulg (https://github.com/k-war-meltdown/Mulg), AGPL-3.0
    /// With the cursor parked at the window centre, an unmapped click would reach the game as a second
    /// finger on the camera area, so it's swallowed. ControlMode sends each release the way its press
    /// went, so a press that reached the game before mouse look started is still released there.
    private func handleButton(_ name: String, pressed: Bool) -> Bool {
        let mapped = ActionDispatcher.dispatch(key: name, pressed: pressed)
        return pressed || mapped
    }

    public func cursorHidden() -> Bool {
        true
    }

}

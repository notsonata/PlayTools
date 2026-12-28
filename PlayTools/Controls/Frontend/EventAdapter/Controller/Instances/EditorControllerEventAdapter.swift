//
//  EditorControllerEventAdapter.swift
//  PlayTools
//
//  Created by 许沂聪 on 2023/9/16.
//

import Foundation
import GameController

// Controller events handler when in editor mode

public class EditorControllerEventAdapter: ControllerEventAdapter {
    public func handleValueChanged(_ profile: GCExtendedGamepad, _ element: GCControllerElement) {
        // This is the index of controller buttons, which is String, not Int
        var alias: String = element.aliases.first!
        // What's let go here is also forgotten by gameplay, so its next press after closing counts
        TouchscreenControllerEventAdapter.forgetReleased(element)
        if let button = element as? GCControllerButtonInput, !button.isPressed {
            // A hold on this button from before the editor opened still ends. Nothing reaches the game.
            KeymapBindings.shared.forgetHeldKey(alias)
        }
        if alias == "Direction Pad" {
            guard let dpadElement = element as? GCControllerDirectionPad else {
                Toast.showOver(msg: "cannot map direction pad: element type not recognizable")
                return
            }
            // A direction let go ends the hold it started, like a button
            for direction in [dpadElement.up, dpadElement.down, dpadElement.left, dpadElement.right]
            where !direction.isPressed {
                KeymapBindings.shared.forgetHeldKey(direction.aliases.first!)
            }
            if dpadElement.xAxis.value > 0 {
                alias = dpadElement.right.aliases.first!
            } else if dpadElement.xAxis.value < 0 {
                alias = dpadElement.left.aliases.first!
            }
            if dpadElement.yAxis.value > 0 {
                alias = dpadElement.up.aliases.first!
            } else if dpadElement.yAxis.value < 0 {
                alias = dpadElement.down.aliases.first!
            }
        }
        if alias == "Direction Pad" {
            return
        }
        EditorController.shared.setKey(alias)
    }

}

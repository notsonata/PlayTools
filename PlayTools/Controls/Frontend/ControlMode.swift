//
//  ControlMode.swift
//  PlayTools
//

import Foundation
import GameController

let mode = ControlMode.mode

public enum ControlModeLiteral: String {
    case textInput
    case cameraRotate
    case arbitraryClick
    case off
    case editor
}
// This class handles different control logic under different control mode

public class ControlMode: Equatable {
    static public let mode = ControlMode()

    private var controlMode = ControlModeLiteral.off

    private var keyboardAdapter: KeyboardEventAdapter!
    private var mouseAdapter: MouseEventAdapter!
    private var controllerAdapter: ControllerEventAdapter!
    private var keyWindowObserver: NSObjectProtocol?
    /// A mouse button held down: the adapter that took its press, which also gets its release so the keymap
    /// lets go of exactly what the press did, and whether the press reached the game
    private struct ButtonPress {
        var adapter: MouseEventAdapter?
        let left: Bool
        let reachedGame: Bool
    }
    /// Mouse buttons held down, by button number. Kept across mode changes: a release goes where its press
    /// went, whatever the mode is when it comes.
    private var buttonPresses: [Int: ButtonPress] = [:]

    public func cursorHidden() -> Bool {
        return mouseAdapter?.cursorHidden() ?? false
    }

    public func initialize() {
        if PlaySettings.shared.noKMOnInput {
            setupTextInputObservers()
            set(.arbitraryClick)
        } else {
            set(.off)
        }

        setupGameController()
        setupKeyboard()
        if PlaySettings.shared.enableScrollWheel {
            setupScrollWheel()
        }

        // Mouse polling rate as high as 1000 causes issue to some games
        setupMouseMoved(maxPollingRate: 125)
        setupMouseButtons()
        setupFocusLoss()

        if PlaySettings.shared.resizableWindow {
            initializeResizableWindowSupport()
        }

        ActionDispatcher.build()
    }

    private func setupTextInputObservers() {
        let centre = NotificationCenter.default
        let main = OperationQueue.main
        centre.addObserver(forName: UITextField.textDidEndEditingNotification, object: nil, queue: main) { _ in
            ModeAutomaton.onUITextInputEndEdit()
            Toucher.writeLog(logMessage: "uitextinput end edit")
        }
        centre.addObserver(forName: UITextField.textDidBeginEditingNotification, object: nil, queue: main) { _ in
            ModeAutomaton.onUITextInputBeginEdit()
            Toucher.writeLog(logMessage: "uitextinput begin edit")
        }
        centre.addObserver(forName: UITextView.textDidEndEditingNotification, object: nil, queue: main) { _ in
            ModeAutomaton.onUITextInputEndEdit()
            Toucher.writeLog(logMessage: "uitextinput end edit")
        }
        centre.addObserver(forName: UITextView.textDidBeginEditingNotification, object: nil, queue: main) { _ in
            ModeAutomaton.onUITextInputBeginEdit()
            Toucher.writeLog(logMessage: "uitextinput begin edit")
        }
    }

    private func setupGameController() {
        let centre = NotificationCenter.default
        let main = OperationQueue.main
        centre.addObserver(forName: NSNotification.Name.GCControllerDidConnect, object: nil, queue: main) { _ in
            GCController.shouldMonitorBackgroundEvents = true
            GCController.current?.extendedGamepad?.valueChangedHandler = { profile, element in
                self.controllerAdapter.handleValueChanged(profile, element)
            }
        }
        // A controller that disconnects mid-press would leave its touches held
        centre.addObserver(forName: NSNotification.Name.GCControllerDidDisconnect, object: nil, queue: main) { _ in
            // Other modes have already released every touch, so only the held keys and hold bindings
            // are cleared there; the keymap only receives releases while it's in use
            let dispatch = self.controllerAdapter is TouchscreenControllerEventAdapter
            TouchscreenControllerEventAdapter.releaseHeldInputs(dispatch: dispatch)
        }
    }

    private func setupKeyboard() {
        AKInterface.shared!.setupKeyboard(
            keyboard: { keycode, pressed, isRepeat, ctrlModified in
                self.keyboardAdapter.handleKey(
                    keycode: keycode,
                    pressed: pressed,
                    isRepeat: isRepeat,
                    ctrlModified: ctrlModified
                )
            },
            swapMode: ModeAutomaton.onOption
        )
    }

    private func setupScrollWheel() {
        AKInterface.shared!.setupScrollWheel({ deltaX, deltaY in
            self.mouseAdapter.handleScrollWheel(deltaX: deltaX, deltaY: deltaY)
        })
    }

    private func setupMouseButtons() {
        AKInterface.shared!.setupMouseButton(left: true, right: false, { id, pressed in
            self.routeButton(id, pressed: pressed, left: true)
        })

        AKInterface.shared!.setupMouseButton(left: false, right: false, { id, pressed in
            self.routeButton(id, pressed: pressed, left: false)
        })

        AKInterface.shared!.setupMouseButton(left: false, right: true, { id, pressed in
            self.routeButton(id, pressed: pressed, left: false)
        })
    }

    private static func send(_ adapter: MouseEventAdapter, _ id: Int, pressed: Bool, left: Bool) -> Bool {
        left ? adapter.handleLeftButton(pressed: pressed) : adapter.handleOtherButton(id: id, pressed: pressed)
    }

    /// A release goes to the adapter that took its press, so the keymap lets go of what the press did (a
    /// mapped button, or the fake mouse), and it reaches the game exactly when its press did, even if the
    /// mode changed while the button was held
    private func routeButton(_ id: Int, pressed: Bool, left: Bool) -> Bool {
        if pressed {
            // A new press replaces any record left for this button (its release was never seen): let go of
            // what that press still holds, so the record can't swallow or misroute this press's release
            if let stale = buttonPresses.removeValue(forKey: id), let adapter = stale.adapter {
                _ = ControlMode.send(adapter, id, pressed: false, left: stale.left)
            }
            let consumed = ControlMode.send(mouseAdapter, id, pressed: true, left: left)
            buttonPresses[id] = ButtonPress(adapter: mouseAdapter, left: left, reachedGame: !consumed)
            return consumed
        }
        // No press seen (it was on the window's buttons, or in another window): nothing to let go of
        guard let press = buttonPresses.removeValue(forKey: id) else { return false }
        if let adapter = press.adapter {
            _ = ControlMode.send(adapter, id, pressed: false, left: press.left)
        }
        return !press.reachedGame
    }

    /// Releases may stop arriving once the game loses focus (a release outside the app isn't seen), so
    /// mapped presses let go then
    private func setupFocusLoss() {
        let centre = NotificationCenter.default
        centre.addObserver(forName: Notification.Name("NSApplicationDidResignActiveNotification"),
                           object: nil, queue: .main) { _ in
            self.cancelButtonPresses()
        }
        centre.addObserver(forName: Notification.Name("NSWindowDidResignKeyNotification"),
                           object: nil, queue: .main) { notification in
            // Only the game's own window holds the presses: another of its windows losing key focus doesn't
            // matter, and the game window losing it to one of them does
            guard AKInterface.isGameWindow(notification.object as? NSObject) else { return }
            self.cancelButtonPresses()
        }
    }

    /// Lets go of what each held button's press did in the keymap. A press that reached the game stays
    /// recorded, so its release, if it comes, still reaches the game, and one that didn't is still kept from it.
    private func cancelButtonPresses() {
        for (id, press) in buttonPresses {
            if let adapter = press.adapter {
                _ = ControlMode.send(adapter, id, pressed: false, left: press.left)
            }
            buttonPresses[id]?.adapter = nil
        }
    }

    private func initializeResizableWindowSupport() {
        // Reactivate keymapping once the key window is initialized
        keyWindowObserver = NotificationCenter.default.addObserver(forName: UIWindow.didBecomeKeyNotification,
            object: nil, queue: .main) { _ in
            ActionDispatcher.build()
            if let observer = self.keyWindowObserver {
                NotificationCenter.default.removeObserver(observer)
                self.keyWindowObserver = nil
            }
        }
        // Reactivate keymapping once the user finishes resizing the window
        NotificationCenter.default.addObserver(forName: Notification.Name("NSWindowDidEndLiveResizeNotification"),
            object: nil, queue: .main) { _ in
            ActionDispatcher.build()
        }
    }

    private func setupMouseMoved(maxPollingRate: Int) {
        let minMoveInterval =
            DispatchTimeInterval.milliseconds(1000/maxPollingRate)
        var lastMoveWhen = DispatchTime.now()
        // Repeat the return value of last processed event
        var consumed = true
        var movement: CGVector = CGVector()

        AKInterface.shared!.setupMouseMoved({deltaX, deltaY in
            // limit move frequency
            let now = DispatchTime.now()
            movement.dy += deltaY
            movement.dx += deltaX
            if now < lastMoveWhen.advanced(by: minMoveInterval) {
                return consumed
            }

            lastMoveWhen = now
            consumed = self.mouseAdapter.handleMove(deltaX: movement.dx, deltaY: movement.dy)
            movement.dy = 0
            movement.dx = 0
            return consumed
        })
    }

    public func set(_ mode: ControlModeLiteral) {
        let wasHidden = mouseAdapter?.cursorHidden() ?? false
        let first = mouseAdapter == nil
        keyboardAdapter = EventAdapters.keyboard(controlMode: mode)
        mouseAdapter = EventAdapters.mouse(controlMode: mode)
        controllerAdapter = EventAdapters.controller(controlMode: mode)
        controlMode = mode
        // These modes don't pass keyboard releases (nor, off and in the editor, controller ones) to the
        // keymap: forget what's held there, so a later keymap change doesn't press a key again that was let
        // go meanwhile. Text input keeps controller mapping, so held controller buttons stay held.
        if mode == .textInput {
            ActionDispatcher.forgetHeldKeys(keeping: TouchscreenControllerEventAdapter.heldButtonNames)
        } else if mode == .off || mode == .editor {
            ActionDispatcher.forgetHeldKeys()
        }
        if !(controllerAdapter is TouchscreenControllerEventAdapter) {
            TouchscreenControllerEventAdapter.releaseSticks()
        }
        if !first {
//            Toast.showHint(title: "should hide cursor? \(mouseAdapter.cursorHidden())",
//                       text: ["current state: " + mode])
        }
        if mouseAdapter.cursorHidden() != wasHidden && settings.keymapping {
            if wasHidden {
                NotificationCenter.default.post(name: NSNotification.Name.playtoolsCursorWillShow,
                                                object: nil, userInfo: [:])
                if screen.fullscreen {
                    screen.switchDock(true)
                }

                if mode == .off || mode == .editor {
                    ActionDispatcher.invalidateActions()
                } else {
                    // In case any touch point failed to release
                    // (might because of system glitch)
                    // Work around random zoom in zoom out
                    ActionDispatcher.invalidateNonButtonActions()
                }

                AKInterface.shared!.unhideCursor()
            } else {
                NotificationCenter.default.post(name: NSNotification.Name.playtoolsCursorWillHide,
                                                object: nil, userInfo: [:])
                AKInterface.shared!.hideCursor()

                // Fix when people hold fake mouse while pressing option
                // and it becomes random zoom in zoom out
                ActionDispatcher.invalidateNonButtonActions()

                if screen.fullscreen {
                    screen.switchDock(false)
                }
            }
            Toucher.writeLog(logMessage: "cursor show switched to \(!wasHidden)")
        }
    }

    public static func == (lhs: ControlModeLiteral, rhs: ControlMode) -> Bool {
        lhs == rhs.controlMode
    }

    public static func == (lhs: ControlMode, rhs: ControlModeLiteral) -> Bool {
        rhs == lhs
    }

    public static func == (lhs: ControlMode, rhs: ControlMode) -> Bool {
        rhs.controlMode == lhs.controlMode
    }

}

extension NSNotification.Name {
    public static let playtoolsCursorWillHide: NSNotification.Name
                    = NSNotification.Name("playtools.cursorWillHide")

    public static let playtoolsCursorWillShow: NSNotification.Name
                    = NSNotification.Name("playtools.cursorWillShow")
}

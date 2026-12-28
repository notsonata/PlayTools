//
//  ActionDispatcher.swift
//  PlayTools
//
//  Created by 许沂聪 on 2023/9/16.
//

// swiftlint:disable file_length
import Foundation
import Atomics

// If the same key is mapped to multiple different tasks, distinguish by priority
public enum ActionDispatchPriority: Int {
    case DRAGGABLE
    case DEFAULT
    case CAMERA
}

// This class reads keymap and thereby dispatch events

public class ActionDispatcher {
    static private let keymapVersion = "2.0."
    static private var actions = [Action]()
    static private var buttonHandlers: [String: [(Bool) -> Void]] = [:]

    static private let priorityCount = 3
    // You can't put more than 8 cameras or 8 joysticks in a keymap right?
    static private let mappingCountPerPriority = 8
    static private let directionPadHandlers: [[ManagedAtomic<AtomicHandler>]] = Array(
        (0..<priorityCount).map({_ in
            (0..<mappingCountPerPriority).map({_ in ManagedAtomic<AtomicHandler>(.EMPTY)})
        })
    )

    /// Screen detector the element being built depends on: its handlers only run while it's on screen
    static private var buildingCondition: String?
    /// Direction keys with an element that depends on a detector, so others on the same key are kept
    static private var conditionalDirectionKeys = Set<String>()

    /// A detector deleted since counts as always
    static private func existingDetector(_ id: String?) -> String? {
        guard let id = id, KeymapBindings.shared.detector(id: id) != nil else { return nil }
        return id
    }

    static private func conditioned(_ handler: @escaping (Bool) -> Void) -> (Bool) -> Void {
        guard let id = buildingCondition else { return handler }
        var down = false
        return { pressed in
            if pressed {
                guard ScreenDetection.shared.isDetected(id) else { return }
                down = true
                handler(true)
            } else if down {
                // A press that began while it was on screen is always released
                down = false
                handler(false)
            }
        }
    }

    /// Mouse and scroll keys send relative deltas: a zero there is just a still sample, not a stick's centre
    static private let relativeKeys: Set<String> = [KeyCodeNames.mouseMove, KeyCodeNames.scrollWheelScale,
                                                    KeyCodeNames.scrollWheelDrag, KeyCodeNames.fakeMouse]

    /// Only a tilt away from centre is gated: once a sample got through, the (0, 0) that ends it always does,
    /// so a stick centred (or disconnected) after its detector left the screen still lets go. That exception
    /// is only for `recentres`, a stick driving a joystick by its absolute position; relative handlers are
    /// gated on every sample. Runs on the touch queue, like every direction handler.
    static private func conditioned(_ handler: @escaping (CGFloat, CGFloat) -> Void,
                                    recentres: Bool) -> (CGFloat, CGFloat) -> Void {
        guard let id = buildingCondition else { return handler }
        guard recentres else {
            return { deltaX, deltaY in
                if ScreenDetection.shared.isDetected(id) {
                    handler(deltaX, deltaY)
                }
            }
        }
        var tilted = false
        return { deltaX, deltaY in
            if deltaX == 0 && deltaY == 0 {
                guard tilted else { return }
                tilted = false
                handler(deltaX, deltaY)
            } else if ScreenDetection.shared.isDetected(id) {
                tilted = true
                handler(deltaX, deltaY)
            }
        }
    }

    static private func clear() {
        // Presses already queued for the old keymap's drags and fake mouse mustn't start them after this
        for case let action as RetirableAction in actions {
            action.retire()
        }
        invalidateActions()
        actions = []
        buildingCondition = nil
        conditionalDirectionKeys = []
        buttonHandlers.removeAll(keepingCapacity: true)
        directionPadHandlers.forEach({ handlers in
            handlers.forEach({ handler in
                handler.store(.EMPTY, ordering: .relaxed)
            })
        })
    }

    // Backend interfaces

    // This should be called whenever keymap may change
    static public func build() {
        clear()

        if PlaySettings.shared.nativeInput {
            return
        }

        actions.append(FakeMouseAction())

        // current keymap version is 2.0.x.
        // in future, keymap format will be upgraded.
        // PlayTools would maintain limited backwards compatibility.
        // Meanwhile, keymap format upgrade would be rare.
        if !keymap.currentKeymap.version.hasPrefix(keymapVersion) {
            DispatchQueue.main.asyncAfter(
                deadline: .now() + .seconds(5)) {
                    Toast.showHint(title: "Keymap format too new",
                       text: ["Current keymap version \(keymap.currentKeymap.version)" +
                              " is too new and cannot be recognized\n" +
                              "For protection of your data, keymap is not loaded\n" +
                              "Please upgrade PlayCover, " +
                              "or import an older version of keymap (requires \(keymapVersion)x"])
            }
            return
        }

        for button in keymap.currentKeymap.buttonModels {
            buildingCondition = existingDetector(button.activeWhen)
            actions.append(ButtonAction.make(data: button))
        }

        for draggableButton in keymap.currentKeymap.draggableButtonModels {
            buildingCondition = existingDetector(draggableButton.activeWhen)
            actions.append(DraggableButtonAction(data: draggableButton))
        }

        for mouse in keymap.currentKeymap.mouseAreaModel {
            buildingCondition = existingDetector(mouse.activeWhen)
            actions.append(CameraAction(data: mouse))
        }

        for joystick in keymap.currentKeymap.joystickModel {
            buildingCondition = existingDetector(joystick.activeWhen)
            // Left Thumbstick, Right Thumbstick, Mouse
            if JoystickModel.isAnalog(joystick) {
                actions.append(ContinuousJoystickAction(data: joystick))
            } else { // Keyboard
                actions.append(JoystickAction(data: joystick))
            }
        }
        buildingCondition = nil
        // `cursorHideNecessary` is used to disable `option` toggle when there is no mouse mapping
        // but in the case this new feature disabled, `option` should always function.
        // this variable is set here to be checked for mouse mapping later.
        cursorHideNecessary =
        (getDispatchPriority(key: KeyCodeNames.leftMouseButton) ?? .DRAGGABLE) != .DRAGGABLE ||
        (getDispatchPriority(key: KeyCodeNames.mouseMove) ?? .DRAGGABLE) != .DRAGGABLE

        // The keymap changed: show its labels
        DispatchQueue.main.async {
            InGameLabels.shared.refresh()
        }
    }

    static public func register(key: String, handler: @escaping (Bool) -> Void) {
        // this function is called when setting up `button` type of mapping
        if buttonHandlers[key] == nil {
            buttonHandlers[key] = []
        }
        buttonHandlers[key]!.append(conditioned(handler))
    }

    static public func register(key: String,
                                handler: @escaping (CGFloat, CGFloat) -> Void,
                                priority: ActionDispatchPriority = .DEFAULT) {
        // A joystick (default priority) on a stick, not on the mouse, takes absolute positions
        let recentres = priority == .DEFAULT && !relativeKeys.contains(key)
        var handler = conditioned(handler, recentres: recentres)
        let existing = directionPadHandlers[priority.rawValue].first(where: { handler in
            handler.load(ordering: .relaxed).key == key
        })
        // Elements on the same key that depend on detectors take turns instead of replacing each other
        if let existing = existing, buildingCondition != nil || conditionalDirectionKeys.contains(key) {
            let previous = existing.load(ordering: .relaxed).handle
            let mine = handler
            handler = { deltaX, deltaY in
                previous(deltaX, deltaY)
                mine(deltaX, deltaY)
            }
        }
        if buildingCondition != nil {
            conditionalDirectionKeys.insert(key)
        }
        let atomicHandler = existing ??
        directionPadHandlers[priority.rawValue].first(where: { handler in
            handler.load(ordering: .relaxed).key.isEmpty
        })
//        DispatchQueue.main.async {
//            if screen.keyWindow == nil {
//                return
//            }
//            Toast.showHint(title: "register",
//               text: ["key: \(key), atomicHandler: \(String(describing: atomicHandler))"])
//        }
        atomicHandler?.store(AtomicHandler(key, handler), ordering: .releasing)
    }

    static public func unregister(key: String) {
        // Only draggable can be unregistered
        let atomicHandler = directionPadHandlers[ActionDispatchPriority.DRAGGABLE.rawValue].first(where: { handler in
            handler.load(ordering: .relaxed).key == key
        })
//        DispatchQueue.main.async {
//            if screen.keyWindow == nil {
//                return
//            }
//            Toast.showHint(title: "unregister",
//               text: ["key: \(key), atomicHandler: \(String(describing: atomicHandler))"])
//        }
        atomicHandler?.store(.EMPTY, ordering: .releasing)
    }

    // Frontend interfaces

    static public var cursorHideNecessary = true

    /**
        Lift off (release) all actions' touch points.
        Would be called during mode switching where target mode shouldn't have any touch remain.
    */
    static public func invalidateActions() {
        for action in actions {
            // This is just a rescue feature, in case any key stuck pressed for any reason
            // Might be called on control mode state transition
            action.invalidate()
        }
    }

    /**
        Lift off (release) touch points of actions that moves freely under control of the
        user. (e.g. camera control action) Would be called during every mode switching
        where `invalidateActions` is not called. In such scenario button-type
        actions are not released, because users may continue using them across different modes.
        (e.g. holding W while unhiding cursor to click something)

        But non-button-type actions (e.g. camera control action, fake mouse action) are unlikely
        used across modes. If they're not released, they would interfere with and ruin the game's
        camera control (becomes random zoom in zoom out)
    */
    static public func invalidateNonButtonActions() {
        for action in actions
        where !(action is ButtonAction || action is JoystickAction) {
            action.invalidate()
        }
    }

    static public func getDispatchPriority(key: String) -> ActionDispatchPriority? {
        if let priority = directionPadHandlers.firstIndex(where: { handlers in
            handlers.contains(where: { handler in
                handler.load(ordering: .acquiring).key == key
            })
        }) {
//            Toast.showHint(title: "\(key) priority", text: ["\(priority)"])
            return ActionDispatchPriority(rawValue: priority)
        }

        if buttonHandlers[key] != nil {
            return .DEFAULT
        }
        return nil
    }

    /// Buttons currently held, so they can be pressed again after the keymap changes
    static private var heldKeys: Set<String> = []

    /// Switches keymap without making the player let go: keys still held are pressed again
    /// in the new keymap, so walking or aiming carries on
    static public func rebuildKeepingHeldKeys() {
        let held = heldKeys
        build()
        // Only while mapping is in use: other modes don't pass releases on, so what's held there may be stale
        guard mode == .cameraRotate || mode == .arbitraryClick || mode == .textInput else { return }
        for key in held {
            _ = dispatchToKeymap(key: key, pressed: true)
        }
        TouchscreenControllerEventAdapter.rebindSticks()
    }

    /// Mapping stopped seeing releases (pointer mode off, text input, the editor): nothing held now is
    /// pressed again after a keymap change, except `keeping`, keys whose releases still arrive
    static public func forgetHeldKeys(keeping: Set<String> = []) {
        heldKeys.formIntersection(keeping)
    }

    /// Forgets a key whose release can't arrive any more (its controller disconnected), leaving touches
    /// alone: it isn't pressed again after a keymap change, and a hold binding it started ends
    static public func forgetHeldKey(_ key: String) {
        heldKeys.remove(key)
        KeymapBindings.shared.forgetHeldKey(key)
    }

    static public func dispatch(key: String, pressed: Bool) -> Bool {
        if KeymapBindings.shared.handle(key: key, pressed: pressed) {
            heldKeys.remove(key)
            return true
        }
        // The fake mouse is pressed with a position, so it can't simply be pressed again
        if key != KeyCodeNames.fakeMouse {
            if pressed {
                heldKeys.insert(key)
            } else {
                heldKeys.remove(key)
            }
        }
        return dispatchToKeymap(key: key, pressed: pressed)
    }

    static private func dispatchToKeymap(key: String, pressed: Bool) -> Bool {
        guard let handlers = buttonHandlers[key] else {
            return false
        }
        var mapped = false
        for handler in handlers {
            PlayInput.touchQueue.async(qos: .userInteractive, execute: {
                handler(pressed)
            })
            mapped = true
        }
        // return value matters. A false value makes a beep sound
        return mapped
    }

    /// What a controller stick's own dispatch may reach
    public enum StickTarget {
        case joystick
        case camera
    }

    /// Call on the touch queue: runs the handler for `key` there at once, so it's ordered with what else
    /// runs there, and only if it's of the kind asked for (a joystick has the default priority, a camera
    /// another one). Returns whether it ran.
    static public func dispatch(key: String, valueX: CGFloat, valueY: CGFloat, to target: StickTarget) -> Bool {
        for priority in 0..<priorityCount {
            // Each slot is loaded once, so the handler that runs is the one whose key matched
            guard let handler = directionPadHandlers[priority].lazy
                .map({ $0.load(ordering: .acquiring) })
                .first(where: { $0.key == key }) else { continue }
            let isJoystick = priority == ActionDispatchPriority.DEFAULT.rawValue
            guard isJoystick == (target == .joystick) else { return false }
            handler.handle(valueX, valueY)
            return true
        }
        return false
    }
}

// Drags register while playing, outside the keymap build
extension ActionDispatcher {
    /// `start` travels with this event's values to the handler, which reads it as `scrollStart`
    static public func dispatch(key: String, valueX: CGFloat, valueY: CGFloat, start: CGPoint? = nil) -> Bool {
        for priority in 0..<priorityCount {
            if let slot = directionPadHandlers[priority].first(where: { handler in
                handler.load(ordering: .acquiring).key == key
            }) {
                let matched = slot.load(ordering: .acquiring)
                let draggable = priority == ActionDispatchPriority.DRAGGABLE.rawValue
                PlayInput.touchQueue.async(qos: .userInteractive, execute: {
                    // A keymap's handler gets only events meant for it: a rebuild meanwhile may have put
                    // another in the slot, even for the same key, whose release would never come. Drags
                    // hand the key over at run time, so a move goes to whichever drag holds it now.
                    let current = slot.load(ordering: .acquiring)
                    if current.key == key, draggable || current === matched {
                        withScrollStart(start) { current.handle(valueX, valueY) }
                    }
                })
                return true
            }
        }
        return false
    }

    /// Where the scroll event whose handler is running now would start a drag (nil if the pointer is outside
    /// the game). Touch queue only: set from the event itself around its handler, never shared between events.
    static fileprivate(set) var scrollStart: CGPoint?

    fileprivate static func withScrollStart(_ start: CGPoint?, _ body: () -> Void) {
        scrollStart = start
        body()
        scrollStart = nil
    }

    /// A drag's mouse-move handler, registered while playing (on the touch queue): it only swaps the
    /// atomic slot, never the collections a rebuild on main fills, so it can't race one. It takes the slot
    /// already on `key`, else an empty one. Returns the token that removes exactly this handler, or nil.
    static func registerDrag(key: String, handler: @escaping (CGFloat, CGFloat) -> Void) -> DragHandlerToken? {
        let mine = AtomicHandler(key, handler)
        let slots = directionPadHandlers[ActionDispatchPriority.DRAGGABLE.rawValue]
        for sameKey in [true, false] {
            for slot in slots {
                let current = slot.load(ordering: .acquiring)
                guard sameKey ? current.key == key : current.key.isEmpty else { continue }
                if slot.compareExchange(expected: current, desired: mine, ordering: .acquiringAndReleasing).exchanged {
                    return DragHandlerToken(handler: mine)
                }
            }
        }
        return nil
    }

    /// Removes the handler `registerDrag` returned `token` for, only if it's still there: a newer drag's
    /// handler, or a rebuild's, stays
    static func unregisterDrag(_ token: DragHandlerToken) {
        for slot in directionPadHandlers[ActionDispatchPriority.DRAGGABLE.rawValue] {
            let removed = slot.compareExchange(expected: token.handler, desired: .EMPTY,
                                               ordering: .acquiringAndReleasing).exchanged
            if removed {
                return
            }
        }
    }
}

/// Identifies one drag handler registration, so removing it can't remove another
struct DragHandlerToken {
    fileprivate let handler: AtomicHandler
}

private final class AtomicHandler: AtomicReference {
    static fileprivate let EMPTY = AtomicHandler("", {_, _ in })
    let key: String
    let handle: (CGFloat, CGFloat) -> Void
    init(_ key: String, _ handle: @escaping (CGFloat, CGFloat) -> Void) {
        self.key = key
        self.handle = handle
    }
}

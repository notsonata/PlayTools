// swiftlint:disable file_length
import Combine
import GameController
import SwiftUI

let editor = EditorController.shared

// swiftlint:disable:next type_body_length
class EditorController {

    static let shared = EditorController()

    let lock = NSLock()

    var focusedControl: ControlElement?

    var editorWindow: UIWindow?
    weak var previousWindow: UIWindow?
    var controls: [ControlElement] = []
    var view: EditorView! {editorWindow?.rootViewController?.view as? EditorView}

    /// What the toolbar and side panel show
    let state = EditorState()
    /// Where new elements go: the last empty spot clicked, or the middle of the screen
    var insertionPoint: CGPoint?
    /// True while a text field has focus, so typing goes to it instead of binding keys
    var isTyping = false

    private var undoStack: [KeymappingData] = []
    /// Window shape the shown keymap was laid out for: the editor shows it fitted to the window, and
    /// saving takes it back to this shape (see LayoutFit)
    private var shownLayoutAspect: Double?
    private var discardOnClose = false
    private var panelHost: UIViewController?
    var panelContainer: EditorPanelContainer?
    /// This keymap's snapshot, behind the editor
    var snapshotView: UIImageView?
    /// The snapshot was asked for in this editor session (Take Snapshot or Show). Off whenever the
    /// editor opens, so it opens on the live game.
    var showSavedSnapshot = false
    /// Goes up each time the editor closes, so a capture that finishes later can tell it's from an
    /// earlier session
    var editorSession = 0
    /// Outlines of the current keymap's screen triggers
    var triggerOverlay: UIView?
    /// Shown while dragging out a new screen trigger
    var regionSelector: UIView?
    private var collapseObserver: AnyCancellable?
    private static let panelWidth: CGFloat = 320
    private static let panelOriginKey = "PlayTools.EditorPanelOrigin"

    private func initWindow() -> UIWindow {
        let window = UIWindow(windowScene: screen.windowScene!)
        window.rootViewController = EditorViewController(nibName: nil, bundle: nil)
        return window
    }

    private func addControlToView(control: ControlElement) {
        controls.append(control)
        view.addSubview(control.button)
        updateFocus(button: control.button)
    }

    public func updateFocus(button: Element) {
        view.setNeedsFocusUpdate()
        view.updateFocusIfNeeded()
        for cntrl in controls {
            cntrl.focus(false)
        }

        if let mod = button.model {
            mod.focus(true)
            focusedControl = mod
        }
        refreshState()
    }

    /// Clicking an empty spot: nothing is selected, and new elements go there
    public func clearFocus(at point: CGPoint) {
        for cntrl in controls {
            cntrl.focus(false)
        }
        focusedControl = nil
        insertionPoint = point
        refreshState()
    }

    // MARK: - Opening and closing

    public func switchMode() {
        lock.lock()
        if editorMode {
            EditorCircleMenu.shared.hide()
            let discarded = discardOnClose
            discardOnClose = false
            if discarded {
                clearViews()
            } else {
                saveButtons()
            }
            closeScreenTools()
            removePanel()
            state.recording = nil
            isTyping = false
            undoStack = []
            editorWindow?.isHidden = true
            editorWindow?.windowScene = nil
            editorWindow?.rootViewController = nil
            // menu still holds this object until next responder hit test
            editorWindow = nil
            previousWindow?.makeKeyAndVisible()
            focusedControl = nil
            Toast.showHint(title: discarded
                ? NSLocalizedString("hint.keymapDiscarded", tableName: "Playtools",
                                    value: "Changes Discarded", comment: "")
                : NSLocalizedString("hint.keymapSaved", tableName: "Playtools",
                                    value: "Keymap Saved", comment: ""))
        } else {
            previousWindow = screen.keyWindow
            editorWindow = initWindow()
            editorWindow?.makeKeyAndVisible()
            showButtons()
            installPanel()
            focusedControl = nil
            insertionPoint = nil
            undoStack = []
            refreshState()
            refreshScreenTools()
        }
        lock.unlock()
    }

    var editorMode: Bool { !(editorWindow?.isHidden ?? true)}

    // Called from the panel's own buttons: close on the next turn of the run loop, so the panel
    // isn't torn down while its button is still handling the click
    public func saveAndClose() {
        DispatchQueue.main.async {
            ModeAutomaton.onCmdK()
        }
    }

    public func discardAndClose() {
        DispatchQueue.main.async {
            self.discardOnClose = true
            ModeAutomaton.onCmdK()
        }
    }

    private func installPanel() {
        guard let window = editorWindow else { return }

        let host = UIHostingController(rootView: EditorFloatingPanel(state: state))
        host.view.backgroundColor = .clear
        let container = EditorPanelContainer(frame: panelFrame(in: window.bounds, collapsed: state.collapsed))
        host.view.frame = container.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(host.view)
        container.onMoved = { origin in
            UserDefaults.standard.set([origin.x, origin.y], forKey: EditorController.panelOriginKey)
        }
        window.addSubview(container)
        panelHost = host
        panelContainer = container

        collapseObserver = state.$collapsed.dropFirst().sink { [weak self] collapsed in
            guard let self = self, let container = self.panelContainer, let window = self.editorWindow else { return }
            var frame = container.frame
            frame.size.height = self.panelHeight(in: window.bounds, collapsed: collapsed)
            container.frame = frame
            container.clampToSuperview()
        }
    }

    private func removePanel() {
        collapseObserver = nil
        let host = panelHost
        panelContainer?.removeFromSuperview()
        panelContainer = nil
        panelHost = nil
        // Release the hosting controller after the current event is done with it
        DispatchQueue.main.async { _ = host }
    }

    private func panelHeight(in bounds: CGRect, collapsed: Bool) -> CGFloat {
        collapsed ? EditorFloatingPanel.headerHeight : min(bounds.height - 32, 640)
    }

    /// Where the panel was last left, or the top right corner
    private func panelFrame(in bounds: CGRect, collapsed: Bool) -> CGRect {
        let size = CGSize(width: EditorController.panelWidth, height: panelHeight(in: bounds, collapsed: collapsed))
        var origin = CGPoint(x: bounds.width - size.width - 16, y: 16)
        if let saved = UserDefaults.standard.array(forKey: EditorController.panelOriginKey) as? [CGFloat],
           saved.count == 2 {
            origin = CGPoint(x: saved[0], y: saved[1])
        }
        origin.x = min(max(origin.x, 0), max(bounds.width - size.width, 0))
        origin.y = min(max(origin.y, 0), max(bounds.height - EditorFloatingPanel.headerHeight, 0))
        return CGRect(origin: origin, size: size)
    }

    // MARK: - Panel state

    func refreshState() {
        let name = keymap.currentKeymapName
        state.keymapNames = keymap.keymapNames
        state.currentKeymap = name
        state.launchKeymap = keymap.launchKeymapName
        state.switchKey = KeymapBindings.shared.switchKey(for: name)
        state.holdKey = KeymapBindings.shared.holdKey(for: name)
        state.canUndo = !undoStack.isEmpty
        state.selection = selectionInfo()
        state.inGameLabels = InGameLabels.enabled
        state.detectionEnabled = KeymapBindings.shared.detectionEnabled
        state.showDetectionStatus = KeymapBindings.shared.showDetectionStatus
        let detectors = KeymapBindings.shared.detectors
        if detectors != state.detectors {
            state.detectors = detectors
        }
        state.pointer = KeymapBindings.shared.pointer
        state.defaultPointerHoldKey = PlaySettings.shared.cursorPeekKey as String
        state.hasSnapshot = FileManager.default.fileExists(atPath: EditorController.snapshotURL(for: name).path)
    }

    private func selectionInfo() -> EditorSelection? {
        guard var info = baseSelectionInfo() else { return nil }
        let display = focusedControl?.display
        info.label = display?.label ?? false
        info.labelInGame = display?.inGame ?? false
        info.activeWhen = focusedControl?.activeWhen
        return info
    }

    private func baseSelectionInfo() -> EditorSelection? {
        var control = focusedControl
        var focusedDirection: Int?
        // A joystick direction or a drag button's key is a child: describe its parent
        if let child = control as? ChildButtonModel {
            if let stick = child.parent.button.model as? JoystickModel {
                focusedDirection = stick.joystickButtons.firstIndex { $0 === child }
            }
            control = child.parent.button.model
        }
        guard let control = control else { return nil }

        switch control {
        case let model as ButtonModel:
            return EditorSelection(kind: .button, keyName: model.data.keyName,
                                   behavior: model.data.behavior, size: model.data.transform.size)
        case let model as JoystickModel:
            return EditorSelection(kind: .joystick, keyName: model.data.keyName,
                                   size: model.data.transform.size, joystickMode: model.data.mode ?? .FIXED,
                                   joystickKeys: model.joystickButtons.map { $0.data.keyName },
                                   focusedDirection: focusedDirection)
        case let model as DraggableButtonModel:
            return EditorSelection(kind: .dragButton, keyName: model.data.keyName,
                                   dragKey: model.childButton?.data.keyName, size: model.data.transform.size)
        case let model as TextLabelModel:
            return EditorSelection(kind: .text, keyName: "", size: model.data.transform.size, text: model.data.text)
        case let model as MouseAreaModel:
            return EditorSelection(kind: .camera, keyName: model.data.keyName, size: model.data.transform.size,
                                   cameraSensitivity: model.data.sensitivity,
                                   gameSensitivity: CGFloat(PlaySettings.shared.sensitivity * 100))
        default:
            return nil
        }
    }

    // MARK: - Undo

    /// Saves the current layout so the next change can be undone
    func recordUndo() {
        undoStack.append(currentData())
        if undoStack.count > 50 {
            undoStack.removeFirst()
        }
        state.canUndo = true
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        clearViews()
        showButtons(previous)
        focusedControl = nil
        for cntrl in controls {
            cntrl.focus(false)
        }
        refreshState()
    }

    // MARK: - Editing the selection

    public func setKey(_ code: Int) {
        guard editorMode else { return }
        if let target = state.recording {
            finishRecording(target, key: KeyCodeNames.keyCodes[code] ?? "Btn")
            return
        }
        guard focusedControl != nil else { return }
        recordUndo()
        focusedControl?.setKey(code: code)
        refreshState()
    }

    public func setKey(_ name: String) {
        guard editorMode else { return }
        if let target = state.recording {
            finishRecording(target, key: name)
            return
        }
        if name != "Mouse" || focusedControl is MouseAreaModel
            || focusedControl is JoystickModel
            || focusedControl is DraggableButtonModel {
            guard focusedControl != nil else { return }
            recordUndo()
            focusedControl?.setKey(name: name)
            refreshState()
        }
    }

    public func removeControl() {
        controls = controls.filter { $0 !== focusedControl }
        focusedControl?.remove()
    }

    func deleteSelected() {
        guard focusedControl != nil else { return }
        recordUndo()
        // Deleting a joystick direction or drag key deletes the whole element
        if let child = focusedControl as? ChildButtonModel, let parent = child.parent.button.model {
            focusedControl = parent
        }
        removeControl()
        focusedControl = nil
        refreshState()
    }

    func resizeSelected(down: Bool) {
        guard focusedControl != nil else { return }
        recordUndo()
        focusedControl?.resize(down: down)
        refreshState()
    }

    func setSize(_ size: CGFloat) {
        focusedControl?.setSize(size)
        refreshState()
    }

    func setBehavior(_ kind: ButtonBehavior.Kind) {
        guard let model = focusedControl as? ButtonModel else { return }
        recordUndo()
        model.setBehavior(kind == .hold ? nil : ButtonBehavior(kind: kind, direction: model.data.behavior?.direction))
        refreshState()
    }

    func cycleBehavior() {
        guard let model = focusedControl as? ButtonModel else {
            Toast.showHint(title: "Select a button first")
            return
        }
        recordUndo()
        model.cycleBehavior()
        refreshState()
    }

    func setSwipeDirection(_ direction: Int) {
        guard let model = focusedControl as? ButtonModel else { return }
        recordUndo()
        model.setBehavior(ButtonBehavior(kind: .swipe, direction: direction))
        refreshState()
    }

    func rotateSwipe() {
        guard let model = focusedControl as? ButtonModel else {
            Toast.showHint(title: "Select a button first")
            return
        }
        recordUndo()
        model.rotateSwipe()
        refreshState()
    }

    func setJoystickMode(_ mode: JoystickMode) {
        var control = focusedControl
        if let child = control as? ChildButtonModel {
            control = child.parent.button.model
        }
        guard let stick = control as? JoystickModel else { return }
        recordUndo()
        stick.setJoystickMode(mode: mode)
        refreshState()
    }

    // MARK: - Adding elements

    func add(_ kind: EditorAddKind) {
        guard editorMode else { return }
        let point = insertionPoint ?? CGPoint(x: screen.width / 2, y: screen.height / 2)
        // A text label asks for its text first, and is added (and undoable) once it has one
        if kind == .text {
            addTextLabel(point)
            return
        }
        recordUndo()
        switch kind {
        case .button:
            addLMB(point)
        case .swipe:
            addLMB(point)
            (focusedControl as? ButtonModel)?.setBehavior(ButtonBehavior(kind: .swipe, direction: 0))
        case .joystick:
            addJoystick(point)
        case .camera:
            addMouseArea(point)
        case .dragButton:
            addDraggableButton(point, GCKeyCode.keyQ.rawValue)
        case .text:
            break
        }
        refreshState()
        Toast.showHint(title: NSLocalizedString("hint.pressKeyToBind", tableName: "Playtools",
                                                value: "Press a key to bind it", comment: ""))
    }

    public func addJoystick(_ center: CGPoint) {
        if editorMode {
            addControlToView(control: JoystickModel(data: Joystick(
                upKeyCode: GCKeyCode.keyW.rawValue,
                rightKeyCode: GCKeyCode.keyD.rawValue,
                downKeyCode: GCKeyCode.keyS.rawValue,
                leftKeyCode: GCKeyCode.keyA.rawValue,
                keyName: "Keyboard",
                transform: KeyModelTransform(
                    size: 20, xCoord: center.x.relativeX, yCoord: center.y.relativeY
                ),
                mode: .FIXED
            )))
        }
    }

    private func addButton(keyCode: Int, point: CGPoint) {
        if editorMode {
            addControlToView(control: ButtonModel(data: Button(
                keyCode: keyCode,
                keyName: KeyCodeNames.keyCodes[keyCode] ?? "Btn",
                transform: KeyModelTransform(
                    size: 5, xCoord: point.x.relativeX, yCoord: point.y.relativeY
                )
            )))
        }
    }

    public func addButton(_ toPoint: CGPoint) {
        self.addLMB(toPoint)
    }

    public func addLMB(_ toPoint: CGPoint) {
        self.addButton(keyCode: -1, point: toPoint)
    }

    public func addMouseJoystick(_ center: CGPoint) {
        if editorMode {
            addControlToView(
                control: JoystickModel(
                    data: Joystick(
                        upKeyCode: GCKeyCode.keyW.rawValue,
                        rightKeyCode: GCKeyCode.keyD.rawValue,
                        downKeyCode: GCKeyCode.keyS.rawValue,
                        leftKeyCode: GCKeyCode.keyA.rawValue,
                        keyName: "Mouse",
                        transform: KeyModelTransform(
                            size: 20, xCoord: center.x.relativeX, yCoord: center.y.relativeY
                        ),
                        mode: .FIXED
                    )
                )
            )
        }
    }

    public func addMouseArea(_ center: CGPoint) {
        if editorMode {
            addControlToView(control: MouseAreaModel(data: MouseArea(
                keyName: "Mouse",
                transform: KeyModelTransform(
                    size: 25, xCoord: center.x.relativeX, yCoord: center.y.relativeY
                )
            )))
        }
    }

    public func addDraggableButton(_ center: CGPoint, _ keyCode: Int) {
        if editorMode {
            addControlToView(control: DraggableButtonModel(data: Button(
                keyCode: keyCode,
                keyName: "Mouse",
                transform: KeyModelTransform(
                    size: 15, xCoord: center.x.relativeX, yCoord: center.y.relativeY
                )
            )))
        }
    }

    /// Asks for the text, then adds a text label shown in the editor and while playing
    private func addTextLabel(_ point: CGPoint) {
        promptName(title: "New Text Label", initial: "", action: "Add", cleanName: false) { text in
            self.recordUndo()
            self.addControlToView(control: TextLabelModel(data: TextLabel(
                text: text,
                transform: KeyModelTransform(size: 3, xCoord: point.x.relativeX, yCoord: point.y.relativeY),
                display: ElementDisplay(label: true, inGame: true))))
            self.refreshState()
        }
    }

    func promptEditText() {
        guard let label = focusedControl as? TextLabelModel else { return }
        promptName(title: "Edit Text", initial: label.data.text, action: "Save", cleanName: false) { text in
            self.recordUndo()
            label.setText(text)
            self.refreshState()
        }
    }

    func setActiveWhen(_ id: String?) {
        guard let control = focusedControl else { return }
        recordUndo()
        control.setActiveWhen(id)
        refreshState()
    }

    // MARK: - Showing and saving elements

    func showButtons(_ data: KeymappingData = keymap.currentKeymap) {
        InGameLabels.shared.hide()
        shownLayoutAspect = data.layoutAspect
        for button in data.draggableButtonModels {
            let ctrl = DraggableButtonModel(data: button)
            addControlToView(control: ctrl)
        }
        for joystick in data.joystickModel {
            let ctrl = JoystickModel(data: joystick)
            addControlToView(control: ctrl)
        }
        for mouse in data.mouseAreaModel {
            let ctrl =
                MouseAreaModel(data: mouse)
            addControlToView(control: ctrl)
        }
        for button in data.buttonModels {
            let ctrl = ButtonModel(data: button)
            addControlToView(control: ctrl)
        }
        for label in data.labelModels ?? [] {
            addControlToView(control: TextLabelModel(data: label))
        }
    }

    /// The layout as it is on screen now
    func currentData() -> KeymappingData {
        var keymapData = KeymappingData(bundleIdentifier: keymap.bundleIdentifier)
        keymapData.layoutAspect = shownLayoutAspect
        controls.forEach {
            switch $0 {
            case let model as JoystickModel:
                keymapData.joystickModel.append(model.save())
            // subclasses must be checked first
            case let model as DraggableButtonModel:
                keymapData.draggableButtonModels.append(model.save())
            case let model as MouseAreaModel:
                keymapData.mouseAreaModel.append(model.save())
            case let model as TextLabelModel:
                keymapData.labelModels = (keymapData.labelModels ?? []) + [model.save()]
            case let model as ButtonModel:
                keymapData.buttonModels.append(model.save())
            default:
                break
            }
        }
        return keymapData
    }

    func saveButtons() {
        keymap.currentKeymap = currentData()
        clearViews()
    }

    private func clearViews() {
        controls = []
        view.subviews.forEach { $0.removeFromSuperview() }
    }

    func updateEditorText(_ str: String) {
        view.label?.text = str
    }
}

// MARK: - Keymaps and their keys

extension EditorController {
    func selectKeymap(_ name: String) {
        guard name != keymap.currentKeymapName else { return }
        keymap.currentKeymap = currentData()
        guard keymap.select(name: name) else { return }
        KeymapBindings.shared.cancelDeferredSwitch()
        reloadKeymap()
    }

    func promptNewKeymap(copyingCurrent: Bool) {
        let title = copyingCurrent ? "Duplicate Keymap" : "New Keymap"
        let suggestion = copyingCurrent ? keymap.currentKeymapName + " copy" : "combat"
        promptName(title: title, initial: suggestion, action: "Create") { name in
            let current = self.currentData()
            keymap.currentKeymap = current
            guard keymap.createKeymap(name: name, contents: copyingCurrent ? current : nil) else {
                Toast.showHint(title: "A keymap named “\(name)” already exists")
                return
            }
            keymap.select(name: name)
            KeymapBindings.shared.cancelDeferredSwitch()
            self.reloadKeymap()
        }
    }

    func promptRenameKeymap() {
        let oldName = keymap.currentKeymapName
        promptName(title: "Rename Keymap", initial: oldName, action: "Rename") { name in
            guard name != oldName else { return }
            keymap.currentKeymap = self.currentData()
            guard keymap.renameKeymap(from: oldName, to: name) else {
                Toast.showHint(title: "A keymap named “\(name)” already exists")
                return
            }
            KeymapBindings.shared.renameKeymap(from: oldName, to: name)
            EditorController.moveSnapshot(from: oldName, to: name)
            keymap.select(name: name)
            self.refreshState()
        }
    }

    func deleteCurrentKeymap() {
        let name = keymap.currentKeymapName
        guard keymap.deleteKeymap(name: name) else { return }
        KeymapBindings.shared.removeKeymap(name)
        EditorController.removeSnapshotFile(for: name)
        keymap.select(name: keymap.keymapNames[0])
        reloadKeymap()
        Toast.showHint(title: "Deleted “\(name)”")
    }

    func makeCurrentKeymapLaunchDefault() {
        keymap.makeLaunchKeymap(name: keymap.currentKeymapName)
        refreshState()
    }

    func startRecording(_ target: KeymapBindings.CaptureTarget) {
        state.recording = target
    }

    func stopRecording() {
        state.recording = nil
    }

    func clearBinding(_ target: KeymapBindings.CaptureTarget) {
        KeymapBindings.shared.clear(target, for: keymap.currentKeymapName)
        refreshState()
    }

    fileprivate func finishRecording(_ target: KeymapBindings.CaptureTarget, key: String) {
        state.recording = nil
        if key == "Esc" {
            return
        }
        if let error = KeymapBindings.shared.assign(target, key: key, to: keymap.currentKeymapName) {
            Toast.showHint(title: error)
        }
        refreshState()
    }

    private func reloadKeymap() {
        clearViews()
        showButtons()
        focusedControl = nil
        for cntrl in controls {
            cntrl.focus(false)
        }
        undoStack = []
        refreshState()
        refreshScreenTools()
    }

    /// Asks for a name or text. `cleanName` makes it usable as a file name, for keymaps.
    func promptName(title: String, initial: String, action: String, cleanName: Bool = true,
                    completion: @escaping (String) -> Void) {
        guard let root = editorWindow?.rootViewController else { return }
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = initial
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
            self.isTyping = false
        })
        alert.addAction(UIAlertAction(title: action, style: .default) { _ in
            self.isTyping = false
            let raw = alert.textFields?.first?.text ?? ""
            var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanName {
                // Keymap names are file names
                name = name.replacingOccurrences(of: "/", with: "-")
                    .replacingOccurrences(of: ":", with: "-")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            }
            if !name.isEmpty {
                completion(name)
            }
        })
        isTyping = true
        root.present(alert, animated: true)
    }
}

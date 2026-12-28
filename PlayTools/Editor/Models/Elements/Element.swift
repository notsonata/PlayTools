import GameController

// Data structure definition should match those in
// https://github.com/PlayCover/PlayCover/blob/develop/PlayCover/Model/Keymapping.swift
struct KeyModelTransform: Codable {
    var size: CGFloat
    var xCoord: CGFloat
    var yCoord: CGFloat
    /// The edge or centre the element keeps its distance to when the window's shape changes.
    /// Missing means worked out from the position (see LayoutFit).
    var horizontalAnchor: LayoutFit.Horizontal?
    var verticalAnchor: LayoutFit.Vertical?
}

extension KeyModelTransform {
    enum CodingKeys: String, CodingKey {
        case size, xCoord, yCoord, horizontalAnchor, verticalAnchor
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        size = try container.decode(CGFloat.self, forKey: .size)
        xCoord = try container.decode(CGFloat.self, forKey: .xCoord)
        yCoord = try container.decode(CGFloat.self, forKey: .yCoord)
        // An anchor this version doesn't know is worked out from the position instead
        horizontalAnchor = try? container.decodeIfPresent(LayoutFit.Horizontal.self, forKey: .horizontalAnchor)
        verticalAnchor = try? container.decodeIfPresent(LayoutFit.Vertical.self, forKey: .verticalAnchor)
    }
}

protocol BaseElement: Codable {
    var keyName: String { get set }
    var transform: KeyModelTransform { get set }
    /// How the element is shown. Missing means a circle in the editor and nothing while playing.
    var display: ElementDisplay? { get set }
    /// Screen detector that must be on screen for this element to work and show its label.
    /// Missing means always.
    var activeWhen: String? { get set }
}

/// Text on screen that does nothing else, for notes like "dodge" next to a game button
struct TextLabel: BaseElement {
    var keyName = "Label"
    var text: String
    var transform: KeyModelTransform
    var display: ElementDisplay?
    var activeWhen: String?
}

struct ElementDisplay: Codable, Equatable {
    /// In the editor: a small dot with the key name under it, instead of a filled circle
    var label: Bool
    /// While playing (editor closed): the key name is shown on screen
    var inGame: Bool

    init(label: Bool, inGame: Bool) {
        self.label = label
        self.inGame = inGame
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.decodeIfPresent(Bool.self, forKey: .label) ?? false
        inGame = try container.decodeIfPresent(Bool.self, forKey: .inGame) ?? false
    }
}

// controller buttons are indexed with names
struct Button: BaseElement {
    var keyCode: Int
    var keyName: String
    var transform: KeyModelTransform
    /// What a press does. Missing means hold, which is how every keymap before this worked.
    var behavior: ButtonBehavior?
    var display: ElementDisplay?
    var activeWhen: String?
}

struct ButtonBehavior: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        /// Touch while the key is held
        case hold
        /// One quick tap per press, however long the key is held
        case tap
        /// Two quick taps per press
        case doubleTap
        /// First press touches, second press lets go
        case toggle
        /// Taps repeatedly while the key is held
        case turbo
        /// Swipes from the button in `direction`
        case swipe

        // A keymap from a newer version with an unknown kind still loads, as hold
        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Kind(rawValue: raw) ?? .hold
        }
    }

    static let arrows = ["↑", "↗", "→", "↘", "↓", "↙", "←", "↖"]

    var kind: Kind
    /// Swipe direction in 45° steps clockwise from up: 0 up, 2 right, 4 down, 6 left
    var direction: Int?

    var swipeDirection: Int { ((direction ?? 0) % 8 + 8) % 8 }

    /// Short label for the editor, after the key name
    var label: String {
        switch kind {
        case .hold: return ""
        case .tap: return "tap"
        case .doubleTap: return "2×"
        case .toggle: return "toggle"
        case .turbo: return "turbo"
        case .swipe: return ButtonBehavior.arrows[swipeDirection]
        }
    }
}

enum JoystickMode: Int, Codable {
    case FIXED
    case FLOATING
}

struct Joystick: BaseElement {
    static let defaultMode = JoystickMode.FIXED
    var upKeyCode: Int
    var rightKeyCode: Int
    var downKeyCode: Int
    var leftKeyCode: Int
    var keyName: String = "Keyboard"
    var transform: KeyModelTransform
    var mode: JoystickMode?
    var display: ElementDisplay?
    var activeWhen: String?
}

struct MouseArea: BaseElement {
    var keyName: String
    var transform: KeyModelTransform
    /// Mouse sensitivity for this camera, 1 to 100 like the game setting. Missing uses the game setting.
    var sensitivity: CGFloat?
    var display: ElementDisplay?
    var activeWhen: String?
    init(transform: KeyModelTransform) {
        self.transform = transform
        self.keyName = "Mouse"
    }
    init(keyName: String, transform: KeyModelTransform) {
        self.transform = transform
        self.keyName = keyName
    }
}

// This is currently not stored
// Prepare to add swipe mapping
// Swipe mapping starts from a user-defined pos,
// and move to a user-defined pos (polar coordinate system defined by size and angle)
// and end.
struct Swipe: BaseElement {
    var keyName: String
    var transform: KeyModelTransform
    // [0, 2 * PI)
    var angle: CGFloat
    var display: ElementDisplay?
    var activeWhen: String?
}

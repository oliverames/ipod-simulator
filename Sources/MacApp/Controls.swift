import SwiftUI

/// Everything the iPod and its window can be told to do.
enum Action: String, CaseIterable, Identifiable {
    case scrollUp, scrollDown, select, menu, mainMenu, play, previous, next, volume, hold, reset, pause, controls
    var id: String { rawValue }
}

/// One row of the table that makes the menus, the shortcuts, the tooltips, the
/// introduction and the Controls window. Change a control here and all follow.
struct Control: Identifiable {
    struct Key {
        let label: String
        /// Key codes, for keys that act as buttons and can be held.
        var codes: [UInt16] = []
        var equivalent: KeyEquivalent?, modifiers: EventModifiers = []
    }
    enum Group: String, CaseIterable { case move = "Getting around", music = "Music", device = "The iPod itself" }

    let action: Action, group: Group, title: String, symbol: String
    var keys: [Key] = []
    var trackpad: String?, mouse: String?, note: String?
    /// The other mouse buttons, by number.
    var mouseButton: Int?
    var id: Action { action }

    static let all: [Control] = [
        Control(action: .scrollUp, group: .move, title: "Scroll Up", symbol: "arrow.up",
                keys: [Key(label: "\u{2191}", codes: [126], equivalent: .upArrow)], trackpad: "Two fingers", mouse: "Turn the wheel", note: "Hold the key to keep going."),
        Control(action: .scrollDown, group: .move, title: "Scroll Down", symbol: "arrow.down",
                keys: [Key(label: "\u{2193}", codes: [125], equivalent: .downArrow)], trackpad: "Two fingers", mouse: "Turn the wheel"),
        Control(action: .select, group: .move, title: "Select", symbol: "circle.inset.filled",
                keys: [Key(label: "Return", codes: [36, 76], equivalent: .return)], trackpad: "Click, or swipe left", mouse: "Click"),
        Control(action: .menu, group: .move, title: "Menu", symbol: "chevron.backward",
                keys: [Key(label: "Esc", codes: [53], equivalent: .escape), Key(label: "Delete", codes: [51])],
                trackpad: "Two-finger click, or swipe right", mouse: "Right click", note: "Goes back one screen.", mouseButton: 1),
        Control(action: .mainMenu, group: .move, title: "Main Menu", symbol: "house",
                keys: [Key(label: "\u{21E7}Esc", equivalent: .escape, modifiers: .shift)], trackpad: "Hold a two-finger click", mouse: "Hold right click", note: "Or hold Esc."),
        Control(action: .play, group: .music, title: "Play/Pause", symbol: "playpause",
                keys: [Key(label: "Space", codes: [49], equivalent: .space)], trackpad: "Use the key", mouse: "Middle click", mouseButton: 2),
        Control(action: .previous, group: .music, title: "Previous", symbol: "backward.end",
                keys: [Key(label: "\u{2190}", codes: [123], equivalent: .leftArrow)], trackpad: "Use the key", mouse: "Back button", note: "Hold to rewind.", mouseButton: 3),
        Control(action: .next, group: .music, title: "Next", symbol: "forward.end",
                keys: [Key(label: "\u{2192}", codes: [124], equivalent: .rightArrow)], trackpad: "Use the key", mouse: "Forward button", note: "Hold to fast forward.", mouseButton: 4),
        Control(action: .volume, group: .music, title: "Volume", symbol: "speaker.wave.2",
                keys: [Key(label: "\u{2191} \u{2193}")], trackpad: "Two fingers", mouse: "Turn the wheel", note: "While Now Playing is on the iPod\u{2019}s screen."),
        Control(action: .hold, group: .device, title: "Hold", symbol: "lock",
                keys: [Key(label: "\u{2318}L", equivalent: "l", modifiers: .command)], note: "Locks the controls, like the switch on top."),
        Control(action: .reset, group: .device, title: "Reset", symbol: "arrow.clockwise",
                keys: [Key(label: "\u{2303}\u{2318}R", equivalent: "r", modifiers: [.command, .control])], note: "Holds Menu and Select until the iPod restarts."),
        Control(action: .pause, group: .device, title: "Pause", symbol: "pause",
                keys: [Key(label: "\u{2303}\u{2318}P", equivalent: "p", modifiers: [.command, .control])], note: "Freezes the whole iPod, not just the music."),
        Control(action: .controls, group: .device, title: "Controls", symbol: "keyboard",
                keys: [Key(label: "\u{2318}/", equivalent: "/", modifiers: .command)], note: "Shows this list."),
    ]
    static func of(_ a: Action) -> Control { all.first { $0.action == a }! }
    static let byKey: [UInt16: Action] = Dictionary(all.flatMap { c in c.keys.flatMap { $0.codes.map { ($0, c.action) } } }, uniquingKeysWith: { a, _ in a })
    static let byButton: [Int: Action] = Dictionary(all.compactMap { c in c.mouseButton.map { ($0, c.action) } }, uniquingKeysWith: { a, _ in a })

    var tooltip: String { keys.first.map { "\(title) (\($0.label))" } ?? title }
    var keyText: String { keys.isEmpty ? "" : keys.map(\.label).joined(separator: " or ") }
}

/// The introduction and the small tips: which were shown, and which come next.
@MainActor @Observable
final class Hints {
    static let shared = Hints()
    enum Tip: String, CaseIterable {
        case scroll, back, volume, hold, music, resume
        var text: String {
            switch self {
            case .scroll: "Scroll with two fingers, the mouse wheel, or \(Control.of(.scrollUp).keyText) and \(Control.of(.scrollDown).keyText)."
            case .back: "Go back with \(Control.of(.menu).keyText), or a right click. Hold it for the main menu."
            case .volume: "On Now Playing, scrolling changes the volume. Press \(Control.of(.play).keyText) to pause."
            case .hold: "\(Control.of(.hold).keyText) turns on Hold, so stray keys do nothing."
            case .music: "This iPod is empty. Choose folders with music, movies or photos in its settings."
            case .resume: "This iPod continues where you left it. Closing its window puts it away again."
            }
        }
        var symbol: String {
            switch self {
            case .scroll: "arrow.up.arrow.down"; case .back: Control.of(.menu).symbol; case .volume: Control.of(.volume).symbol
            case .hold: Control.of(.hold).symbol; case .music: "music.note"; case .resume: "clock.arrow.circlepath"
            }
        }
    }

    private(set) var tip: Tip?
    private(set) var owner: UUID?
    var introducing: UUID?
    private let d = UserDefaults.standard
    private var counts: [Action: Int] = [:]

    var enabled: Bool { didSet { d.set(!enabled, forKey: "tipsOff"); if !enabled { tip = nil } } }
    private(set) var introduced: Bool { didSet { d.set(introduced, forKey: "introduced") } }
    private var seen: Set<String> { didSet { d.set(Array(seen), forKey: "tipsSeen") } }

    private init() {
        enabled = !d.bool(forKey: "tipsOff"); introduced = d.bool(forKey: "introduced")
        seen = Set(d.stringArray(forKey: "tipsSeen") ?? [])
    }

    func finishIntroduction() { introduced = true; introducing = nil }
    func reset() { seen = []; counts = [:]; tip = nil; introduced = false; enabled = true }
    var anySeen: Bool { introduced || !seen.isEmpty }

    func offer(_ t: Tip, _ id: UUID) {
        guard enabled, introducing == nil, tip == nil, !seen.contains(t.rawValue) else { return }
        tip = t; owner = id
        seen.insert(t.rawValue)
    }
    func close() { tip = nil }

    /// Doing what a tip says closes it, and what was done picks the next one.
    func used(_ a: Action, _ id: UUID) {
        counts[a, default: 0] += 1
        switch (tip, a) {
        case (.scroll, .scrollUp), (.scroll, .scrollDown), (.back, .menu), (.back, .mainMenu), (.hold, .hold), (.volume, .play): tip = nil
        default: break
        }
        if a == .select, counts[.select] == 2, counts[.menu] == nil { offer(.back, id) }
        if a == .play { offer(.volume, id) }
        if a == .next || a == .previous { offer(.hold, id) }
    }
}

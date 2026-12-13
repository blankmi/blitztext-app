import AppKit

/// The fn shortcuts: fn plus Shift, Control, Option or Command. Each one starts the mode it
/// is assigned to, a built-in or an own mode. Only Apple keyboards report fn to macOS.
enum FnChord: String, CaseIterable, Identifiable {
    case shift
    case shiftControl
    case control
    case option
    case command

    var id: String { rawValue }

    var flags: NSEvent.ModifierFlags {
        switch self {
        case .shift: return [.function, .shift]
        case .shiftControl: return [.function, .shift, .control]
        case .control: return [.function, .control]
        case .option: return [.function, .option]
        case .command: return [.function, .command]
        }
    }

    var label: String {
        switch self {
        case .shift: return "fn + Shift"
        // In the order that works: fn first would start the fn + Shift mode on the way.
        case .shiftControl: return "Shift + Ctrl + fn"
        case .control: return "fn + Control"
        case .option: return "fn + Option"
        case .command: return "fn + Cmd"
        }
    }

    /// The mode a chord starts until the user assigns it to another one.
    var defaultMode: WorkflowType {
        switch self {
        case .shift: return .tapTalk
        case .shiftControl: return .localTapTalk
        case .control: return .textImprover
        case .option: return .dampfAblassen
        case .command: return .emojiText
        }
    }

    /// The chord for normalized modifier flags (`ShortcutModifiers`).
    init?(flags: NSEvent.ModifierFlags) {
        guard let chord = Self.allCases.first(where: { $0.flags == flags }) else { return nil }
        self = chord
    }
}

/// Which mode each fn chord starts. Settings store only what the user changed
/// (`AppSettings.fnChordModes`): chord raw value → mode raw value, "" for a chord that starts
/// nothing. A chord without an entry starts its default mode.
enum FnChordAssignments {
    static let unassigned = ""

    /// The modes the chords start; unassigned chords and deleted own modes are left out.
    static func resolved(_ overrides: [String: String], modes: [CustomMode]) -> [FnChord: WorkflowType] {
        let known = Set(modes.map(\.id))
        var result: [FnChord: WorkflowType] = [:]
        for chord in FnChord.allCases {
            guard let type = assignedMode(of: chord, overrides) else { continue }
            if let id = type.customModeID, !known.contains(id) { continue }
            result[chord] = type
        }
        return result
    }

    /// The chord that starts `type`, if any. A mode holds at most one chord.
    static func chord(for type: WorkflowType, _ overrides: [String: String], modes: [CustomMode]) -> FnChord? {
        resolved(overrides, modes: modes).first { $0.value == type }?.key
    }

    /// Gives `chord` to `type`, or takes its chord away with nil. The mode's previous chord
    /// and the chord's previous mode are left without one; nothing is swapped silently.
    static func assign(_ chord: FnChord?, to type: WorkflowType, overrides: inout [String: String]) {
        for other in FnChord.allCases where other != chord && assignedMode(of: other, overrides) == type {
            overrides[other.rawValue] = unassigned
        }
        if let chord {
            overrides[chord.rawValue] = type.rawValue
        }
    }

    /// A chord of an own mode that no longer exists starts nothing. It does not go back to
    /// its default mode: the user took it from that mode on purpose.
    static func removeOrphans(_ overrides: inout [String: String], modes: [CustomMode]) {
        let known = Set(modes.map(\.id))
        for chord in FnChord.allCases {
            guard let id = assignedMode(of: chord, overrides)?.customModeID, !known.contains(id) else { continue }
            overrides[chord.rawValue] = unassigned
        }
    }

    private static func assignedMode(of chord: FnChord, _ overrides: [String: String]) -> WorkflowType? {
        guard let raw = overrides[chord.rawValue] else { return chord.defaultMode }
        return raw == unassigned ? nil : WorkflowType(rawValue: raw)
    }
}

/// Turns fn/modifier changes into shortcut presses and releases. Kept apart from
/// `HotkeyService` so the key sequences can be tested without NSEvent monitors.
struct FnChordTracker {
    enum Event: Equatable {
        case down(WorkflowType)
        case up(WorkflowType)
    }

    /// The mode whose chord is currently held.
    private(set) var active: WorkflowType?
    /// Escape ended a dictation while its keys were still held: ignore the keys until fn is
    /// let go, so releasing one of three keys does not start a new dictation.
    private var ignoresHeldKeys = false
    /// The widest chord held that started nothing (unassigned, or its mode has a working own
    /// shortcut). Letting go of some of its keys must not start the shorter chord left held;
    /// adding keys still may. Cleared when fn is let go or held alone.
    private var blockedFlags: NSEvent.ModifierFlags?

    /// `blocked`: modes whose chord does not fire because an own shortcut replaces it.
    /// `suspended`: no chord fires, e.g. while the user records a shortcut.
    mutating func handle(
        _ flags: NSEvent.ModifierFlags,
        chords: [FnChord: WorkflowType],
        blocked: Set<WorkflowType> = [],
        suspended: Bool = false
    ) -> Event? {
        if ignoresHeldKeys {
            guard !flags.contains(.function) else { return nil }
            ignoresHeldKeys = false
        }
        if !flags.contains(.function) || flags == .function {
            blockedFlags = nil
        }

        if let chord = FnChord(flags: flags) {
            guard active == nil, !suspended else { return nil }
            if let previous = blockedFlags, flags.isStrictSubset(of: previous) {
                return nil
            }
            guard let type = chords[chord], !blocked.contains(type) else {
                blockedFlags = blockedFlags.map { $0.union(flags) } ?? flags
                return nil
            }
            active = type
            return .down(type)
        }

        // Keys released
        if let type = active {
            active = nil
            return .up(type)
        }
        return nil
    }

    /// Escape stops the dictation: forget the held chord and ignore the keys until fn is up.
    mutating func escape() {
        ignoresHeldKeys = active != nil
        active = nil
    }

    /// Ends a chord whose key-up was missed (e.g. under secure input); returns its mode.
    mutating func endStale() -> WorkflowType? {
        defer { active = nil }
        return active
    }
}

import AppKit
import XCTest

final class FnChordTests: XCTestCase {
    private let own = CustomMode.new(name: "Antworten", icon: "star", prompt: "Antworte kurz.")
    private var ownType: WorkflowType { .custom(own.id) }

    // MARK: - Assignments

    func testWithoutOverridesEveryChordStartsItsDefaultMode() {
        let chords = FnChordAssignments.resolved([:], modes: [])
        XCTAssertEqual(chords[.shift], .tapTalk)
        XCTAssertEqual(chords[.shiftControl], .localTapTalk)
        XCTAssertEqual(chords[.control], .textImprover)
        XCTAssertEqual(chords[.option], .dampfAblassen)
        XCTAssertEqual(chords[.command], .emojiText)
    }

    func testOwnModeTakesChordFromBuiltInMode() {
        var overrides: [String: String] = [:]
        FnChordAssignments.assign(.command, to: ownType, overrides: &overrides)

        let chords = FnChordAssignments.resolved(overrides, modes: [own])
        XCTAssertEqual(chords[.command], ownType)
        XCTAssertNil(FnChordAssignments.chord(for: .emojiText, overrides, modes: [own]), "Emoji has no chord any more")
        XCTAssertEqual(FnChordAssignments.chord(for: ownType, overrides, modes: [own]), .command)
    }

    func testModeHoldsAtMostOneChord() {
        var overrides: [String: String] = [:]
        FnChordAssignments.assign(.command, to: ownType, overrides: &overrides)
        FnChordAssignments.assign(.option, to: ownType, overrides: &overrides)

        let chords = FnChordAssignments.resolved(overrides, modes: [own])
        XCTAssertNil(chords[.command], "the previous chord is free, not given back to Emoji")
        XCTAssertEqual(chords[.option], ownType)
        XCTAssertNil(FnChordAssignments.chord(for: .dampfAblassen, overrides, modes: [own]))
    }

    func testModeCanHaveNoChord() {
        var overrides: [String: String] = [:]
        FnChordAssignments.assign(nil, to: .tapTalk, overrides: &overrides)

        let chords = FnChordAssignments.resolved(overrides, modes: [])
        XCTAssertNil(chords[.shift])
        XCTAssertNil(FnChordAssignments.chord(for: .tapTalk, overrides, modes: []))
        XCTAssertEqual(chords[.control], .textImprover, "other chords stay")
    }

    func testMovedDefaultOwnerClearedKeepsOriginalChordEmptyAfterReload() throws {
        var overrides: [String: String] = [:]
        FnChordAssignments.assign(.option, to: .emojiText, overrides: &overrides)
        FnChordAssignments.assign(nil, to: .emojiText, overrides: &overrides)

        let reloaded = try JSONDecoder().decode(
            [String: String].self,
            from: JSONEncoder().encode(overrides)
        )
        let chords = FnChordAssignments.resolved(reloaded, modes: [])
        XCTAssertNil(chords[.command], "fn + Cmd must not start Emoji again")
        XCTAssertNil(chords[.option])
        XCTAssertNil(FnChordAssignments.chord(for: .emojiText, reloaded, modes: []))
        XCTAssertNil(FnChordAssignments.chord(for: .dampfAblassen, reloaded, modes: []))
    }

    func testDeletedOwnModeLeavesItsChordUnassigned() {
        var overrides: [String: String] = [:]
        FnChordAssignments.assign(.command, to: ownType, overrides: &overrides)

        XCTAssertNil(FnChordAssignments.resolved(overrides, modes: [])[.command], "orphans never start")
        FnChordAssignments.removeOrphans(&overrides, modes: [])
        XCTAssertEqual(overrides[FnChord.command.rawValue], FnChordAssignments.unassigned)
        XCTAssertNil(FnChordAssignments.resolved(overrides, modes: [])[.command], "not back to Emoji")
    }

    func testRemoveOrphansKeepsExistingModes() {
        var overrides: [String: String] = [:]
        FnChordAssignments.assign(.command, to: ownType, overrides: &overrides)
        FnChordAssignments.removeOrphans(&overrides, modes: [own])
        XCTAssertEqual(FnChordAssignments.resolved(overrides, modes: [own])[.command], ownType)
    }

    // MARK: - Key sequences

    private let defaults = FnChordAssignments.resolved([:], modes: [])

    private func chords(without type: WorkflowType) -> [FnChord: WorkflowType] {
        defaults.filter { $0.value != type }
    }

    func testPressAndRelease() {
        var tracker = FnChordTracker()
        XCTAssertNil(tracker.handle([.function], chords: defaults))
        XCTAssertEqual(tracker.handle([.function, .shift], chords: defaults), .down(.tapTalk))
        XCTAssertNil(tracker.handle([.function, .shift, .control], chords: defaults), "already held")
        XCTAssertEqual(tracker.handle([.function], chords: defaults), .up(.tapTalk))
    }

    func testChordOfOwnModeStartsAndStopsIt() {
        var overrides: [String: String] = [:]
        FnChordAssignments.assign(.command, to: ownType, overrides: &overrides)
        let chords = FnChordAssignments.resolved(overrides, modes: [own])

        var tracker = FnChordTracker()
        XCTAssertEqual(tracker.handle([.function, .command], chords: chords), .down(ownType))
        XCTAssertEqual(tracker.handle([], chords: chords), .up(ownType))
    }

    func testUnassignedChordStartsNothing() {
        var tracker = FnChordTracker()
        let chords = chords(without: .emojiText)
        XCTAssertNil(tracker.handle([.function, .command], chords: chords))
        XCTAssertNil(tracker.handle([], chords: chords))
    }

    func testReleasingKeysOfBlockedChordStartsNoShorterChord() {
        // fn + Shift + Ctrl starts nothing; Shift + Ctrl first, then fn.
        let chords = chords(without: .localTapTalk)
        var releaseCtrl = FnChordTracker()
        XCTAssertNil(releaseCtrl.handle([.function, .shift, .control], chords: chords))
        XCTAssertNil(releaseCtrl.handle([.function, .shift], chords: chords), "must not start Blitztext")
        XCTAssertNil(releaseCtrl.handle([], chords: chords))

        var releaseShift = FnChordTracker()
        XCTAssertNil(releaseShift.handle([.function, .shift, .control], chords: chords))
        XCTAssertNil(releaseShift.handle([.function, .control], chords: chords), "must not start Blitztext+")
    }

    func testChordReplacedByOwnShortcutBlocksTheSameWay() {
        var tracker = FnChordTracker()
        XCTAssertNil(tracker.handle([.function, .shift, .control], chords: defaults, blocked: [.localTapTalk]))
        XCTAssertNil(tracker.handle([.function, .shift], chords: defaults, blocked: [.localTapTalk]))
    }

    func testFreshPressAfterFnUpOrFnAlone() {
        let chords = chords(without: .localTapTalk)
        var afterUp = FnChordTracker()
        _ = afterUp.handle([.function, .shift, .control], chords: chords)
        _ = afterUp.handle([], chords: chords)
        XCTAssertEqual(afterUp.handle([.function, .shift], chords: chords), .down(.tapTalk))

        var afterFnAlone = FnChordTracker()
        _ = afterFnAlone.handle([.function, .shift, .control], chords: chords)
        XCTAssertNil(afterFnAlone.handle([.function], chords: chords))
        XCTAssertEqual(afterFnAlone.handle([.function, .shift], chords: chords), .down(.tapTalk))
    }

    func testAddingKeyToBlockedChordStartsLongerChord() {
        // Blitztext has no chord: fn, Shift, Ctrl in that order still starts Lokal.
        let chords = chords(without: .tapTalk)
        var tracker = FnChordTracker()
        XCTAssertNil(tracker.handle([.function], chords: chords))
        XCTAssertNil(tracker.handle([.function, .shift], chords: chords))
        XCTAssertEqual(tracker.handle([.function, .shift, .control], chords: chords), .down(.localTapTalk))
        XCTAssertEqual(tracker.handle([], chords: chords), .up(.localTapTalk))
    }

    func testSuspendedStartsNothing() {
        var tracker = FnChordTracker()
        XCTAssertNil(tracker.handle([.function, .shift], chords: defaults, suspended: true))
    }

    func testEscapeIgnoresHeldKeysUntilFnIsUp() {
        var tracker = FnChordTracker()
        XCTAssertEqual(tracker.handle([.function, .shift, .control], chords: defaults), .down(.localTapTalk))
        tracker.escape()
        XCTAssertNil(tracker.handle([.function, .shift], chords: defaults))
        XCTAssertNil(tracker.handle([], chords: defaults), "no second release")
        XCTAssertEqual(tracker.handle([.function, .shift], chords: defaults), .down(.tapTalk))
    }

    func testEndStaleReturnsHeldMode() {
        var tracker = FnChordTracker()
        _ = tracker.handle([.function, .option], chords: defaults)
        XCTAssertEqual(tracker.endStale(), .dampfAblassen)
        XCTAssertNil(tracker.active)
    }
}

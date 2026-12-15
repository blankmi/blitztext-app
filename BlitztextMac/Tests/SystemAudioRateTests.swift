import XCTest

final class SystemAudioRateTests: XCTestCase {
    func testHeadsetInCallModeUsesTheDeviceRate() {
        XCTAssertEqual(SystemAudioPace.effectiveRate(stream: 48_000, device: 24_000), 24_000)
    }

    func testMatchingRateStays() {
        XCTAssertEqual(SystemAudioPace.effectiveRate(stream: 48_000, device: 48_000), 48_000)
    }

    func testOtherMismatchesKeepTheStreamRate() {
        XCTAssertEqual(SystemAudioPace.effectiveRate(stream: 48_000, device: 44_100), 48_000)
        XCTAssertEqual(SystemAudioPace.effectiveRate(stream: 48_000, device: 16_000), 48_000)
        XCTAssertEqual(SystemAudioPace.effectiveRate(stream: 96_000, device: 48_000), 96_000)
        XCTAssertEqual(SystemAudioPace.effectiveRate(stream: 24_000, device: 48_000), 24_000)
        XCTAssertEqual(SystemAudioPace.effectiveRate(stream: 48_000, device: nil), 48_000)
        XCTAssertEqual(SystemAudioPace.effectiveRate(stream: 48_000, device: 0), 48_000)
    }

    /// 30 s on a headset written at half length; the silence filled in later is not counted.
    func testHalfSpeedSegmentIsAMismatch() {
        XCTAssertTrue(SystemAudioPace.mismatch(written: 15, active: 30))
        XCTAssertTrue(SystemAudioPace.mismatch(written: 60, active: 30))
    }

    /// Correct pace; a restart gap lies between segments, not inside one.
    func testCorrectPaceIsNoMismatch() {
        XCTAssertFalse(SystemAudioPace.mismatch(written: 29.98, active: 30))
        XCTAssertFalse(SystemAudioPace.mismatch(written: 133.9, active: 134))
    }

    func testShortSegmentIsNotJudged() {
        XCTAssertFalse(SystemAudioPace.mismatch(written: 1, active: 4))
    }
}

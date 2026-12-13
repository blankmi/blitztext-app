import XCTest

final class MeetingSpeechModelTests: XCTestCase {
    // MARK: Cohere word times

    func testSilenceGivesNoWords() throws {
        let words = try MeetingWordTimes.cohereWords(text: "  ", timings: nil, cappedWindows: 0, alignmentError: nil)
        XCTAssertEqual(words, [])
    }

    func testBlankTextWithCappedWindowFails() {
        XCTAssertThrowsError(try MeetingWordTimes.cohereWords(text: "", timings: nil, cappedWindows: 1, alignmentError: nil))
    }

    func testBlankTextWithAlignmentErrorFails() {
        XCTAssertThrowsError(try MeetingWordTimes.cohereWords(text: " ", timings: [], cappedWindows: 0, alignmentError: "window 0: too few frames"))
    }

    func testCompleteTimesBecomeWords() throws {
        let words = try MeetingWordTimes.cohereWords(
            text: "Guten Morgen, alle. – Los geht's",
            timings: [("Guten", 0.0, 0.4), ("Morgen,", 0.45, 0.9), ("alle.", 1.0, 1.3), ("Los", 2.0, 2.2), ("geht's", 2.25, 2.6)],
            cappedWindows: 0,
            alignmentError: nil
        )
        XCTAssertEqual(words.map(\.text), ["Guten", "Morgen,", "alle.", "Los", "geht's"])
        XCTAssertEqual(words[1].start, 0.45)
        XCTAssertEqual(words[1].end, 0.9)
    }

    func testSpeechWithoutTimesFails() {
        XCTAssertThrowsError(try MeetingWordTimes.cohereWords(text: "Hallo zusammen", timings: nil, cappedWindows: 0, alignmentError: nil)) {
            XCTAssertTrue($0 is MeetingWordTimes.Incomplete)
        }
    }

    func testUntimedWindowWithoutErrorFails() {
        // Some words timed, a later window silently not.
        XCTAssertThrowsError(try MeetingWordTimes.cohereWords(
            text: "Hallo zusammen und weiter",
            timings: [("Hallo", 0, 0.3), ("zusammen", 0.35, 0.8)],
            cappedWindows: 0,
            alignmentError: nil
        ))
    }

    func testCappedWindowFails() {
        XCTAssertThrowsError(try MeetingWordTimes.cohereWords(
            text: "Hallo", timings: [("Hallo", 0, 0.3)], cappedWindows: 1, alignmentError: nil
        ))
    }

    func testReportedAlignmentErrorFails() {
        XCTAssertThrowsError(try MeetingWordTimes.cohereWords(
            text: "Hallo", timings: [("Hallo", 0, 0.3)], cappedWindows: 0, alignmentError: "window 2: too few frames"
        ))
    }

    // MARK: Meeting record

    func testRecordKeepsTranscriptionModel() throws {
        var record = MeetingRecord(id: UUID(), createdAt: Date(), title: "Test", duration: 60, status: .done)
        record.transcriptionModel = MeetingSpeechModel.cohere.displayName
        let decoded = try JSONDecoder().decode(MeetingRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(decoded.transcriptionModel, CohereModel.displayName)
    }

    func testOlderRecordHasNoTranscriptionModel() throws {
        let record = MeetingRecord(id: UUID(), createdAt: Date(), title: "Alt", duration: 60, status: .done)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
        json.removeValue(forKey: "transcriptionModel")
        let decoded = try JSONDecoder().decode(MeetingRecord.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.transcriptionModel)
    }
}

import Foundation

/// Which speech model transcribes meetings and live notes. Speaker detection stays the same
/// (`SpeakerDiarizer`); the model only supplies the words and their times.
///
/// Cohere is a trial: its word timestamps are validated upstream for English, French and
/// Dutch, not for German. Parakeet stays the default.
enum MeetingSpeechModel: String, Codable, CaseIterable, Sendable {
    case parakeet
    case cohere

    var displayName: String {
        switch self {
        case .parakeet: return "Parakeet"
        case .cohere: return CohereModel.displayName
        }
    }
}

/// Word times a meeting can rely on. Echo removal, the order of microphone and system sound
/// and the speaker of each word all hang on them, so a result with gaps fails instead of
/// silently losing or doubling speech; the audio then stays for another evaluation.
enum MeetingWordTimes {
    struct Incomplete: LocalizedError, Equatable {
        let reason: String

        var errorDescription: String? {
            "Die Wortzeiten von \(CohereModel.displayName) sind unvollst\u{00E4}ndig (\(reason)). Die Aufnahme bleibt erhalten; mit Parakeet unter Einstellungen, Meeting erneut auswerten."
        }
    }

    /// Cohere's result as meeting words. Empty text without a reported failure is real silence
    /// and gives no words.
    static func cohereWords(
        text: String,
        timings: [(word: String, start: TimeInterval, end: TimeInterval)]?,
        cappedWindows: Int,
        alignmentError: String?
    ) throws -> [TimedWord] {
        // Before the silence check: blank text with a reported failure is no proof of silence,
        // and a "silent" system track would let a mic-only success delete both recordings.
        if cappedWindows > 0 {
            throw Incomplete(reason: "\(cappedWindows) Abschnitt(e) abgeschnitten")
        }
        if let alignmentError {
            throw Incomplete(reason: alignmentError)
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        guard let timings else {
            throw Incomplete(reason: "keine Wortzeiten")
        }
        let words = timings.compactMap { timing -> TimedWord? in
            let word = timing.word.trimmingCharacters(in: .whitespacesAndNewlines)
            return word.isEmpty ? nil : TimedWord(text: word, start: timing.start, end: timing.end)
        }
        // Every word with a letter or digit gets a time; punctuation alone gets none. Fewer
        // times mean a window went untimed without saying so.
        let spoken = text.split(whereSeparator: \.isWhitespace)
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
            .count
        if words.count < spoken {
            throw Incomplete(reason: "\(spoken - words.count) von \(spoken) W\u{00F6}rtern ohne Zeit")
        }
        return words
    }
}

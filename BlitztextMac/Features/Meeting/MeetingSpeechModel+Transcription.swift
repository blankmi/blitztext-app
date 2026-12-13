import Foundation

extension MeetingSpeechModel {
    /// The choices in the settings: Cohere only where it runs (Apple Silicon).
    static var offered: [MeetingSpeechModel] {
        CohereModel.isSupported ? allCases : [.parakeet]
    }

    /// Tool runs: `-BlitztextMeetingSpeechModel cohere` puts the same audio through Cohere,
    /// to compare it with Parakeet.
    static var toolRunChoice: MeetingSpeechModel {
        UserDefaults.standard.string(forKey: "BlitztextMeetingSpeechModel").flatMap(Self.init(rawValue:)) ?? .parakeet
    }

    /// The entry under Modelle that installs it.
    var localModelName: String {
        switch self {
        case .parakeet: return ParakeetTranscriber.modelName
        case .cohere: return CohereTranscriber.modelName
        }
    }

    var isInstalled: Bool {
        switch self {
        case .parakeet: return ParakeetTranscriber.isInstalled
        case .cohere: return CohereTranscriber.isInstalled
        }
    }

    /// The words of one track with their times.
    func words(audioURL: URL, language: String) async throws -> [TimedWord] {
        switch self {
        case .parakeet:
            return try await ParakeetTranscriber.shared.transcribeWords(audioURL: audioURL, language: language)
        case .cohere:
            return try await CohereTranscriber.shared.transcribeWords(audioURL: audioURL, language: language)
        }
    }
}

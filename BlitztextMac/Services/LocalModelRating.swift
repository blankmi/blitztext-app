import Foundation

/// Relative speed and accuracy (0...1) to compare local models at a glance, derived from
/// published benchmarks (October 2026), not measured by Blitztext.
///
/// Accuracy: `1 - WER / 25` with the German FLEURS word error rate, so 25 % WER is an empty
/// bar. Parakeet Ultra 4.9 % and v3 5.8 % (Blitztext's run of FluidAudio's FLEURS benchmark,
/// 350 German samples on Apple M5; FluidAudio publishes 5.9 % for v3); Whisper
/// large-v3-turbo 5.8 % (OpenAI, whisper discussion #2363) plus about 1 point for the
/// 4-bit compression (Argmax, German Common Voice 17: 12.26 % to 13.21 %); Whisper small
/// 10.2 % (Whisper paper, table 13; no figure for the compressed file).
///
/// Speed: `log10(x) / log10(200)` with x times real time on an M4 Pro, so 1x is an empty
/// bar and 200x a full one. Parakeet v3 155.6x (FluidAudio, LibriSpeech test-clean), Ultra
/// about 11 % slower in the same run as above, so about 140x; WhisperKit
/// 27.3x small, 15.8x turbo_632MB, 10.5x 626MB (Argmax whisperkit-benchmarks). Logarithmic,
/// because a dictation of a few seconds feels instant at 100x and still quick at 10x.
///
/// Both Whisper large entries are OpenAI's large-v3-turbo (v20240930) with the same 4-bit
/// weights; the `_turbo` file adds Argmax's streaming optimizations and runs about 1.5x faster.
///
/// Fork: Eigene Datei, damit die Tests sie ohne WhisperKit kompilieren.
struct LocalModelRating: Equatable {
    /// Fork: Nil, solange es keinen vergleichbaren Wert gibt; dann zeigt die App keinen Balken.
    let speed: Double?
    let accuracy: Double?
    let sizeLabel: String
    /// Which languages the model handles; all of them detect the language themselves.
    var languages = "Erkennt die Sprache selbst, rund 100 Sprachen."

    var hasBars: Bool {
        speed != nil && accuracy != nil
    }
}

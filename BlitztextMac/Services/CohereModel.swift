import Foundation

/// Fork: Cohere Transcribe 2.0 Nano (Cohere Labs, Apache 2.0) als drittes lokales
/// Sprachmodell, fuer Diktate und Audiodateien. Fuer Meetings und Live-Notizen als Beta
/// waehlbar (`MeetingSpeechModel`), Standard bleibt Parakeet: Cohere-Wortzeiten sind upstream
/// nur fuer Englisch, Franzoesisch und Niederlaendisch geprueft. Unvollstaendige Zeiten
/// lassen die Auswertung scheitern (`MeetingWordTimes`), statt Sprache zu verlieren.
///
/// Alles hier kommt ohne FluidAudio aus, damit die Tests es kompilieren koennen; das Modell
/// selbst laeuft in `CohereTranscriber`.
enum CohereModel {
    /// Schluessel des Eintrags in den Einstellungen.
    static let modelName = "cohere-transcribe-2.0-nano"
    static let displayName = "Cohere Transcribe 2 Nano"
    static let modelPageURL = URL(string: "https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano")!
    static let licenseURL = URL(string: "https://www.apache.org/licenses/LICENSE-2.0")!

    /// Fester Stand des Hugging-Face-Repos FluidInference/cohere-transcribe-2.0-nano-coreml
    /// (Modellkarte zu encoder_v3 / decoder_v4, 2026-12-08). FluidAudio laedt das Repo sonst
    /// von `main`, das sich unter einer festen SDK-Version aendern kann. Gesetzt ueber
    /// `CohereTranscriber.pinModelRevision()`; FluidAudio schreibt ihn beim Download als
    /// `.fluidaudio-revision` in den Ordner, und `CohereModelFiles` prueft ihn.
    static let revision = "98f452ae43451bd13c66d9a9ef697f439c5e8a61"

    /// Zuschreibung fuer die Modellgewichte, als Markdown mit Link zur Modellseite und zur
    /// Lizenz.
    static var attribution: String {
        "[Cohere Transcribe 2.0 Nano](\(modelPageURL.absoluteString)) von Cohere Labs, "
            + "[Apache 2.0](\(licenseURL.absoluteString)), als Core ML von FluidInference, via FluidAudio."
    }

    /// Nur Apple Silicon, wie Whisper: FluidAudio hat Cohere auf dem Intel-Prozessor nicht
    /// getestet.
    static var isSupported: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    /// Die 14 Sprachen des Modells, wie in FluidAudios `CohereAsrConfig.Language`.
    static let languageCodes: Set<String> = [
        "en", "fr", "de", "es", "it", "pt", "nl", "pl", "el", "ar", "ja", "zh", "vi", "ko",
    ]

    /// Die Sprache, die das Modell zur Spracheinstellung bekommt. Nil heisst Erkennung: bei
    /// `TranscriptPostProcessor.automaticLanguage`, einem leeren Wert und einer Sprache
    /// ausserhalb der 14.
    static func languageCode(for language: String) -> String? {
        let code = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return languageCodes.contains(code) ? code : nil
    }

    /// Eine Sprache ist eingestellt, das Modell kennt sie aber nicht und erkennt deshalb selbst.
    static func detectsInsteadOf(_ language: String) -> Bool {
        let code = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !code.isEmpty, code != TranscriptPostProcessor.automaticLanguage else { return false }
        return languageCode(for: code) == nil
    }

    /// Der kurze Hinweis in den Einstellungen, wenn das Modell statt der gewaehlten Sprache
    /// selbst erkennt.
    static func fallbackNote(for language: String) -> String? {
        guard detectsInsteadOf(language) else { return nil }
        return "\(displayName) kennt die gewählte Sprache nicht und erkennt die Sprache deshalb selbst. Dabei kann Text in einer falschen Sprache entstehen."
    }

    /// Tempo und Genauigkeit aus dem gepaarten FLEURS-Vergleich
    /// (docs/superpowers/specs/2026-12-12-cohere-transcribe-design.md), mit denselben Formeln
    /// wie bei `LocalModelRating`: Blitztexts Lauf von FluidAudios FLEURS-Benchmark, dieselben
    /// 350 deutschen Clips auf v0.18.7 und `revision`, Apple M5 Max, Deutsch vorgegeben,
    /// Modus verbatim, ohne Wort-Zeitstempel wie in der App.
    /// Genauigkeit: 4,81 % WER (Parakeet Ultra im selben Lauf 4,88 %), also 1 - 4,81 / 25.
    /// Tempo: Summe Audiodauer / Summe Rechenzeit, 83,80x gegen 225,76x fuer Ultra im selben
    /// Lauf. Die Skala rechnet mit M4-Pro-Werten, darum auf Ultras rund 140x umgerechnet:
    /// 140 * 83,80 / 225,76, rund 52x (0,746). Grobe Schaetzung: FluidAudios Cohere-Benchmark
    /// misst ohne das Laden der Datei, der Parakeet-Benchmark mit; das beguenstigt Nano um
    /// einen unbekannten Teil. Die Zeit bis zum Text bei kurzen Diktaten ist nicht gemessen.
    /// Groesse: die q8-Dateien des Standard-Downloads bei `revision` (Encoder v3, Decoder v4,
    /// Zeitstempel-Kopf, Vokabular, Alignment-Tokenizer), zusammen 585.262.001 Bytes.
    static let rating = LocalModelRating(
        speed: 0.75,
        accuracy: 0.81,
        sizeLabel: "~585 MB",
        languages: "Erkennt die Sprache selbst: Deutsch, Englisch und 12 weitere Sprachen."
    )
}

/// Fork: Die Cohere-Dateien auf der Platte, ein Ordner mit Encoder, Decoder und Vokabular.
/// Ein Download landet zuerst in einem Staging-Ordner und kommt erst vollstaendig mit einem
/// Verschieben an seinen Platz, damit ein abgebrochener Download nie als installiert gilt
/// (wie bei Parakeet).
struct CohereModelFiles {
    enum InstallError: Error, Equatable {
        /// Der Download lief durch, der Staging-Ordner ist trotzdem unvollstaendig.
        case incompleteDownload
    }

    /// Name von FluidAudios Revisionsmarke im Repo-Ordner (`ModelCache.revisionMarkerName`,
    /// dort privat).
    static let revisionMarkerName = ".fluidaudio-revision"

    /// `localModels/cohere`.
    let parent: URL
    /// FluidAudios Ordner fuer das Repo, etwa "cohere-transcribe-2.0-nano/q8".
    let folderName: String
    /// Kompilierte Bundles und einfache Dateien, die das Modell braucht: Encoder, Decoder,
    /// "vocab.json" und was FluidAudio sonst zum Standard-Download zaehlt.
    let requiredFiles: Set<String>
    /// Der Hugging-Face-Stand, aus dem der Ordner stammen muss. Ein Ordner aus einem anderen
    /// Stand gilt als nicht installiert, damit ein geaenderter Pin neu laedt; `loadModels`
    /// selbst prueft die Marke nicht.
    let revision: String

    var directory: URL {
        parent.appendingPathComponent(folderName, isDirectory: true)
    }

    /// Hierhin laedt FluidAudio; `folderName` haengt es selbst an.
    var stagingRoot: URL {
        parent.appendingPathComponent("download", isDirectory: true)
    }

    var stagedDirectory: URL {
        stagingRoot.appendingPathComponent(folderName, isDirectory: true)
    }

    var isInstalled: Bool {
        isComplete(directory)
    }

    /// Jede benoetigte Datei ist da, jedes kompilierte Bundle hat Beschreibung, Programm und
    /// Gewichte, nichts ist mehr halb geladen, und die Revisionsmarke passt.
    func isComplete(_ folder: URL) -> Bool {
        let fileManager = FileManager.default
        for file in requiredFiles where !fileManager.fileExists(atPath: folder.appendingPathComponent(file).path) {
            return false
        }
        return revisionMatches(folder) && CompiledModelCheck.isComplete(folder)
    }

    func revisionMatches(_ folder: URL) -> Bool {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.revisionMarkerName)),
              let stored = String(data: data, encoding: .utf8) else { return false }
        return stored.trimmingCharacters(in: .whitespacesAndNewlines) == revision
    }

    /// Nach einem Download, den FluidAudio ohne Fehler beendet hat. Ist der Staging-Ordner
    /// trotzdem unvollstaendig (etwa ein uebriges `.partial` neben vollstaendigen Dateien,
    /// das FluidAudios `FileDownloader.ensure` stehen laesst), wird er geloescht: Sonst
    /// scheitert jeder weitere Versuch an derselben Datei. Bricht dagegen der Download selbst
    /// ab (Netz), ruft der Aufrufer dies nicht auf, und die Teildateien bleiben zum
    /// Fortsetzen. Fehler beim Verschieben kommen unveraendert beim Aufrufer an.
    func installAfterDownload() throws {
        guard isComplete(stagedDirectory) else {
            try? FileManager.default.removeItem(at: stagingRoot)
            throw InstallError.incompleteDownload
        }
        try installStaged()
    }

    /// Verschiebt einen vollstaendigen Download in einem Schritt an seinen Platz und ersetzt,
    /// was dort lag.
    func installStaged() throws {
        guard isComplete(stagedDirectory) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: directory.path) {
            try fileManager.removeItem(at: directory)
        }
        try fileManager.moveItem(at: stagedDirectory, to: directory)
        try? fileManager.removeItem(at: stagingRoot)
    }
}

/// A capped window loses speech. Only a complete result may reach the clipboard or file export.
enum CohereTranscript {
    struct Incomplete: LocalizedError {
        var errorDescription: String? {
            "Cohere konnte die Aufnahme nicht vollständig transkribieren. Bitte mit Parakeet oder Whisper erneut versuchen."
        }
    }

    static func completeText(
        canSplit: Bool,
        decode: (_ shorterChunks: Bool) async throws -> (text: String, cappedWindows: Int)
    ) async throws -> String {
        let first = try await decode(false)
        guard first.cappedWindows > 0 else { return first.text }
        guard canSplit else { throw Incomplete() }
        try Task.checkCancellation()
        let retry = try await decode(true)
        guard retry.cappedWindows == 0 else { throw Incomplete() }
        return retry.text
    }
}

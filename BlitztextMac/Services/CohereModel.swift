import Foundation

/// Fork: Cohere Transcribe 2.0 Nano (Cohere Labs, Apache 2.0) als drittes lokales
/// Sprachmodell, fuer Diktate und Audiodateien. Meetings und Live-Notizen bleiben bei
/// Parakeet: Sie brauchen Wort-Zeitstempel, und die exportiert FluidAudio 0.18.6 fuer Cohere
/// noch nicht.
///
/// Alles hier kommt ohne FluidAudio aus, damit die Tests es kompilieren koennen; das Modell
/// selbst laeuft in `CohereTranscriber`.
enum CohereModel {
    /// Schluessel des Eintrags in den Einstellungen.
    static let modelName = "cohere-transcribe-2.0-nano"
    static let displayName = "Cohere Transcribe 2 Nano"
    static let modelPageURL = URL(string: "https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano")!
    static let licenseURL = URL(string: "https://www.apache.org/licenses/LICENSE-2.0")!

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

    /// TODO(Schritt 1): Tempo und Genauigkeit erst nach dem gepaarten FLEURS-Vergleich mit
    /// Parakeet Ultra eintragen (docs/superpowers/specs/2026-12-12-cohere-transcribe-design.md),
    /// mit denselben Formeln wie bei `LocalModelRating`. Bis dahin zeigt die App keine Balken.
    /// Groesse: INT8-Encoder 345 MB und FP16-Decoder 160 MB laut FluidAudio.
    static let rating = LocalModelRating(
        speed: nil,
        accuracy: nil,
        sizeLabel: "~505 MB",
        languages: "Erkennt die Sprache selbst: Deutsch, Englisch und 12 weitere Sprachen."
    )
}

/// Fork: Die Cohere-Dateien auf der Platte, ein Ordner mit Encoder, Decoder und Vokabular.
/// Ein Download landet zuerst in einem Staging-Ordner und kommt erst vollstaendig mit einem
/// Verschieben an seinen Platz, damit ein abgebrochener Download nie als installiert gilt
/// (wie bei Parakeet).
struct CohereModelFiles {
    /// `localModels/cohere`.
    let parent: URL
    /// FluidAudios Ordner fuer das Repo, etwa "cohere-transcribe-2.0-nano/q8".
    let folderName: String
    /// Kompilierte Bundles und einfache Dateien, die das Modell braucht: Encoder, Decoder,
    /// "vocab.json".
    let requiredFiles: Set<String>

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
    /// Gewichte, und nichts ist mehr halb geladen.
    func isComplete(_ folder: URL) -> Bool {
        let fileManager = FileManager.default
        for file in requiredFiles where !fileManager.fileExists(atPath: folder.appendingPathComponent(file).path) {
            return false
        }
        return CompiledModelCheck.isComplete(folder)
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

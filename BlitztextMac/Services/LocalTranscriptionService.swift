import Foundation
import OSLog
import WhisperKit

private let speechLogger = Logger(subsystem: "app.blitztext.mac", category: "Recording")

struct LocalTranscriptionModel: Identifiable, Hashable {
    let id: String
    let url: URL
    let isInstalled: Bool

    init(id: String, url: URL, isInstalled: Bool = true) {
        self.id = id
        self.url = url
        self.isInstalled = isInstalled
    }

    var displayName: String {
        Self.displayName(for: id)
    }

    var isParakeet: Bool {
        id == ParakeetTranscriber.modelName
    }

    var rating: LocalModelRating? {
        LocalModelRating.rating(for: id)
    }

    /// The same entry in the menu bar and in the settings.
    var pickerLabel: String {
        isInstalled ? displayName : "\(displayName) (nicht installiert)"
    }

    static func displayName(for modelName: String) -> String {
        if modelName == ParakeetTranscriber.modelName {
            return ParakeetTranscriber.displayName
        }
        if modelName == CohereTranscriber.modelName {
            return CohereTranscriber.displayName
        }
        if modelName.contains("small") {
            return "Whisper Small"
        }
        if modelName.contains("base") {
            return "Whisper Base"
        }
        if modelName.contains("tiny") {
            return "Whisper Tiny"
        }
        // OpenAI's large-v3-turbo, released 2024-09-30; Argmax ships it in two builds.
        if modelName.contains("large-v3-v20240930") {
            return "Whisper Large v3 Turbo"
        }
        if modelName.contains("large-v3") {
            return "Whisper Large v3"
        }
        return modelName
            .replacingOccurrences(of: "openai_", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
    }
}

/// Published figures behind the bars: see `LocalModelRating`.
extension LocalModelRating {
    static func rating(for modelName: String) -> LocalModelRating? {
        if modelName == ParakeetTranscriber.modelName {
            let legacy = ParakeetTranscriber.usesLegacyModel
            return LocalModelRating(
                speed: legacy ? 0.95 : 0.93,
                accuracy: legacy ? 0.77 : 0.80,
                sizeLabel: legacy ? "~460 MB" : "~630 MB",
                languages: "Erkennt die Sprache selbst: Deutsch, Englisch und 23 weitere europäische Sprachen."
            )
        }
        if modelName == CohereTranscriber.modelName {
            return CohereModel.rating
        }
        if modelName.contains("large-v3-v20240930_turbo") {
            return LocalModelRating(speed: 0.52, accuracy: 0.73, sizeLabel: "632 MB")
        }
        if modelName.contains("large-v3-v20240930") {
            return LocalModelRating(speed: 0.44, accuracy: 0.73, sizeLabel: "626 MB")
        }
        if modelName.contains("small") {
            return LocalModelRating(speed: 0.62, accuracy: 0.59, sizeLabel: "216 MB")
        }
        return nil
    }
}

enum LocalTranscriptionError: LocalizedError, NoSpeechVerdict {
    case modelMissing(URL)
    case downloadedModelInvalid(String)
    case noText
    case noSpeech

    var errorDescription: String? {
        switch self {
        case .modelMissing(let url):
            return "Lokales Modell fehlt: \(url.path)"
        case .downloadedModelInvalid(let modelName):
            return "Das geladene Modell ist unvollständig: \(modelName)"
        case .noText:
            return Self.withQuietMicrophoneHint("Das lokale Modell hat keinen Text erkannt.")
        case .noSpeech:
            return Self.withQuietMicrophoneHint("In der Aufnahme war keine Sprache zu hören.")
        }
    }

    /// Adds the likely reason when macOS records very quietly.
    private static func withQuietMicrophoneHint(_ message: String) -> String {
        guard case .quiet(let percent) = MicrophoneCheck.issue else { return message }
        return message.appendingSentence("Das Mikrofon ist sehr leise eingestellt (\(percent) %), im Menü lässt es sich lauter stellen.")
    }

    var meansNoSpeech: Bool {
        if case .noSpeech = self { return true }
        return false
    }
}

actor LocalTranscriptionService {
    static let shared = LocalTranscriptionService()

    static let defaultModelName = "openai_whisper-large-v3-v20240930_626MB"
    static let fastModelName = "openai_whisper-large-v3-v20240930_turbo_632MB"
    static let recommendedFastModelName = "openai_whisper-small_216MB"
    /// What a new Mac starts with: Parakeet Ultra, faster and more accurate than Whisper.
    static var initialModelName: String {
        ParakeetTranscriber.modelName
    }

    /// WhisperKit writes past the end of a buffer on Intel Macs and crashes the app (public
    /// issue #30), so Intel Macs only get Parakeet.
    static var whisperIsSupported: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }
    static let modelRepo = "argmaxinc/whisperkit-coreml"
    /// Both builds of Whisper large-v3-turbo carry the same 4-bit weights, so the app lists
    /// them as one model. The streaming build runs about 1.5x faster, but Argmax does not
    /// support it on M1, so M1 and Intel Macs get the plain build.
    static let turboModelNames = [fastModelName, defaultModelName]

    static var preferredTurboModelName: String {
        hasFastTurboSupport ? fastModelName : defaultModelName
    }

    private static let hasFastTurboSupport: Bool = {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return false }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0 else { return false }
        let brand = String(cString: bytes)
        return brand.hasPrefix("Apple M") && !brand.hasPrefix("Apple M1")
    }()

    /// The one turbo entry: the build already selected and on disk, else a downloaded one,
    /// else the build for this Mac.
    static func turboModelName(selected: String) -> String {
        if turboModelNames.contains(selected), isModelInstalled(selected) {
            return selected
        }
        if isModelInstalled(preferredTurboModelName) {
            return preferredTurboModelName
        }
        return turboModelNames.first(where: { isModelInstalled($0) }) ?? preferredTurboModelName
    }

    /// Fork: Cohere Transcribe 2 Nano gibt es wie Whisper nur auf Apple Silicon.
    static func supportedModelNames(selected: String) -> [String] {
        guard whisperIsSupported else { return [ParakeetTranscriber.modelName] }
        var names = [ParakeetTranscriber.modelName, recommendedFastModelName, turboModelName(selected: selected)]
        if CohereModel.isSupported {
            names.insert(CohereTranscriber.modelName, at: 1)
        }
        return names
    }
    static let modelPageURL = URL(
        string: "https://huggingface.co/argmaxinc/whisperkit-coreml/tree/main/openai_whisper-large-v3-v20240930_626MB"
    )!
    static let fastModelPageURL = URL(
        string: "https://huggingface.co/argmaxinc/whisperkit-coreml/tree/main/openai_whisper-large-v3-v20240930_turbo_632MB"
    )!
    static let recommendedFastModelPageURL = URL(
        string: "https://huggingface.co/argmaxinc/whisperkit-coreml/tree/main/openai_whisper-small_216MB"
    )!

    static func modelPageURL(for modelName: String) -> URL {
        switch normalizedModelName(modelName) {
        case ParakeetTranscriber.modelName:
            return ParakeetTranscriber.modelPageURL
        case CohereTranscriber.modelName:
            return CohereTranscriber.modelPageURL
        case recommendedFastModelName:
            return recommendedFastModelPageURL
        case fastModelName:
            return fastModelPageURL
        case defaultModelName:
            return modelPageURL
        default:
            return URL(string: "https://huggingface.co/\(modelRepo)/tree/main/\(normalizedModelName(modelName))")!
        }
    }

    private var whisperKit: WhisperKit?
    private var pipelineTask: Task<WhisperKit, Error>?
    private var pipelineTaskModelName: String?
    private var loadedModelName: String?

    static var isModelInstalled: Bool {
        isModelInstalled(defaultModelName)
    }

    static func modelURL(named modelName: String) -> URL {
        if normalizedModelName(modelName) == ParakeetTranscriber.modelName {
            return ParakeetTranscriber.modelsDirectoryURL
        }
        if normalizedModelName(modelName) == CohereTranscriber.modelName {
            return CohereTranscriber.modelsDirectoryURL
        }
        return AppSupportPaths.whisperKitModelsDirectoryURL.appendingPathComponent(normalizedModelName(modelName), isDirectory: true)
    }

    static func isModelInstalled(_ modelName: String) -> Bool {
        if normalizedModelName(modelName) == ParakeetTranscriber.modelName {
            return ParakeetTranscriber.isInstalled
        }
        // Fork: Auf Intel falsch, damit eine gespeicherte Auswahl auf ein erlaubtes Modell faellt.
        if normalizedModelName(modelName) == CohereTranscriber.modelName {
            return CohereTranscriber.isInstalled
        }
        return isUsableModel(at: modelURL(named: modelName))
    }

    static func normalizedModelName(_ modelName: String) -> String {
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? initialModelName : trimmed
    }

    static func installedModels() -> [LocalTranscriptionModel] {
        let directory = AppSupportPaths.whisperKitModelsDirectoryURL
        // A Whisper download from an earlier version is never used on Intel, not even as fallback.
        let urls = whisperIsSupported ? (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? [] : []

        let parakeet = ParakeetTranscriber.isInstalled
            ? [LocalTranscriptionModel(id: ParakeetTranscriber.modelName, url: ParakeetTranscriber.modelsDirectoryURL)]
            : []
        // Fork: Nie auf Intel (`CohereTranscriber.isInstalled`), auch nicht als Fallback.
        let cohere = CohereTranscriber.isInstalled
            ? [LocalTranscriptionModel(id: CohereTranscriber.modelName, url: CohereTranscriber.modelsDirectoryURL)]
            : []

        return parakeet + cohere + urls
            .filter { isUsableModel(at: $0) }
            .map { LocalTranscriptionModel(id: $0.lastPathComponent, url: $0) }
            .sorted { lhs, rhs in
                if lhs.id == recommendedFastModelName { return true }
                if rhs.id == recommendedFastModelName { return false }
                if lhs.id == fastModelName { return true }
                if rhs.id == fastModelName { return false }
                if lhs.id == defaultModelName { return true }
                if rhs.id == defaultModelName { return false }
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }
    }

    static func modelOptions(selected: String) -> [LocalTranscriptionModel] {
        var seen = Set<String>()
        let installed = installedModels()
        let installedByID = Dictionary(uniqueKeysWithValues: installed.map { ($0.id, $0) })
        let orderedIDs = supportedModelNames(selected: normalizedModelName(selected))
            + installed.map(\.id).filter { !turboModelNames.contains($0) }

        return orderedIDs.compactMap { modelName in
            let normalizedName = normalizedModelName(modelName)
            guard seen.insert(normalizedName).inserted else { return nil }

            if let installedModel = installedByID[normalizedName] {
                return installedModel
            }

            return LocalTranscriptionModel(
                id: normalizedName,
                url: modelURL(named: normalizedName),
                isInstalled: false
            )
        }
    }

    static func resolvedModelName(_ preferredModelName: String) -> String {
        let normalizedName = normalizedModelName(preferredModelName)
        if isModelInstalled(normalizedName) {
            return normalizedName
        }

        return installedModels().first?.id ?? normalizedName
    }

    static func shouldAutoSelectRecommendedFastModel(currentModelName: String) -> Bool {
        guard isModelInstalled(recommendedFastModelName) else {
            return false
        }

        return currentModelName == defaultModelName || currentModelName == fastModelName
    }

    func prepare(modelName: String) async throws {
        switch Self.resolvedModelName(modelName) {
        case ParakeetTranscriber.modelName:
            try await ParakeetTranscriber.shared.prepare()
            return
        case CohereTranscriber.modelName:
            try await CohereTranscriber.shared.prepare()
            return
        default:
            break
        }
        _ = try await pipeline(modelName: modelName)
    }

    func downloadAndInstall(
        modelName: String,
        progressHandler: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let normalizedName = Self.normalizedModelName(modelName)
        if normalizedName == ParakeetTranscriber.modelName {
            try await ParakeetTranscriber.shared.download(progressHandler: progressHandler)
            guard ParakeetTranscriber.isInstalled else {
                throw LocalTranscriptionError.downloadedModelInvalid(normalizedName)
            }
            return ParakeetTranscriber.modelsDirectoryURL
        }
        if normalizedName == CohereTranscriber.modelName {
            guard CohereModel.isSupported else {
                throw LocalTranscriptionError.modelMissing(CohereTranscriber.modelsDirectoryURL)
            }
            try await CohereTranscriber.shared.download(progressHandler: progressHandler)
            guard CohereTranscriber.isInstalled else {
                throw LocalTranscriptionError.downloadedModelInvalid(normalizedName)
            }
            return CohereTranscriber.modelsDirectoryURL
        }
        let destinationURL = Self.modelURL(named: normalizedName)

        if Self.isUsableModel(at: destinationURL) {
            progressHandler(1)
            return destinationURL
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: AppSupportPaths.whisperKitModelsDirectoryURL,
            withIntermediateDirectories: true
        )

        let downloadRoot = AppSupportPaths.localModelsDirectoryURL
            .appendingPathComponent("downloads", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: downloadRoot, withIntermediateDirectories: true)

        do {
            let downloadedURL = try await WhisperKit.download(
                variant: normalizedName,
                downloadBase: downloadRoot,
                from: Self.modelRepo
            ) { progress in
                let fraction = progress.fractionCompleted
                progressHandler(fraction.isFinite ? fraction : 0)
            }

            guard Self.isUsableModel(at: downloadedURL) else {
                throw LocalTranscriptionError.downloadedModelInvalid(normalizedName)
            }

            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            try fileManager.moveItem(at: downloadedURL, to: destinationURL)
            try? fileManager.removeItem(at: downloadRoot)

            if loadedModelName == normalizedName {
                whisperKit = nil
                loadedModelName = nil
            }

            progressHandler(1)
            return destinationURL
        } catch {
            try? fileManager.removeItem(at: downloadRoot)
            throw error
        }
    }

    /// - Parameter requireSpeech: On for live dictations only. Audio files, including a kept
    ///   recording (`UnfinishedRecordings`), always reach the model.
    /// - Parameter language: The language setting. A code such as "de" goes to Parakeet as a
    ///   hint; `TranscriptionSettings.automaticLanguage` sends none, and the model decides per
    ///   dictation. Fork: Cohere bekommt den Code, wenn es die Sprache kennt, sonst erkennt
    ///   es selbst (`CohereModel.languageCode(for:)`).
    func transcribe(audioURL: URL, language: String, modelName: String, requireSpeech: Bool = true) async throws -> String {
        // Every model invents text on a recording without speech, so none of them runs on an
        // accidental shortcut. Longer dictations always reach the model, as on iOS: they may
        // just be quiet (a low input volume, a whisper).
        if requireSpeech, HallucinationFilter.isAccidentalRecording(audioURL) {
            speechLogger.info("No speech in a dictation under 3 s, no model run")
            throw LocalTranscriptionError.noSpeech
        }
        let resolvedLanguage = language.trimmingCharacters(in: .whitespacesAndNewlines)
        let padded = AudioPadding.paddedCopy(of: audioURL)
        defer { if let padded { try? FileManager.default.removeItem(at: padded) } }
        let audioURL = padded ?? audioURL

        let text: String
        let resolvedModelName = Self.resolvedModelName(modelName)
        if resolvedModelName == ParakeetTranscriber.modelName {
            let raw = try await ParakeetTranscriber.shared.transcribe(audioURL: audioURL, language: resolvedLanguage)
            text = HallucinationFilter.removingTrailingCredits(raw)
        } else if resolvedModelName == CohereTranscriber.modelName {
            // Fork: `WhisperDictation.run` braucht WhisperKit, der Transcriber wendet
            // denselben `HallucinationFilter`-Schritt selbst an.
            guard let cohereText = try await CohereTranscriber.shared.transcribe(
                audioURL: audioURL,
                language: resolvedLanguage,
                requireSpeech: requireSpeech
            ) else {
                // Auf einem Husten oder Klick erfunden, wie bei Whisper: keine Sprache.
                throw LocalTranscriptionError.noSpeech
            }
            text = cohereText
        } else {
            let pipeline = try await pipeline(modelName: modelName)
            switch try await WhisperDictation.run(pipeline, audioPath: audioURL.path) {
            case .text(let whisperText):
                text = whisperText
            case .inventedOnSilence:
                // A cough or click that passed the speech check: no speech, so a short
                // recording goes instead of being kept as "Aufnahme ohne Text".
                throw LocalTranscriptionError.noSpeech
            }
        }

        guard !text.isEmpty else {
            throw LocalTranscriptionError.noText
        }
        return text
    }

    /// True once the model is loaded and compiled for this Mac, so a transcription
    /// starts right away.
    func isReady(modelName: String) async -> Bool {
        let resolvedModelName = Self.resolvedModelName(modelName)
        if resolvedModelName == ParakeetTranscriber.modelName {
            return await ParakeetTranscriber.shared.isReady
        }
        if resolvedModelName == CohereTranscriber.modelName {
            return await CohereTranscriber.shared.isReady
        }
        return whisperKit != nil && loadedModelName == resolvedModelName
    }

    /// Transcribes and calls `onSlowPreparation` once if the model is still not ready
    /// after `delay`. After a macOS update Core ML recompiles every model for the
    /// Neural Engine, which can take minutes; without a hint the app looks stuck.
    static func transcribe(
        audioURL: URL,
        language: String,
        modelName: String,
        slowPreparationAfter delay: Duration = .seconds(8),
        requireSpeech: Bool = true,
        onSlowPreparation: @escaping @MainActor () -> Void
    ) async throws -> String {
        let watcher = Task {
            try await Task.sleep(for: delay)
            if await !shared.isReady(modelName: modelName) {
                await onSlowPreparation()
            }
        }
        defer { watcher.cancel() }
        return try await shared.transcribe(audioURL: audioURL, language: language, modelName: modelName, requireSpeech: requireSpeech)
    }

    static let slowPreparationMessage = "Spracherkennung wird vorbereitet. Nach einem macOS-Update dauert das einmalig einige Minuten, bitte Blitztext nicht beenden."

    private func pipeline(modelName: String) async throws -> WhisperKit {
        let resolvedModelName = Self.resolvedModelName(modelName)
        if let whisperKit, loadedModelName == resolvedModelName {
            return whisperKit
        }
        if let pipelineTask, pipelineTaskModelName == resolvedModelName {
            return try await pipelineTask.value
        }

        let url = Self.modelURL(named: resolvedModelName)
        guard Self.isUsableModel(at: url) else {
            throw LocalTranscriptionError.modelMissing(url)
        }

        try FileManager.default.createDirectory(
            at: AppSupportPaths.whisperKitTokenizersDirectoryURL,
            withIntermediateDirectories: true
        )
        // Reentrancy guard: a second dictation during a slow load waits for this one
        // instead of starting another full load and compile.
        let task = Task<WhisperKit, Error> {
            try await WhisperKit(
                modelFolder: url.path,
                tokenizerFolder: AppSupportPaths.whisperKitTokenizersDirectoryURL,
                verbose: false,
                prewarm: true,
                load: true,
                download: false
            )
        }
        pipelineTask = task
        pipelineTaskModelName = resolvedModelName
        defer {
            if pipelineTaskModelName == resolvedModelName {
                pipelineTask = nil
                pipelineTaskModelName = nil
            }
        }
        let loaded = try await task.value
        whisperKit = loaded
        loadedModelName = resolvedModelName
        return loaded
    }

    private static func isUsableModel(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent("AudioEncoder.mlmodelc").path) &&
        FileManager.default.fileExists(atPath: url.appendingPathComponent("MelSpectrogram.mlmodelc").path) &&
        FileManager.default.fileExists(atPath: url.appendingPathComponent("TextDecoder.mlmodelc").path)
    }
}

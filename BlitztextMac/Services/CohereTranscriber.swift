import Foundation
import OSLog
import FluidAudio

private let cohereLogger = Logger(subsystem: "app.blitztext.mac", category: "Recording")

/// Fork: Lokale Transkription mit Cohere Transcribe 2.0 Nano ueber FluidAudios
/// `CoherePipeline` (dort noch Beta): INT8-Encoder und FP16-Decoder aus dem Core-ML-Build von
/// FluidInference, auf der Neural Engine. Nur Apple Silicon (`CohereModel.isSupported`).
/// Name, Sprachen und Dateien stehen in `CohereModel`, das die Tests ohne FluidAudio
/// kompilieren.
actor CohereTranscriber {
    static let shared = CohereTranscriber()

    static let modelName = CohereModel.modelName
    static let displayName = CohereModel.displayName
    static let modelPageURL = CohereModel.modelPageURL
    static let attribution = CohereModel.attribution

    private static let repo = Repo.cohereTranscribe2NanoCoreml

    static var files: CohereModelFiles {
        CohereModelFiles(
            parent: AppSupportPaths.localModelsDirectoryURL.appendingPathComponent("cohere", isDirectory: true),
            folderName: repo.folderName,
            // Der Standard-Download von 0.18.7: Encoder v3 und Decoder v4 (die `x * x`-Exporte,
            // #1242) samt Zeitstempel-Dateien. Nicht die Variante "base": Die waehlt die alten
            // Exporte, die auf manchen Neural Engines Muell dekodieren.
            requiredFiles: ModelNames.CohereTranscribe.requiredModelsWithWordTimestamps,
            revision: CohereModel.revision
        )
    }

    /// Pinnt das Hugging-Face-Repo auf `CohereModel.revision`, fuer Auflistung und Dateien
    /// (`ModelRegistry.mapRevision` in `ModelHub.download`). `revisionOverrides` ist ein
    /// ungeschuetzter globaler Wert: einmal beim Start setzen, bevor irgendetwas FluidAudio
    /// nebenlaeufig nutzt.
    static func pinModelRevision() {
        ModelRegistry.revisionOverrides[repo.remotePath] = CohereModel.revision
    }

    static var modelsDirectoryURL: URL {
        files.directory
    }

    /// Installiert und auf diesem Mac nutzbar. Auf Intel zaehlt auch ein vorhandener Ordner
    /// nicht, damit weder eine gespeicherte Auswahl noch der Fallback das Modell dort waehlt.
    static var isInstalled: Bool {
        CohereModel.isSupported && files.isInstalled
    }

    private var models: CoherePipeline.LoadedModels?
    /// Das laufende Laden: Ein zweites Diktat waehrend eines langsamen Ladens wartet darauf,
    /// statt die Modelle ein zweites Mal zu laden (wie bei Parakeet).
    private var loadTask: Task<CoherePipeline.LoadedModels, Error>?
    private var downloadTask: Task<Void, Error>?
    private let pipeline = CoherePipeline()

    var isReady: Bool {
        models != nil
    }

    func prepare() async throws {
        _ = try await loadedModels()
    }

    /// Ein Download zur Zeit. Zuerst in den Staging-Ordner, nach der Pruefung von Encoder,
    /// Decoder und Vokabular in einem Schritt an seinen Platz: Ein direkt am Ziel
    /// abgebrochener Download hat Parakeet einmal unbrauchbar gemacht, deshalb bekommt dieses
    /// Modell den Schutz von Anfang an.
    func download(progressHandler: @escaping @Sendable (Double) -> Void) async throws {
        if let downloadTask {
            return try await downloadTask.value
        }
        let files = Self.files
        let task = Task<Void, Error> {
            guard !files.isInstalled else { return }
            try FileManager.default.createDirectory(at: files.stagingRoot, withIntermediateDirectories: true)
            // FluidAudio setzt `.partial`-Dateien fort und laedt Dateien mit falscher Groesse
            // neu, ein abgebrochener Staging-Ordner geht also einfach weiter. Ein Repo-Download
            // meldet 0 bis 0,5 (FluidAudio 0.18.7, ProgressReporter); den Rest haelt FluidAudio
            // fuers Kompilieren frei, das hier erst in `prepare` passiert.
            try await ModelHub.download(Self.repo, to: files.stagingRoot) { progress in
                let fraction = progress.fractionCompleted * 2
                progressHandler(fraction.isFinite ? min(max(fraction, 0), 1) : 0)
            }
            do {
                try files.installAfterDownload()
            } catch CohereModelFiles.InstallError.incompleteDownload {
                throw LocalTranscriptionError.downloadedModelInvalid(CohereModel.modelName)
            }
        }
        downloadTask = task
        defer { downloadTask = nil }
        try await task.value
        models = nil
        progressHandler(1)
    }

    /// Der Text eines Diktats oder einer Audiodatei. Nil, wenn das Modell ihn auf einer
    /// Aufnahme ohne Sprache sehr wahrscheinlich erfunden hat (`HallucinationFilter.whisperText`,
    /// derselbe Schritt wie bei Whisper; `WhisperDictation.run` braucht ein WhisperKit-Objekt).
    ///
    /// - Parameter requireSpeech: Nur bei Live-Diktaten an: Eine Aufnahme, die durchgehend
    ///   unter -60 dBFS bleibt (`CoherePipeline.isEffectivelySilent`), erreicht das Modell
    ///   dann nicht. Audiodateien und behaltene Aufnahmen kommen immer an, auch sehr leise.
    func transcribe(audioURL: URL, language: String, requireSpeech: Bool) async throws -> String? {
        assert(
            Set(CohereAsrConfig.Language.allCases.map(\.rawValue)) == CohereModel.languageCodes,
            "CohereModel.languageCodes no longer matches FluidAudio"
        )
        let samples = try AudioConverter().resampleAudioFile(audioURL)
        if requireSpeech, CoherePipeline.isEffectivelySilent(samples[...]) {
            cohereLogger.info("Cohere: silent dictation, no model run")
            throw LocalTranscriptionError.noSpeech
        }
        // Kuerzer als ein Mel-Frame: FluidAudio wuerde werfen statt keinen Text zu liefern.
        guard samples.count >= CohereAsrConfig.MelSpec.hopLength else {
            throw LocalTranscriptionError.noText
        }

        // Ohne Zeitstempel-Koepfe: ein Fehler dort darf kein Diktat kosten.
        let models = Self.textOnly(try await loadedModels())
        if CohereModel.detectsInsteadOf(language) {
            cohereLogger.info("Cohere: language \(language, privacy: .public) not supported, detecting instead")
        }
        let cohereLanguage = CohereModel.languageCode(for: language).flatMap(CohereAsrConfig.Language.init(rawValue:))
        // FluidAudio ignores chunking for audio that fits in one encoder window.
        let windowSamples = Int(CohereAsrConfig.maxAudioSeconds) * CohereAsrConfig.sampleRate
        let text = try await CohereTranscript.completeText(canSplit: samples.count > windowSamples) { shorter in
            if shorter {
                cohereLogger.warning("Cohere: token limit reached, retrying with shorter chunks")
            }
            let result = try await pipeline.transcribeLong(
                audio: samples,
                models: models,
                language: cohereLanguage,
                transcriptMode: .verbatim,
                chunking: shorter ? .pauseAligned() : .automatic
            )
            return (result.text, result.cappedWindows)
        }.trimmingCharacters(in: .whitespacesAndNewlines)
        return HallucinationFilter.whisperText(text, longestVoicedRun: HallucinationFilter.longestVoicedRun(samples))
    }

    /// Woerter mit Zeiten fuer Meetings und Live-Notizen (`MeetingSpeechModel.cohere`). Wirft,
    /// wenn Sprache erkannt wurde, aber Zeiten fehlen (`MeetingWordTimes.cohereWords`); Stille
    /// gibt keine Woerter.
    func transcribeWords(audioURL: URL, language: String) async throws -> [TimedWord] {
        let samples = try AudioConverter().resampleAudioFile(audioURL)
        guard samples.count >= CohereAsrConfig.MelSpec.hopLength else { return [] }
        let models = try await loadedModels()
        let cohereLanguage = CohereModel.languageCode(for: language).flatMap(CohereAsrConfig.Language.init(rawValue:))
        // Meetings run long and dense: a 35 s sliding window can exceed the per-window token
        // budget and drop its end (`cappedWindows`). Shorter chunks leave room and prefer
        // quieter boundaries; without overlap a word in the quietest 100 ms can still be split.
        // Audio up to 35 s stays one window whatever the chunking.
        let result = try await pipeline.transcribeLong(
            audio: samples,
            models: models,
            language: cohereLanguage,
            transcriptMode: .verbatim,
            chunking: .pauseAligned(maxSeconds: Self.meetingChunkSeconds)
        )
        if let error = result.alignmentError {
            cohereLogger.warning("Cohere meeting: word timestamps incomplete: \(error, privacy: .public)")
        }
        return try MeetingWordTimes.cohereWords(
            text: result.text,
            timings: result.wordTimings?.map { ($0.word, $0.startTime, $0.endTime) },
            cappedWindows: result.cappedWindows,
            alignmentError: result.alignmentError
        )
    }

    /// Longest chunk for meetings: FluidAudio's default for pause-aligned chunks, also what it
    /// recommends for dense speech; Nano's 256-slot cache leaves about 250 tokens per chunk.
    static let meetingChunkSeconds: Float = 20

    /// Dieselben geladenen Modelle ohne die Zeitstempel-Koepfe, fuer Diktate und Audiodateien.
    private static func textOnly(_ models: CoherePipeline.LoadedModels) -> CoherePipeline.LoadedModels {
        CoherePipeline.LoadedModels(
            encoder: models.encoder,
            decoder: models.decoder,
            vocabulary: models.vocabulary,
            decoderVariant: models.decoderVariant,
            cacheLength: models.cacheLength,
            cacheDataType: models.cacheDataType,
            encoderComputeUnits: models.encoderComputeUnits,
            decoderComputeUnits: models.decoderComputeUnits,
            model: models.model,
            numDecoderLayers: models.numDecoderLayers,
            numKVHeads: models.numKVHeads,
            headDim: models.headDim,
            alignment: nil
        )
    }

    private func loadedModels() async throws -> CoherePipeline.LoadedModels {
        if let models {
            return models
        }
        if let loadTask {
            return try await loadTask.value
        }
        guard Self.isInstalled else {
            throw LocalTranscriptionError.modelMissing(Self.modelsDirectoryURL)
        }
        let directory = Self.modelsDirectoryURL
        let task = Task<CoherePipeline.LoadedModels, Error> {
            try await CoherePipeline.loadModels(
                encoderDir: directory,
                decoderDir: directory,
                vocabDir: directory,
                model: .transcribe2Nano,
                // Mit Zeitstempel-Koepfen, fuer Meetings mit Cohere. Encoder und Decoder bleiben
                // dieselben (v3/v4); Diktate nutzen sie ohne die Koepfe (`textOnly`).
                wordTimestamps: true
            )
        }
        loadTask = task
        defer { loadTask = nil }
        let loaded = try await task.value
        models = loaded
        return loaded
    }
}

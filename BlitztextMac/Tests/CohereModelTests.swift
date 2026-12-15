import XCTest

final class CohereModelTests: XCTestCase {
    private var parent: URL!

    override func setUpWithError() throws {
        parent = FileManager.default.temporaryDirectory.appendingPathComponent("cohere-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: parent)
    }

    // MARK: Sprachen

    func testAllFourteenLanguagesGoToTheModel() {
        let codes = ["en", "fr", "de", "es", "it", "pt", "nl", "pl", "el", "ar", "ja", "zh", "vi", "ko"]
        XCTAssertEqual(CohereModel.languageCodes.count, 14)
        for code in codes {
            XCTAssertEqual(CohereModel.languageCode(for: code), code)
            XCTAssertFalse(CohereModel.detectsInsteadOf(code), code)
            XCTAssertNil(CohereModel.fallbackNote(for: code), code)
        }
        XCTAssertEqual(CohereModel.languageCode(for: " DE "), "de")
    }

    func testAutomaticMeansDetectionWithoutNote() {
        XCTAssertNil(CohereModel.languageCode(for: TranscriptPostProcessor.automaticLanguage))
        XCTAssertFalse(CohereModel.detectsInsteadOf(TranscriptPostProcessor.automaticLanguage))
        XCTAssertNil(CohereModel.fallbackNote(for: TranscriptPostProcessor.automaticLanguage))
        XCTAssertNil(CohereModel.languageCode(for: ""))
        XCTAssertNil(CohereModel.fallbackNote(for: ""))
    }

    /// Eine Sprache ausserhalb der 14 bleibt waehlbar; das Modell erkennt dann selbst, und
    /// ein Hinweis sagt das.
    func testUnsupportedLanguageDetectsWithNote() {
        for code in ["sv", "ru", "cs", "uk", "fi"] {
            XCTAssertNil(CohereModel.languageCode(for: code), code)
            XCTAssertTrue(CohereModel.detectsInsteadOf(code), code)
            XCTAssertNotNil(CohereModel.fallbackNote(for: code), code)
        }
    }

    // MARK: Name und Bewertung

    func testNames() {
        XCTAssertEqual(CohereModel.modelName, "cohere-transcribe-2.0-nano")
        XCTAssertEqual(CohereModel.displayName, "Cohere Transcribe 2 Nano")
        XCTAssertTrue(CohereModel.attribution.contains("Apache 2.0"))
        XCTAssertTrue(CohereModel.attribution.contains(CohereModel.modelPageURL.absoluteString))
    }

    /// Werte aus dem gepaarten Vergleich in Schritt 1, mit den Formeln aus `LocalModelRating`.
    func testRatingUsesTheBenchmarkValues() {
        XCTAssertEqual(CohereModel.rating.accuracy, 0.81)
        XCTAssertEqual(CohereModel.rating.speed, 0.75)
        XCTAssertTrue(CohereModel.rating.hasBars)
        XCTAssertEqual(CohereModel.rating.accuracy!, 1 - 4.81 / 25, accuracy: 0.005)
        XCTAssertEqual(CohereModel.rating.speed!, log10(140.0 * 83.80 / 225.76) / log10(200), accuracy: 0.005)
        XCTAssertEqual(CohereModel.rating.languages, "Erkennt die Sprache selbst: Deutsch, Englisch und 12 weitere Sprachen.")
        XCTAssertEqual(CohereModel.rating.sizeLabel, "~585 MB")
    }

    // MARK: Installation

    /// Der Standard-Download von FluidAudio 0.18.7 (`requiredModelsWithWordTimestamps`).
    private static let required: Set<String> = [
        "cohere_encoder_v3.mlmodelc",
        "cohere_decoder_cache_external_v4.mlmodelc",
        "vocab.json",
        "cohere_alignment_head.mlmodelc",
        "alignment_tokenizer.json",
    ]

    private func files(revision: String = CohereModel.revision) -> CohereModelFiles {
        CohereModelFiles(
            parent: parent,
            folderName: "cohere-transcribe-2.0-nano/q8",
            requiredFiles: Self.required,
            revision: revision
        )
    }

    private var files: CohereModelFiles { files() }

    private func bundle(_ name: String, in folder: URL, parts: [String] = ["coremldata.bin", "model.mil", "weights/weight.bin"]) throws {
        for part in parts {
            let file = folder.appendingPathComponent(name).appendingPathComponent(part)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
    }

    private func marker(_ revision: String, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data((revision + "\n").utf8).write(to: folder.appendingPathComponent(CohereModelFiles.revisionMarkerName))
    }

    private func completeModel(in folder: URL, revision: String = CohereModel.revision) throws {
        try bundle("cohere_encoder_v3.mlmodelc", in: folder)
        try bundle("cohere_decoder_cache_external_v4.mlmodelc", in: folder)
        try bundle("cohere_alignment_head.mlmodelc", in: folder)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("vocab.json"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("alignment_tokenizer.json"))
        try marker(revision, in: folder)
    }

    func testCompleteFolderIsInstalled() throws {
        try completeModel(in: files.directory)
        XCTAssertTrue(files.isInstalled)
    }

    func testNothingDownloadedIsNotInstalled() {
        XCTAssertFalse(files.isInstalled)
    }

    func testMissingVocabularyIsNotInstalled() throws {
        try completeModel(in: files.directory)
        try FileManager.default.removeItem(at: files.directory.appendingPathComponent("vocab.json"))
        XCTAssertFalse(files.isInstalled)
    }

    func testMissingAlignmentFilesAreNotInstalled() throws {
        try completeModel(in: files.directory)
        try FileManager.default.removeItem(at: files.directory.appendingPathComponent("alignment_tokenizer.json"))
        XCTAssertFalse(files.isInstalled)
        try Data("{}".utf8).write(to: files.directory.appendingPathComponent("alignment_tokenizer.json"))
        try FileManager.default.removeItem(at: files.directory.appendingPathComponent("cohere_alignment_head.mlmodelc"))
        XCTAssertFalse(files.isInstalled)
    }

    /// Ein Ordner nur mit den alten Exporten (Encoder v1, Decoder v3, #1242) zaehlt nicht.
    func testOnlyOldExportsAreNotInstalled() throws {
        let folder = files.directory
        try bundle("cohere_encoder.mlmodelc", in: folder)
        try bundle("cohere_decoder_cache_external_v3.mlmodelc", in: folder)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("vocab.json"))
        try marker(CohereModel.revision, in: folder)
        XCTAssertFalse(files.isInstalled)
    }

    func testMissingDecoderIsNotInstalled() throws {
        try completeModel(in: files.directory)
        try FileManager.default.removeItem(at: files.directory.appendingPathComponent("cohere_decoder_cache_external_v4.mlmodelc"))
        XCTAssertFalse(files.isInstalled)
    }

    func testDecoderWithoutWeightsIsNotInstalled() throws {
        try completeModel(in: files.directory)
        try FileManager.default.removeItem(at: files.directory.appendingPathComponent("cohere_decoder_cache_external_v4.mlmodelc/weights"))
        XCTAssertFalse(files.isInstalled)
    }

    func testHalfDownloadedWeightsAreNotInstalled() throws {
        try completeModel(in: files.directory)
        try Data("x".utf8).write(to: files.directory.appendingPathComponent("cohere_encoder_v3.mlmodelc/weights/weight.bin.partial"))
        XCTAssertFalse(files.isInstalled)
    }

    /// Ein geaenderter Pin macht eine alte Installation ungueltig, ebenso eine fehlende Marke.
    func testOtherOrMissingRevisionIsNotInstalled() throws {
        try completeModel(in: files.directory, revision: "0000000000000000000000000000000000000000")
        XCTAssertFalse(files.isInstalled)
        try FileManager.default.removeItem(at: files.directory.appendingPathComponent(CohereModelFiles.revisionMarkerName))
        XCTAssertFalse(files.isInstalled)
        try marker(CohereModel.revision, in: files.directory)
        XCTAssertTrue(files.isInstalled)
    }

    func testRevisionIsAFullCommitHash() {
        XCTAssertEqual(CohereModel.revision.count, 40)
        XCTAssertTrue(CohereModel.revision.allSatisfy(\.isHexDigit))
    }

    /// Ein abgebrochener Download bleibt im Staging-Ordner und ersetzt nichts.
    func testIncompleteStagingIsNotMovedIntoPlace() throws {
        try bundle("cohere_encoder_v3.mlmodelc", in: files.stagedDirectory)
        XCTAssertThrowsError(try files.installStaged())
        XCTAssertFalse(files.isInstalled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.stagedDirectory.path))
    }

    func testCompleteStagingReplacesAHalfInstall() throws {
        try bundle("cohere_encoder_v3.mlmodelc", in: files.directory)
        try completeModel(in: files.stagedDirectory)
        try files.installAfterDownload()
        XCTAssertTrue(files.isInstalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.stagingRoot.path))
    }

    /// Download ohne Fehler, aber ein uebriges `.partial` neben vollstaendigen Dateien: Der
    /// Staging-Ordner geht weg, damit der naechste Versuch sauber beginnt.
    func testFinishedDownloadWithStrayPartialClearsStaging() throws {
        try completeModel(in: files.stagedDirectory)
        try Data("x".utf8).write(to: files.stagedDirectory.appendingPathComponent("vocab.json.partial"))
        XCTAssertThrowsError(try files.installAfterDownload()) { error in
            XCTAssertEqual(error as? CohereModelFiles.InstallError, .incompleteDownload)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.stagingRoot.path))
        XCTAssertFalse(files.isInstalled)
    }

    /// Ein Fehler beim Verschieben kommt beim Aufrufer an und laesst den Download liegen.
    func testMoveErrorPropagatesAndKeepsStaging() throws {
        try completeModel(in: files.stagedDirectory)
        // Eine Datei, wo der Elternordner des Ziels hin muesste.
        let blocker = files.directory.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: blocker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: blocker)
        XCTAssertThrowsError(try files.installAfterDownload()) { error in
            XCTAssertNil(error as? CohereModelFiles.InstallError)
        }
        XCTAssertTrue(files.isComplete(files.stagedDirectory))
    }
}

final class CohereTranscriptTests: XCTestCase {
    func testCompleteResultNeedsNoRetry() async throws {
        let text = try await CohereTranscript.completeText(canSplit: true) { shorter in
            XCTAssertFalse(shorter)
            return ("Hallo", 0)
        }
        XCTAssertEqual(text, "Hallo")
    }

    func testRetryReplacesPartialText() async throws {
        var attempts = [Bool]()
        let text = try await CohereTranscript.completeText(canSplit: true) { shorter in
            attempts.append(shorter)
            return shorter ? ("Hallo Welt", 0) : ("Hallo", 1)
        }
        XCTAssertEqual(attempts, [false, true])
        XCTAssertEqual(text, "Hallo Welt")
    }

    func testCappedTextFailsAfterAtMostOneRetry() async throws {
        for canSplit in [false, true] {
            var attempts = [Bool]()
            do {
                _ = try await CohereTranscript.completeText(canSplit: canSplit) { shorter in
                    attempts.append(shorter)
                    return ("Hallo", 2)
                }
                XCTFail("Partial text must never count as success")
            } catch is CohereTranscript.Incomplete {
                XCTAssertEqual(attempts, canSplit ? [false, true] : [false])
            }
        }
    }
}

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

    /// Bis zum Vergleich aus Schritt 1 keine erfundenen Balken.
    func testRatingHasNoBarsBeforeTheBenchmark() {
        XCTAssertNil(CohereModel.rating.speed)
        XCTAssertNil(CohereModel.rating.accuracy)
        XCTAssertFalse(CohereModel.rating.hasBars)
        XCTAssertEqual(CohereModel.rating.languages, "Erkennt die Sprache selbst: Deutsch, Englisch und 12 weitere Sprachen.")
        XCTAssertEqual(CohereModel.rating.sizeLabel, "~505 MB")
    }

    // MARK: Installation

    private var files: CohereModelFiles {
        CohereModelFiles(
            parent: parent,
            folderName: "cohere-transcribe-2.0-nano/q8",
            requiredFiles: ["cohere_encoder.mlmodelc", "cohere_decoder_cache_external_v3.mlmodelc", "vocab.json"]
        )
    }

    private func bundle(_ name: String, in folder: URL, parts: [String] = ["coremldata.bin", "model.mil", "weights/weight.bin"]) throws {
        for part in parts {
            let file = folder.appendingPathComponent(name).appendingPathComponent(part)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
    }

    private func completeModel(in folder: URL) throws {
        try bundle("cohere_encoder.mlmodelc", in: folder)
        try bundle("cohere_decoder_cache_external_v3.mlmodelc", in: folder)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("vocab.json"))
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

    func testMissingDecoderIsNotInstalled() throws {
        try bundle("cohere_encoder.mlmodelc", in: files.directory)
        try Data("{}".utf8).write(to: files.directory.appendingPathComponent("vocab.json"))
        XCTAssertFalse(files.isInstalled)
    }

    func testDecoderWithoutWeightsIsNotInstalled() throws {
        try completeModel(in: files.directory)
        try FileManager.default.removeItem(at: files.directory.appendingPathComponent("cohere_decoder_cache_external_v3.mlmodelc/weights"))
        XCTAssertFalse(files.isInstalled)
    }

    func testHalfDownloadedWeightsAreNotInstalled() throws {
        try completeModel(in: files.directory)
        try Data("x".utf8).write(to: files.directory.appendingPathComponent("cohere_encoder.mlmodelc/weights/weight.bin.partial"))
        XCTAssertFalse(files.isInstalled)
    }

    /// Ein abgebrochener Download bleibt im Staging-Ordner und ersetzt nichts.
    func testIncompleteStagingIsNotMovedIntoPlace() throws {
        try bundle("cohere_encoder.mlmodelc", in: files.stagedDirectory)
        XCTAssertThrowsError(try files.installStaged())
        XCTAssertFalse(files.isInstalled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.stagedDirectory.path))
    }

    func testCompleteStagingReplacesAHalfInstall() throws {
        try bundle("cohere_encoder.mlmodelc", in: files.directory)
        try completeModel(in: files.stagedDirectory)
        try files.installStaged()
        XCTAssertTrue(files.isInstalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.stagingRoot.path))
    }
}

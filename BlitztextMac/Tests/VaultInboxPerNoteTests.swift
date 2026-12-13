import XCTest

/// Einstellung "Datei je Diktat": Dateiname, Inhalt, Namenskollision und
/// Persistenz der Einstellung.
final class VaultInboxPerNoteTests: XCTestCase {
    private let calendar = TestCalendar.berlin
    private var ordner: URL!

    /// 00:20:05, also vor dem Tageswechsel um 04:00. Die Einzeldatei nutzt
    /// trotzdem die echte Zeit.
    private var kurzNachMitternacht: Date {
        TestCalendar.date(2026, 9, 5, 0, 20).addingTimeInterval(5)
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        ordner = FileManager.default.temporaryDirectory
            .appendingPathComponent("diktat-einzel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: ordner)
        try super.tearDownWithError()
    }

    private func settings(frontmatter: Bool = true) -> DictationSettings {
        DictationSettings(
            vaultFolderPath: ordner.path,
            writesSecondBrainFrontmatter: frontmatter,
            sphere: .beruf,
            fileLayout: .perNote
        )
    }

    private func inhalt(of name: String) throws -> String {
        try String(contentsOf: ordner.appendingPathComponent(name), encoding: .utf8)
    }

    // MARK: - Reine Textlogik

    func testDateinameTraegtSekundenUndKeinenTageswechsel() {
        XCTAssertEqual(
            VaultInboxDocument.perNoteFileName(recordedAt: kurzNachMitternacht, calendar: calendar),
            "2026-09-05-002005-diktat.md"
        )
        XCTAssertEqual(
            VaultInboxDocument.perNoteFileName(recordedAt: kurzNachMitternacht, counter: 2, calendar: calendar),
            "2026-09-05-002005-diktat-2.md"
        )
    }

    func testEinzeldateiMitFrontmatterHatErstelltMitUhrzeit() {
        let text = VaultInboxDocument.singleNoteDocument(
            text: "  Kunde XY nachfassen.\n",
            recordedAt: kurzNachMitternacht,
            settings: settings(),
            calendar: calendar
        )

        let erwartet = """
        ---
        typ: log
        status: aktiv
        topf: inbox
        sphaere: beruf
        themen: []
        quelle: gespräch
        stichworte: [diktat, schnellerfassung]
        erstellt: 2026-09-05T00:20:05
        aktualisiert: 2026-09-05T00:20:05
        geprüft:
        ---

        <!-- diktat: offen -->

        # Diktat 05.09.2026 00:20

        Kunde XY nachfassen.

        """
        XCTAssertEqual(text, erwartet)
    }

    func testEinzeldateiOhneFrontmatterIstUeberschriftUndText() {
        let text = VaultInboxDocument.singleNoteDocument(
            text: "Kunde XY nachfassen.",
            recordedAt: kurzNachMitternacht,
            settings: settings(frontmatter: false),
            calendar: calendar
        )
        XCTAssertEqual(text, "# Diktat 05.09.2026 00:20\n\nKunde XY nachfassen.\n")
    }

    // MARK: - Schreiben

    func testZweiDiktateInDerselbenSekundeUeberschreibenSichNicht() async throws {
        let service = VaultInboxService(calendar: calendar)
        let erste = try await service.append(
            text: "Erster Gedanke.",
            recordedAt: kurzNachMitternacht,
            settings: settings()
        )
        let zweite = try await service.append(
            text: "Zweiter Gedanke.",
            recordedAt: kurzNachMitternacht,
            settings: settings()
        )

        XCTAssertEqual(erste.lastPathComponent, "2026-09-05-002005-diktat.md")
        XCTAssertEqual(zweite.lastPathComponent, "2026-09-05-002005-diktat-2.md")

        let eins = try inhalt(of: erste.lastPathComponent)
        let zwei = try inhalt(of: zweite.lastPathComponent)
        XCTAssertTrue(eins.contains("Erster Gedanke."))
        XCTAssertFalse(eins.contains("Zweiter Gedanke."))
        XCTAssertTrue(zwei.contains("Zweiter Gedanke."))
        XCTAssertTrue(eins.contains("erstellt: 2026-09-05T00:20:05"))
        XCTAssertTrue(zwei.contains("erstellt: 2026-09-05T00:20:05"))

        let dateien = try FileManager.default.contentsOfDirectory(atPath: ordner.path).sorted()
        XCTAssertEqual(dateien, ["2026-09-05-002005-diktat-2.md", "2026-09-05-002005-diktat.md"])
    }

    func testEinzeldateiLaesstBestehendeTagesdateiUnberuehrt() async throws {
        let tagesdatei = ordner.appendingPathComponent("2026-09-04-diktat.md")
        let vorher = "# Diktate 04.09.2026\n\n## 23:10\nAlter Gedanke.\n"
        try vorher.write(to: tagesdatei, atomically: true, encoding: .utf8)

        let service = VaultInboxService(calendar: calendar)
        _ = try await service.append(
            text: "Neuer Gedanke.",
            recordedAt: kurzNachMitternacht,
            settings: settings()
        )

        XCTAssertEqual(try Data(contentsOf: tagesdatei), Data(vorher.utf8))
    }

    // MARK: - Einstellung

    func testFehlendesFeldBedeutetTagesdatei() throws {
        let json = #"{"vaultFolderPath":"/tmp/vault"}"#
        let geladen = try JSONDecoder().decode(DictationSettings.self, from: Data(json.utf8))
        XCTAssertEqual(geladen.fileLayout, .daily)
    }

    func testUnbekannterWertBedeutetTagesdatei() throws {
        let json = #"{"vaultFolderPath":"/tmp/vault","fileLayout":"irgendwas"}"#
        let geladen = try JSONDecoder().decode(DictationSettings.self, from: Data(json.utf8))
        XCTAssertEqual(geladen.fileLayout, .daily)
        XCTAssertEqual(geladen.vaultFolderPath, "/tmp/vault")
    }

    func testDateiJeDiktatUeberlebtSpeichernUndLaden() throws {
        let gespeichert = try JSONEncoder().encode(settings())
        let geladen = try JSONDecoder().decode(DictationSettings.self, from: gespeichert)
        XCTAssertEqual(geladen.fileLayout, .perNote)
        XCTAssertEqual(geladen, settings())
    }
}

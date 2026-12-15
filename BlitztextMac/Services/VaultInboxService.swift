import Foundation

enum VaultInboxError: LocalizedError, Equatable {
    case folderNotConfigured
    case folderMissing(String)
    case notWritable(String)
    case existingFileUnreadable(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .folderNotConfigured:
            return "Kein Ablageordner eingestellt."
        case .folderMissing(let pfad):
            return "Ablageordner nicht gefunden: \(pfad)"
        case .notWritable(let pfad):
            return "Ablageordner ist nicht beschreibbar: \(pfad)"
        case .existingFileUnreadable(let pfad):
            return "Bestehende Tagesdatei ist nicht lesbar: \(pfad)"
        case .writeFailed(let grund):
            return "Schreiben fehlgeschlagen: \(grund)"
        }
    }
}

/// Schreibt Diktate in den eingestellten Ordner: als Abschnitt in die
/// Tagesdatei oder, je nach Einstellung, in eine eigene Datei je Diktat.
///
/// Ein `actor`, damit zwei Diktate kurz hintereinander nacheinander schreiben
/// und sich nicht überschreiben. Geschrieben wird immer atomar: Inhalt in eine
/// Nachbardatei, dann umbenennen. Nie in die offene Datei hinein.
actor VaultInboxService {
    private let calendar: Calendar
    private let fileManager: FileManager

    init(calendar: Calendar = .current, fileManager: FileManager = .default) {
        self.calendar = calendar
        self.fileManager = fileManager
    }

    /// Speichert ein Diktat je nach Einstellung einzeln oder in der Tagesdatei und
    /// liefert die geschriebene Datei zurück.
    func append(text: String, recordedAt: Date, settings: DictationSettings) throws -> URL {
        let ordner = try resolvedFolder(settings.vaultFolderPath)
        if settings.fileLayout == .perNote {
            return try writeSingleNote(text: text, recordedAt: recordedAt, settings: settings, in: ordner)
        }
        let tag = VaultInboxDocument.effectiveDate(for: recordedAt, calendar: calendar)
        let ziel = ordner.appendingPathComponent(
            VaultInboxDocument.fileName(for: tag, calendar: calendar)
        )

        let existiert = fileManager.fileExists(atPath: ziel.path)
        let inhalt: String

        if existiert {
            guard let bestehend = try? String(contentsOf: ziel, encoding: .utf8) else {
                throw VaultInboxError.existingFileUnreadable(ziel.path)
            }
            inhalt = VaultInboxDocument.appended(
                to: bestehend,
                text: text,
                recordedAt: recordedAt,
                calendar: calendar
            )
        } else {
            inhalt = VaultInboxDocument.newDocument(
                text: text,
                recordedAt: recordedAt,
                settings: settings,
                calendar: calendar
            )
        }

        try writeAtomically(inhalt, to: ziel, replacingExisting: existiert, in: ordner)
        return ziel
    }

    /// Legt eine neue Einzeldatei an. Überschreibt nie: ist der Name schon
    /// vergeben (zwei Diktate in derselben Sekunde), bekommt die Datei einen
    /// Zähler. Der Actor sorgt dafür, dass dazwischen niemand schreibt.
    private func writeSingleNote(
        text: String,
        recordedAt: Date,
        settings: DictationSettings,
        in ordner: URL
    ) throws -> URL {
        var zaehler = 1
        var ziel: URL
        repeat {
            ziel = ordner.appendingPathComponent(
                VaultInboxDocument.perNoteFileName(recordedAt: recordedAt, counter: zaehler, calendar: calendar)
            )
            zaehler += 1
        } while fileManager.fileExists(atPath: ziel.path)

        let inhalt = VaultInboxDocument.singleNoteDocument(
            text: text,
            recordedAt: recordedAt,
            settings: settings,
            calendar: calendar
        )
        try writeAtomically(inhalt, to: ziel, replacingExisting: false, in: ordner)
        return ziel
    }

    /// Der eingestellte Ordner wird nie angelegt. Ein umbenannter oder nicht
    /// eingebundener Vault soll auffallen und nicht heimlich einen leeren
    /// Zwilling bekommen.
    private func resolvedFolder(_ pfad: String) throws -> URL {
        let getrimmt = pfad.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !getrimmt.isEmpty else { throw VaultInboxError.folderNotConfigured }

        let aufgeloest = (getrimmt as NSString).expandingTildeInPath
        let ordner = URL(fileURLWithPath: aufgeloest, isDirectory: true)

        var istOrdner: ObjCBool = false
        guard fileManager.fileExists(atPath: ordner.path, isDirectory: &istOrdner),
              istOrdner.boolValue else {
            throw VaultInboxError.folderMissing(ordner.path)
        }
        guard fileManager.isWritableFile(atPath: ordner.path) else {
            throw VaultInboxError.notWritable(ordner.path)
        }
        return ordner
    }

    private func writeAtomically(
        _ inhalt: String,
        to ziel: URL,
        replacingExisting: Bool,
        in ordner: URL
    ) throws {
        let temp = ordner.appendingPathComponent(
            ".\(ziel.lastPathComponent).tmp-\(UUID().uuidString)"
        )

        do {
            try inhalt.write(to: temp, atomically: false, encoding: .utf8)
            if replacingExisting {
                _ = try fileManager.replaceItemAt(ziel, withItemAt: temp)
            } else {
                try fileManager.moveItem(at: temp, to: ziel)
            }
        } catch {
            try? fileManager.removeItem(at: temp)
            throw VaultInboxError.writeFailed(error.localizedDescription)
        }
    }
}

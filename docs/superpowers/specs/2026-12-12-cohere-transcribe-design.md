# Cohere Transcribe 2 als lokales Sprachmodell: Entwurf

**Datum:** 2026-12-12
**Stand Mac:** 1.18.2
**Status:** Entwurf vom 12. Dezember 2026 für Diktate und Audiodateien. Die spätere Meeting-Option ist in [Lokale Modelle](../../local-models.md) beschrieben.

## Ziel

Cohere Transcribe 2 (Apache 2.0, veroeffentlicht 2026-12-07) als drittes lokales
Sprachmodell neben Parakeet Ultra und Whisper anbieten, nur auf dem Mac. Alles
bleibt auf dem Geraet; es kommt kein Cloud-Anbieter fuer Sprache hinzu.

Die Integration lohnt sich nur, wenn das Modell auf Deutsch mindestens so gut
erkennt wie Parakeet Ultra oder nur knapp darunter liegt und die gemessenen
Vorteile das aufwiegen (Entscheidungsregel in Schritt 1). Gegenueber Parakeet bietet es sonst weniger
Sprachen (14 statt 25) und ist in FluidAudio noch als Beta markiert. Deshalb
steht ein Benchmark vor jeder App-Aenderung (Schritt 1).

## Ausgangslage

- Die Spracherkennung laeuft nur lokal: `ParakeetTranscriber` (FluidAudio
  0.17.4, `BlitztextMac/project.yml:37-39`) und Whisper ueber WhisperKit in
  `LocalTranscriptionService`.
- FluidAudio bringt ab v0.18.6 (2026-12-08) `CoherePipeline` mit
  Core-ML-Builds von FluidInference fuer Transcribe 2 und 2 Nano
  (`CohereAsrConfig.Model.transcribe2Nano` / `.transcribe2`). Die Mindestversion
  bleibt bei macOS 14, also gleich wie bei uns.
- Wir nehmen v0.18.7 (2026-12-12), nicht v0.18.6: Die Exporte, die v0.18.6
  laedt, dekodieren auf manchen Neural Engines Muell (FluidAudio #1242,
  fp16-`pow`); erst v0.18.7 laedt die `x * x`-Exporte (Encoder v3, Decoder v4).
- Das Hugging-Face-Repo `FluidInference/cohere-transcribe-2.0-nano-coreml`
  wird auf den Stand `98f452ae43451bd13c66d9a9ef697f439c5e8a61` gepinnt
  (`ModelRegistry.revisionOverrides`), sonst laedt FluidAudio von `main`.
- Herstellerangaben von FluidAudio (`Documentation/ASR/Cohere.md`, M5 Pro):

| | 2.0 Nano (q8) | 2.0 (f16) | Parakeet Ultra (zum Vergleich) |
|---|---|---|---|
| Download | ~585 MB (Standard-Download von v0.18.7 am gepinnten Stand, mit Zeitstempel-Dateien) | 3,7 GB Encoder + 289 MB Decoder | ~630 MB |
| Arbeitsspeicher (max. RSS) | ~80 MB | ~4,2 GB | – |
| Geschwindigkeit | 49–85x Echtzeit | 10–22x Echtzeit | ~140x (M4 Pro) |
| Sprachen | 14, darunter Deutsch | 14 | 25 |
| Sprache erkennen | ja (`language: nil`) | ja | ja |
| Wort-Zeitstempel | ab v0.18.7, von der App nicht genutzt | ab v0.18.7 | ja |

## Entscheidungen

1. **Nur Nano, nicht das grosse 2.0.** Das grosse Modell braucht 4 GB Download,
   4 GB Arbeitsspeicher und ist langsamer als Parakeet. Fuer Diktate von ein
   paar Sekunden passt das nicht. Das grosse Modell wird hier nicht gemessen;
   eine Neubewertung waere ein eigener Entwurf.
2. **Nur Apple Silicon.** Wie Whisper (`whisperIsSupported`). Core ML auf Intel
   ist bei FluidAudio fuer Cohere nicht getestet.
3. **Diktat und Dateien, keine Meetings.** Meetings und Live-Notizen bleiben bei
   Parakeet (`transcribeWords`). Sprecherzuordnung und Live-Notizen sind auf
   Parakeets Wort-Zeitstempel gebaut und geprueft; Coheres Zeitstempel (neu in
   v0.18.7) nutzen wir nicht. Importierte Dateien und behaltene Aufnahmen
   (`AudioFileController.swift:80`) laufen ueber denselben Einstieg mit dem
   gewaehlten Modell und bekommen Cohere damit auch. Das ist gewollt: dasselbe
   Modell fuer alles, was der Picker steuert. Das Verhalten bei
   `requireSpeech: false` bleibt: Eine leise Datei geht trotzdem an das Modell,
   der Stille-Check gilt nur fuer Live-Diktate.
4. **`transcriptMode: .verbatim`, keine neue Einstellung.** Der Modus `.clean`
   wuerde sich mit `TranscriptPostProcessor`, `SpokenTime` und
   `SpokenEmailAddress` ueberschneiden. Wir behalten unsere eigene
   Nachbearbeitung, damit alle Modelle gleich behandelt werden.
5. **Parakeet bleibt Standard** fuer neue Installationen, ausser der Benchmark
   zeigt einen klaren Vorsprung (siehe Kriterien).

## Umsetzung

### Schritt 0: FluidAudio 0.17.4 auf 0.18.7 (eigener PR)

- Nur die Version anheben, keine Cohere-Teile.
- Das API, das die App aufruft, bleibt laut Tag erhalten; neue Parameter haben
  Standardwerte. Das Risiko liegt im Verhalten:
  - `AsrModels.modelsExist` prueft jetzt den Inhalt der kompilierten Bundles und
    das Vokabular. Damit kann `stagedUltraIsCutShort`
    (`modelsExist && !isComplete`) gerade beim halb geladenen Download falsch
    werden, fuer den es eingebaut wurde. Pruefen: Abbruch, erneuter Versuch,
    Uebernahme in den Zielordner. Ausserdem muessen vorhandene Ultra- und
    v3-Ordner offline laden. Danach Praedikat und Kommentar dem Ergebnis
    anpassen.
  - `AsrManager` resampelt jetzt konfigurierbar (Standard "balanced"), und die
    Zeichensetzung bei langen v3-Aufnahmen hat sich geaendert. Fuer Meetings an
    derselben gespeicherten Aufnahme pruefen: Wort-Zeitstempel an einer
    Chunk-Grenze und Sprecherzuordnung. Eine gleich gebliebene WER kann
    verschobene Zeitstempel verdecken. Die Offline-Diarisierung hat ebenfalls
    eine geaenderte Speicherverwaltung.
  - Intel: Laden und ein Diktat auf der CPU, solange Intel ausgeliefert wird.
- Den German-FLEURS-Lauf fuer Parakeet Ultra auf v0.18.7 wiederholen. Er wird
  die Vergleichsbasis fuer Schritt 1.

### Schritt 1: Benchmark (Go/No-go)

- **Gepaarter Vergleich** statt eines festen Schwellenwerts: Nano q8 und Parakeet
  Ultra laufen auf denselben 350 FLEURS-Clip-IDs (Deutsch), beide auf FluidAudio
  v0.18.7, mit demselben Scorer und derselben Normalisierung. Berichtet wird die
  ungerundete WER-Differenz Nano minus Ultra. Die 4,9 % sind der historische
  Richtwert, nicht die Grenze.
- Hauptvergleich im Sprachmodus, den wir ausliefern wollen. Der andere Modus
  (`language: de` bzw. Erkennung) laeuft nur als Diagnose.
- **Kurzdiktate:** 10 eigene Aufnahmen (Stille, Ein-Wort-Diktate,
  Mischsprache), jeweils Erkennung und erzwungenes Deutsch nebeneinander.
  Gemessen werden die Zeit bis zum Text beim ersten und beim warmen Aufruf,
  fehlende Woerter und Text bei reinem Rauschen. Hintergrund: Laut FluidAudio ist
  die Spracherkennung erst ab 4 s so gut wie eine vorgegebene Sprache, typische
  Ein-Wort-Diktate liegen darunter. Nano laeuft ausserdem ohne
  Anti-Schleifen-Filter.
- Dazu Arbeitsspeicher und Geschwindigkeit auf einem M1 und einem aktuellen
  Mac.
- **macOS 14:** Laut Modellkarte unterstuetzen beide q8-Teile macOS 14. Die
  Angabe "iOS 18+" in FluidAudios Doku gehoert zum 03-2026-Hybrid. Geprueft wird
  einmal Laden plus ein kurzes deutsches Diktat auf einem Apple-Silicon-Mac mit
  macOS 14, mit denselben q8-Dateien und Compute Units wie in der App.
- **Entscheidung:** Klar besser oder gleich: Go. Knapp schlechter: wir waegen
  ab, mit dem Verhalten bei Kurzdiktaten und den gemessenen Vor- und Nachteilen.
  Die rund 45 MB kleinerer Download allein rechtfertigen die geringere
  Sprachabdeckung nicht. Deutlich schlechter: No-go, das Konzept wird
  archiviert. Ein Lauf mit Whisper Turbo kommt nur dazu, wenn dieser Vergleich
  die Entscheidung tatsaechlich traegt. Die 5,8 % gelten fuer das upstream
  large-v3-turbo, die App nutzt quantisierte Gewichte.
- **Ergebnis (2026-12-13, Apple M5 Max, v0.18.7, `revision` gepinnt, Nano ohne
  Wort-Zeitstempel wie in der App):** Ultra 4,88 % WER / 1,34 % CER bei 226x
  Echtzeit; Nano mit Deutsch 4,81 % / 1,86 % bei 84x, mit Erkennung 4,68 % /
  1,80 %. Gepaarte WER-Differenz Nano minus Ultra -0,0636 Punkte (Bootstrap-95 %
  -0,58 bis +0,47), mit Erkennung -0,1982 (-0,75 bis +0,35): kein klarer
  WER-Sieger (das belegt keine Gleichwertigkeit), also Go. Erkennung bleibt
  Diagnose. Tempo als Summe Dauer / Summe Rechenzeit: Nano 83,80x, Ultra
  225,76x; FluidAudios Cohere-Benchmark misst ohne Laden der Datei, der
  Parakeet-Benchmark mit, das beguenstigt Nano um einen unbekannten Teil.
  Die CER ist bei Nano messbar hoeher (+0,52, 95 % +0,16 bis +0,95), vor allem
  Namen und Getrennt-/Zusammenschreibung. Bei `.clean` unterscheidet sich nur
  ein Transkript von `.verbatim` (WER 4,80 % statt 4,81 %). Kein leerer und kein ausufernder Text, #1242 trat auf diesem Chip
  nicht auf. Parakeet bleibt Standard (kein klarer Vorsprung). Offen: die 10
  eigenen Kurzdiktate, M1/M2 Pro und macOS 14.

### Schritt 2: `CohereTranscriber`

Neues Actor `BlitztextMac/Services/CohereTranscriber.swift`, gebaut wie
`ParakeetTranscriber`:

- `modelName = "cohere-transcribe-2.0-nano"`, `displayName = "Cohere Transcribe 2 Nano"`.
- `download(progressHandler:)`: `Repo.cohereTranscribe2NanoCoreml`, Ordner
  `q8/`, zuerst nach `localModels/cohere/` in einen Staging-Ordner, dann mit einem
  atomaren Verschieben an seinen Platz. Diesen Schutz hat Parakeet nach einem
  echten Fehler bekommen; der neue Actor uebernimmt ihn direkt. Vor dem
  Verschieben werden alle Dateien von
  `ModelNames.CohereTranscribe.requiredModelsWithWordTimestamps` (Encoder v3,
  Decoder v4, Vokabular, Zeitstempel-Dateien) und die Revisionsmarke geprueft.
  Es laeuft nur ein Download gleichzeitig.
- `prepare()`: `CoherePipeline.loadModels(..., model: .transcribe2Nano,
  wordTimestamps: false)`, danach im Actor zwischengespeichert.
- `transcribe(audioURL:language:requireSpeech:)`: WAV laden. Nur bei
  `requireSpeech` wird zuerst `isEffectivelySilent` geprueft (ein Treffer ergibt
  `LocalTranscriptionError.noSpeech`), dann folgt `transcribeLong`.
  - Sprachzuordnung: Die App-Sprache wird auf `CohereAsrConfig.Language`
    abgebildet. Bei "Automatisch erkennen" oder einer Sprache ausserhalb der 14
    wird `nil` uebergeben (Erkennung).
  - Bei `cappedWindows > 0` fehlt Sprache. Bei mehr als 35 Sekunden Audio versucht die App es einmal mit kürzeren Abschnitten. Ein unvollständiges Ergebnis führt zu einem Fehler.
- `WhisperDictation.run` verlangt ein `WhisperKit`-Objekt. Wir nutzen deshalb
  die passenden `HallucinationFilter`-Funktionen direkt und danach die
  vorhandene Nachbearbeitung.

### Schritt 3: Einbindung

- `LocalTranscriptionModel`: `displayName`, `rating` (Werte aus Schritt 1),
  `languages = "Erkennt die Sprache selbst: Deutsch, Englisch und 12 weitere Sprachen."`
- `LocalTranscriptionService`: Einen Cohere-Zweig bekommen
  `supportedModelNames`, `installedModels()` (Fallback und Modellauswahl),
  `isModelInstalled`, `isReady(modelName:)` (steuert die Meldung bei langsamer
  Vorbereitung), `modelURL`, `modelPageURL`, `prepare`, `downloadAndInstall` und
  `transcribe`.
- Die Pruefung, ob Cohere erlaubt ist (arm64), steht nicht nur im Picker. Auch
  eine gespeicherte Auswahl und der Fallback in `resolvedModelName` /
  `installedModels()` duerfen kein unzulaessiges Modell liefern.
- Explizite Zweige statt eines Engine-Protokolls: Die Entscheidungen an den
  Aufrufstellen (Meetings, Dateien) blieben mit einem Protokoll dieselben. Das
  eigentliche Risiko ist ein vergessener Einstieg, und dagegen hilft die Liste
  oben.
- Sprache ausserhalb der 14 bei gewaehltem Cohere: Die Auswahl bleibt moeglich.
  Wenn auf Erkennung umgeschaltet wird, zeigt ein kurzer Hinweis das an. Eine
  zweite Routing-Regel fuer die Engines gibt es nicht.
- Zuschreibung in `BlitztextStyle.swift:586` (Apache 2.0, Link zur Modellseite)
  und ein Eintrag in `THIRD_PARTY_NOTICES.md` fuer die Modellgewichte.
- Doku: `README.md` (Abschnitt Local speech recognition) und
  `docs/local-models.md`.

### Tests

- Unit-Tests: Sprachzuordnung (14 Sprachen, Automatisch, nicht unterstuetzte
  Sprache ergibt `nil`), Modellname, Rating, Installationspruefung mit
  unvollstaendigem Ordner.
- Manuell: Download mit Abbruch und Neustart, Diktat Deutsch/Englisch, Stille,
  Wechsel zwischen den drei Modellen, Meetings laufen weiter ueber Parakeet.
  Dazu eine laengere importierte Datei (mehrere 35-s-Fenster) und eine leise
  Sprachnotiz, die trotz Leise-Pegel transkribiert werden muss.

## Nicht Teil dieses Entwurfs

- Das grosse Transcribe 2.0, Cohere fuer Meetings, Cohere ueber die Cohere-API.
- Windows: Dort laeuft die Transkription heute ueber das Gateway. Lokal kaeme
  nur sherpa-onnx oder ONNX in Frage, das ist eigene Arbeit.

## Risiken und offene Fragen

- **Beta-Status in FluidAudio.** Spaetere FluidAudio-Updates koennen das API
  aendern. Abhilfe: Version fest pinnen (wie heute).
- **macOS 14:** Laut Modellkarte unterstuetzt, Kurzpruefung in Schritt 1.
- **Unbekannte Sprache:** Wer tatsaechlich in einer der 11 fehlenden Sprachen
  diktiert, bekommt plausibel klingenden, aber falschen Text. Der Hinweis
  (Schritt 3) macht das sichtbar, verhindert es aber nicht.
- **Standardmodell.** Ob Nano bei besserem Ergebnis Parakeet als Standard fuer
  neue Installationen abloest, ist eine offene Produktentscheidung.

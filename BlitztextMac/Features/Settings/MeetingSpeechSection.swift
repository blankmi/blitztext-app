import SwiftUI

/// "Spracherkennung für Meetings": which speech model writes the words of meetings and live
/// notes. Separate from the dictation model under Modelle and from the language model that
/// summarizes.
struct MeetingSpeechSection: View {
    @Bindable var appState: AppState

    private var choice: MeetingSpeechModel { appState.appSettings.meetingSpeechModel }

    var body: some View {
        SettingsSection(title: "Spracherkennung f\u{00FC}r Meetings") {
            HStack(spacing: 8) {
                Text("Modell")
                    .font(.ui(12))
                    .foregroundStyle(.secondary)
                Picker("", selection: $appState.appSettings.meetingSpeechModel) {
                    ForEach(MeetingSpeechModel.offered, id: \.self) { model in
                        Text(model.isInstalled ? model.displayName : "\(model.displayName) (nicht geladen)")
                            .tag(model)
                    }
                }
                .labelsHidden()
                .fixedSize()
                if choice == .cohere { BetaBadge() }
                Spacer(minLength: 8)
            }

            Text(explanation)
                .font(.ui(12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !choice.isInstalled {
                HStack(spacing: 8) {
                    Text("\(choice.displayName) ist noch nicht geladen. Unter Modelle ausw\u{00E4}hlen und installieren.")
                        .font(.ui(12))
                        .foregroundStyle(BlitztextTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Zu Modelle") { appState.settingsPane = .models }
                        .buttonStyle(.subtle)
                }
            }
        }
    }

    private var explanation: String {
        switch choice {
        case .parakeet:
            return "Schreibt Meetings und Live-Notizen mit, unabh\u{00E4}ngig vom Modell f\u{00FC}r Diktate. Seine Wortzeiten ordnen jedes Wort einer Person zu."
        case .cohere:
            return "Zum Ausprobieren: Die Wortzeiten von Cohere sind f\u{00FC}r Deutsch noch nicht gepr\u{00FC}ft. Fehlen Zeiten, scheitert die Auswertung, die Aufnahme bleibt erhalten und l\u{00E4}sst sich mit Parakeet erneut auswerten."
        }
    }
}

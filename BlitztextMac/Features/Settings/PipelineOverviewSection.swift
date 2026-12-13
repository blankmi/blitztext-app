import SwiftUI

/// "So arbeitet Blitztext": which model does what, as it is set up right now.
struct PipelineOverviewSection: View {
    @Bindable var appState: AppState

    var body: some View {
        SettingsSection(title: "So arbeitet Blitztext") {
            row(
                step: "1",
                title: "Spracherkennung",
                model: appState.selectedLocalModelDisplayName,
                detail: appState.selectedLocalModelIsInstalled
                    ? "Immer lokal auf diesem Mac. Die Sprache verl\u{00E4}sst ihn nie."
                    : "Noch nicht installiert. Unter Modelle, Spracherkennung laden.",
                ready: appState.selectedLocalModelIsInstalled
            )
            row(
                step: "2",
                title: "KI-Modi, Standard (Blitztext+, $%&!, :))",
                model: aiModel,
                detail: appState.someModeHasOwnModel ? aiDetail + " Eigene Modi k\u{00F6}nnen davon abweichen, siehe Modi." : aiDetail,
                ready: aiReady
            )
        }
    }

    private var aiReady: Bool {
        if case .localServer(let server) = appState.aiRoute { return server.isUsable }
        return appState.canRewrite
    }

    private var aiModel: String {
        switch appState.aiRoute {
        case .onDevice: return "Apple Intelligence"
        case .localServer(let server): return server.isUsable ? server.modelDescription : "\(server.kind.displayName), kein Modell gew\u{00E4}hlt"
        case .provider(let config): return config.provider.displayName
        case .none: return "Nicht eingerichtet"
        }
    }

    private var aiDetail: String {
        switch appState.aiRoute {
        case .onDevice:
            return "Lokal auf diesem Mac, ohne Internet."
        case .localServer(let server):
            return "Die Texte gehen nur an \(server.kind.displayName) auf diesem Mac, nie die Sprache."
        case .provider:
            // Must match the setting: with cursor context on, that text goes along too.
            return appState.appSettings.aiSeesFieldContext
                ? "\u{00DC}ber deinen API-Key. Der erkannte Text und der Text am Cursor gehen an den Anbieter, nie die Sprache."
                : "\u{00DC}ber deinen API-Key. Nur der erkannte Text geht an den Anbieter, nie die Sprache."
        case .none:
            return "Apple Intelligence einschalten, unter Modelle einen lokalen Modell-Server w\u{00E4}hlen oder einen Modell-Anbieter mit API-Key hinterlegen. Wortgenaues Diktieren geht auch ohne."
        }
    }

    private func row(step: String, title: String, model: String, detail: String, ready: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(step)
                .font(.ui(10.5, .bold))
                .foregroundStyle(BlitztextTheme.accent)
                .frame(width: 20, height: 20)
                .background(Circle().fill(BlitztextTheme.accent.opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.ui(12))
                    .foregroundStyle(.secondary)
                HStack(spacing: 5) {
                    Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.ui(12))
                        .foregroundStyle(ready ? BlitztextTheme.ready : BlitztextTheme.danger)
                    Text(model)
                        .font(.ui(12.5, .semibold))
                }
                Text(detail)
                    .font(.ui(12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

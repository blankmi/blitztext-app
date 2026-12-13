import SwiftUI

/// The choice at the top of "Lokales KI-Modell für Meetings": which model on this Mac
/// summarizes and writes the live notes, from the models downloaded in Blitztext and those
/// on the local model server (Einstellungen, Modelle).
struct MeetingModelPicker: View {
    @Bindable private var model = MeetingModel.shared
    @Bindable private var server = LocalServerSettings.shared
    private var store: LocalModelStore { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Modell")
                    .font(.ui(12))
                    .foregroundStyle(.secondary)
                Picker("", selection: $model.choice) {
                    Text("Automatisch").tag(MeetingModelChoice.automatic)
                    if !builtIn.isEmpty {
                        Section("In Blitztext geladen") {
                            ForEach(builtIn) { variant in
                                Text(variant.name).tag(MeetingModelChoice.builtIn(variant.id))
                            }
                        }
                    }
                    if let config = server.config, !server.modelNames.isEmpty {
                        Section("\(config.kind.displayName) auf diesem Mac") {
                            ForEach(server.modelNames, id: \.self) { name in
                                Text(name).tag(MeetingModelChoice.localServer(port: config.port, model: name))
                            }
                        }
                    }
                    // The saved choice stays selectable while the server is asked, and
                    // visible when its model or server is gone.
                    if let label = savedChoiceLabel {
                        Text(label).tag(model.choice)
                    }
                }
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 8)
                if server.config != nil {
                    if server.models == .searching {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Neu suchen") { Task { await server.refreshModels() } }
                            .buttonStyle(.subtle)
                    }
                }
            }

            Text(explanation)
                .font(.ui(12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let serverNote {
                Text(serverNote)
                    .font(.ui(11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: server.config.map { "\($0.kind.rawValue):\($0.port)" }) {
            if server.models == .unknown { await server.refreshModels() }
        }
    }

    private var builtIn: [LocalModelVariant] {
        LocalModelVariant.all.filter { store.state(of: $0) == .installed && $0.support() == .available }
    }

    /// The saved choice when it is not in the lists above.
    private var savedChoiceLabel: String? {
        switch model.choice {
        case .automatic:
            return nil
        case .builtIn(let id):
            guard !builtIn.contains(where: { $0.id == id }) else { return nil }
            return "\(LocalModelVariant.all.first { $0.id == id }?.name ?? id) (nicht verf\u{00FC}gbar)"
        case .localServer(let port, let name):
            guard model.choice.serverConfig(current: server.config) != nil else {
                return "\(name), Port \(port) (nicht verf\u{00FC}gbar)"
            }
            if server.modelNames.contains(name) { return nil }
            return server.models == .searching || server.models == .unknown ? name : "\(name) (nicht verf\u{00FC}gbar)"
        }
    }

    private var explanation: String {
        switch model.choice {
        case .automatic:
            return "Automatisch nimmt das gr\u{00F6}sste unten geladene Modell, sonst den lokalen Modell-Server (Einstellungen, Modelle), sonst Apple Intelligence."
        case .builtIn, .localServer:
            return "Ist das gew\u{00E4}hlte Modell nicht verf\u{00FC}gbar, nimmt Blitztext ein anderes auf diesem Mac und sagt das in der Zusammenfassung."
        }
    }

    private var serverNote: String? {
        guard let config = server.config else {
            return "Modelle aus Ollama oder LM Studio erscheinen hier, wenn unter Modelle ein lokaler Modell-Server eingerichtet ist."
        }
        if case .failed(let message) = server.models { return message }
        if config.kind == .lmStudio {
            return "F\u{00FC}r Verarbeitung nur auf diesem Mac LM Link in LM Studio deaktivieren."
        }
        return nil
    }
}

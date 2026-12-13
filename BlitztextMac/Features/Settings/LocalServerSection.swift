import SwiftUI

/// "Lokaler Modell-Server": Ollama or LM Studio on this Mac, its port and model. Meetings
/// can use it, and the AI modes when chosen under "Gerät zuerst".
struct LocalServerSection: View {
    @Bindable private var settings = LocalServerSettings.shared
    @State private var portInput = ""
    @FocusState private var portFocused: Bool
    @State private var testState: TestState = .idle

    private enum TestState: Equatable {
        case idle
        case testing
        case ok
        case failed(String)
    }

    var body: some View {
        SettingsSection(title: "Lokaler Modell-Server", isBeta: true) {
            Text("Optional. Ein Modell-Server auf diesem Mac, etwa Ollama oder LM Studio. Blitztext schickt die Texte nur an diesen Server auf diesem Mac und nie einen API-Key. Meetings k\u{00F6}nnen ihn nutzen, die KI-Modi, wenn du ihn unten unter KI-Modi w\u{00E4}hlst.")
                .font(.ui(12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("Server", selection: kindBinding) {
                Text("Keiner").tag(LocalServerKind?.none)
                ForEach(LocalServerKind.allCases) { kind in
                    Text(kind.displayName).tag(LocalServerKind?.some(kind))
                }
            }
            .controlSize(.small)

            if let config = settings.config {
                fields(config)
            }
        }
        .task(id: serverIdentity) {
            portInput = settings.config.map { String($0.port) } ?? ""
            await settings.refreshModels()
        }
        // A result belongs to the server and model it was tested with.
        .onChange(of: settings.config) { testState = .idle }
    }

    @ViewBuilder
    private func fields(_ config: LocalServerConfig) -> some View {
        HStack(spacing: 8) {
            Text("Port")
                .font(.ui(12))
                .foregroundStyle(.secondary)
            TextField(String(config.kind.defaultPort), text: $portInput)
                .textFieldStyle(.roundedBorder)
                .font(.ui(11.5))
                .frame(width: 80)
                .focused($portFocused)
                .onSubmit(commitPort)
                .onChange(of: portFocused) { _, focused in
                    if !focused { commitPort() }
                }
            Text("auf 127.0.0.1")
                .font(.ui(11))
                .foregroundStyle(.tertiary)
            if portInputIsInvalid {
                Text("1 bis 65535")
                    .font(.ui(11))
                    .foregroundStyle(BlitztextTheme.danger)
            }
        }

        HStack(spacing: 8) {
            Text("Modell")
                .font(.ui(12))
                .foregroundStyle(.secondary)
            Picker("", selection: modelBinding) {
                if config.model.isEmpty {
                    Text("Modell w\u{00E4}hlen").tag("")
                }
                ForEach(settings.modelNames, id: \.self) { name in
                    Text(name).tag(name)
                }
                // The saved model stays visible while the list loads or when it is gone.
                if !config.model.isEmpty, !settings.modelNames.contains(config.model) {
                    Text(settings.models == .searching || settings.models == .unknown ? config.model : "\(config.model) (nicht gefunden)")
                        .tag(config.model)
                }
            }
            .labelsHidden()
            .fixedSize()
            Spacer(minLength: 8)
            if settings.models == .searching {
                ProgressView().controlSize(.small)
            } else {
                Button("Neu suchen") { Task { await settings.refreshModels() } }
                    .buttonStyle(.subtle)
            }
        }

        if let note = modelsNote(config) {
            Text(note)
                .font(.ui(11.5))
                .foregroundStyle(settings.models.isFailure ? BlitztextTheme.danger : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        HStack(spacing: 8) {
            Button("Verbindung testen") { test(config) }
                .buttonStyle(SubtleButtonStyle())
                .disabled(testState == .testing || !config.isUsable)
            switch testState {
            case .idle: EmptyView()
            case .testing: ProgressView().controlSize(.small)
            case .ok: Label("Funktioniert", systemImage: "checkmark.circle.fill").foregroundStyle(BlitztextTheme.ready)
            case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(BlitztextTheme.danger)
            }
        }
        .font(.ui(10.5, .medium))

        if case .failed(let message) = testState {
            Text(message)
                .font(.ui(12))
                .foregroundStyle(BlitztextTheme.danger)
                .fixedSize(horizontal: false, vertical: true)
        }

        Text(privacyNote(config))
            .font(.ui(11))
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - State

    /// Kind and port: what decides which server answers.
    private var serverIdentity: String {
        settings.config.map { "\($0.kind.rawValue):\($0.port)" } ?? "none"
    }

    private var portInputIsInvalid: Bool {
        guard let port = Int(portInput.trimmingCharacters(in: .whitespaces)) else { return !portInput.isEmpty }
        return !LocalServerConfig.isValidPort(port)
    }

    private func modelsNote(_ config: LocalServerConfig) -> String? {
        switch settings.models {
        case .unknown, .searching:
            return nil
        case .failed(let message):
            return message
        case .found(let names):
            if names.isEmpty {
                return config.kind == .ollama
                    ? "Ollama l\u{00E4}uft, hat aber kein Modell, das Text schreibt und auf diesem Mac rechnet."
                    : "\(config.kind.displayName) l\u{00E4}uft, hat aber kein Modell, das Text schreibt."
            }
            return config.kind == .ollama
                ? "Aus Ollama erscheinen nur Modelle, die Text schreiben und auf diesem Mac rechnen. Embedding- und Cloud-Modelle fehlen deshalb."
                : nil
        }
    }

    private func privacyNote(_ config: LocalServerConfig) -> String {
        let check = "Vor jedem Text pr\u{00FC}ft Blitztext, welcher Server antwortet. Was der Server selbst mit dem Text macht, liegt bei ihm."
        switch config.kind {
        case .ollama: return check + " Cloud-Modelle von Ollama bekommen keinen Text."
        case .lmStudio: return check + " F\u{00FC}r Verarbeitung nur auf diesem Mac LM Link in LM Studio deaktivieren."
        }
    }

    // MARK: - Bindings and actions

    private var kindBinding: Binding<LocalServerKind?> {
        Binding(
            get: { settings.config?.kind },
            set: { kind in
                guard kind != settings.config?.kind else { return }
                // Another server: its own port and models. The AI modes stay with the local
                // server if they were; until a model is chosen they fail on this Mac rather
                // than go to a provider. "Keiner" ends that.
                let runsAIModes = settings.config?.runsAIModes ?? false
                settings.config = kind.map { LocalServerConfig(kind: $0, runsAIModes: runsAIModes) }
            }
        )
    }

    private var modelBinding: Binding<String> {
        Binding(
            get: { settings.config?.model ?? "" },
            set: { settings.config?.model = $0 }
        )
    }

    /// Takes the port once typing is done, so the list is asked once and not per keystroke.
    private func commitPort() {
        guard let port = Int(portInput.trimmingCharacters(in: .whitespaces)), LocalServerConfig.isValidPort(port) else { return }
        if settings.config?.port != port {
            settings.config?.port = port
        }
    }

    private func test(_ config: LocalServerConfig) {
        testState = .testing
        Task {
            let result: TestState
            do {
                try await LocalServerClient.testConnection(config)
                result = .ok
            } catch {
                result = .failed(error.localizedDescription)
            }
            // Changed meanwhile: the result is about another server or model.
            if settings.config == config { testState = result }
        }
    }
}

private extension LocalServerSettings.Models {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

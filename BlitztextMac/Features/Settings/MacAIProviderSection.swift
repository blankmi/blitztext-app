import SwiftUI

/// Optional provider for Blitztext+, $%&! and :), connected with the user's own API key.
struct MacAIProviderSection: View {
    @Bindable var appState: AppState

    @State private var keyInput = ""
    @State private var testState: TestState = .idle
    /// The result of "Als lokalen Server übernehmen"; shown after the provider is gone.
    @State private var transferState: TestState = .idle
    @State private var transferMessage: String?

    private enum TestState: Equatable {
        case idle
        case testing
        case ok
        case failed(String)
    }

    var body: some View {
        SettingsSection(title: "Modell-Anbieter") {
            Text("Optional. Ein eigener API-Key hilft, wenn auf diesem Mac kein passendes Modell l\u{00E4}uft oder mehr Qualit\u{00E4}t gefragt ist. Welches Modell die KI-Modi nutzen, steht oben unter KI-Modi und in jedem eigenen Modus.")
                .font(.ui(12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("Anbieter", selection: providerBinding) {
                Text("Keiner").tag(AIProvider?.none)
                ForEach(AIProvider.allCases) { provider in
                    Text(provider.displayName).tag(AIProvider?.some(provider))
                }
            }
            .controlSize(.small)

            if let transferMessage {
                Label(transferMessage, systemImage: "checkmark.circle.fill")
                    .font(.ui(12))
                    .foregroundStyle(BlitztextTheme.ready)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let config = appState.aiProvider {
                providerFields(config)
            }
        }
    }

    @ViewBuilder
    private func providerFields(_ config: AIProviderConfig) -> some View {
        let provider = config.provider

        HStack(spacing: 8) {
            SecureField(maskedKey(provider) ?? (provider.requiresAPIKey ? "API-Key einfügen" : "API-Key (optional)"), text: $keyInput)
                .textFieldStyle(.roundedBorder)
                .font(.ui(11.5))
            Button("Sichern") { saveKey(provider) }
                .buttonStyle(SubtleButtonStyle())
                .disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty)
        }

        HStack(spacing: 10) {
            if maskedKey(provider) != nil {
                Label("API-Key gespeichert", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(BlitztextTheme.ready)
                Button("Entfernen") {
                    APIKeyStore.delete(for: provider)
                    appState.aiKeyRevision += 1
                    testState = .idle
                }
                .buttonStyle(.plain)
                .foregroundStyle(BlitztextTheme.danger)
            }
            Spacer()
            if let url = provider.keyHelpURL {
                Link("Key erstellen", destination: url)
            }
        }
        .font(.ui(10.5, .medium))

        HStack(spacing: 8) {
            Text("Modell")
                .font(.ui(12))
                .foregroundStyle(.secondary)
            TextField(provider.defaultModel, text: modelBinding)
                .textFieldStyle(.roundedBorder)
                .font(.ui(11.5))
        }

        if provider == .custom {
            HStack(spacing: 8) {
                Text("Adresse")
                    .font(.ui(12))
                    .foregroundStyle(.secondary)
                TextField(provider.defaultBaseURL, text: baseURLBinding)
                    .textFieldStyle(.roundedBorder)
                    .font(.ui(11.5))
            }
            Text("OpenAI-kompatible Adresse, zum Beispiel ein Gateway im eigenen Netz.")
                .font(.ui(12))
                .foregroundStyle(.secondary)
            if AIClient.isAddressOnThisMac(config.baseURL) {
                localServerHint(config)
            }
            if AIClient.isInsecureAddress(appState.aiProvider?.baseURL ?? "") {
                Label(
                    "http:// zu einem anderen Rechner: Texte und API-Key gehen unverschlüsselt durchs Netz. Nur für ein Gateway im eigenen Netz sinnvoll.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.ui(12))
                .foregroundStyle(BlitztextTheme.danger)
                .fixedSize(horizontal: false, vertical: true)
            }
        }

        HStack(spacing: 8) {
            Button("Verbindung testen") { test(config) }
                .buttonStyle(SubtleButtonStyle())
                .disabled(testState == .testing)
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

        Label {
            Text("Wenn ein KI-Modus \(provider.displayName) nutzt, erh\u{00E4}lt der Anbieter den Text und gegebenenfalls den Cursor-Kontext. Die Sprache selbst bleibt auf diesem Mac. Es gelten die Bedingungen und Kosten des Anbieters. Der Key liegt im Schl\u{00FC}sselbund dieses Macs.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "arrow.up.forward.circle.fill")
                .foregroundStyle(BlitztextTheme.accent)
        }
        .font(.ui(12))
        .foregroundStyle(.secondary)
    }

    /// "Eigene Adresse" on this Mac: the local server is the better place. Taken over only
    /// on request and after the server said what it is; with a key or an address the local
    /// server cannot represent, it stays as it is.
    @ViewBuilder
    private func localServerHint(_ config: AIProviderConfig) -> some View {
        let port = LocalServerAPI.transferablePort(fromCustomAddress: config.baseURL)
        let canTransfer = port != nil && maskedKey(.custom) == nil && LocalServerSettings.shared.config == nil
        Text(canTransfer
             ? "F\u{00FC}r Ollama und LM Studio auf diesem Mac gibt es oben den lokalen Modell-Server. Dort bekommt der Server nie einen API-Key, und Blitztext pr\u{00FC}ft vor jedem Text, ob ein Cloud-Modell antwortet."
             : "F\u{00FC}r Ollama und LM Studio auf diesem Mac gibt es oben den lokalen Modell-Server.")
            .font(.ui(12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if canTransfer, let port {
            HStack(spacing: 8) {
                Button("Als lokalen Server \u{00FC}bernehmen") { transfer(config, port: port) }
                    .buttonStyle(SubtleButtonStyle())
                    .disabled(transferState == .testing)
                if transferState == .testing {
                    ProgressView().controlSize(.small)
                }
            }
            .font(.ui(10.5, .medium))
            if case .failed(let message) = transferState {
                Text(message)
                    .font(.ui(12))
                    .foregroundStyle(BlitztextTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Bindings

    private var providerBinding: Binding<AIProvider?> {
        Binding(
            get: { appState.aiProvider?.provider },
            set: { provider in
                keyInput = ""
                testState = .idle
                transferState = .idle
                transferMessage = nil
                appState.aiProvider = provider.map { AIProviderConfig(provider: $0) }
            }
        )
    }

    private var modelBinding: Binding<String> {
        Binding(
            get: { appState.aiProvider?.model ?? "" },
            set: { appState.aiProvider?.model = $0.trimmingCharacters(in: .whitespaces) }
        )
    }

    private var baseURLBinding: Binding<String> {
        Binding(
            get: { appState.aiProvider?.baseURL ?? "" },
            set: { appState.aiProvider?.baseURL = $0.trimmingCharacters(in: .whitespaces) }
        )
    }

    // MARK: - Actions

    private func maskedKey(_ provider: AIProvider) -> String? {
        _ = appState.aiKeyRevision
        return APIKeyStore.maskedKey(for: provider)
    }

    private func saveKey(_ provider: AIProvider) {
        // The Keychain can refuse the write (locked keychain, no entitlement). Say so instead
        // of clearing the field and looking as if the key were stored.
        guard APIKeyStore.save(keyInput, for: provider) else {
            testState = .failed("Der Key konnte nicht im Schlüsselbund gespeichert werden.")
            return
        }
        keyInput = ""
        appState.aiKeyRevision += 1
        testState = .idle
    }

    /// Moves "Eigene Adresse" to the local server once the server answers as Ollama or LM
    /// Studio and the model passes its checks. The AI modes keep going where they went: to
    /// this server when they went to the provider, else to Apple Intelligence.
    private func transfer(_ config: AIProviderConfig, port: Int) {
        transferState = .testing
        Task {
            do {
                let kind = try await LocalServerClient.identify(port: port)
                let engine = appState.appSettings.rewriteEngine
                let aiModesWentHere = engine == .provider || !TextRewriter.isLocalAvailable
                let server = LocalServerConfig(kind: kind, port: port, model: config.model, runsAIModes: aiModesWentHere)
                try await LocalServerClient.verify(server, checksModel: true)
                // Changed while the server answered: leave the newer settings alone.
                guard appState.aiProvider == config, maskedKey(.custom) == nil, LocalServerSettings.shared.config == nil,
                      appState.appSettings.rewriteEngine == engine
                else {
                    transferState = .failed("Nicht \u{00FC}bernommen: Die Einstellungen haben sich inzwischen ge\u{00E4}ndert.")
                    return
                }
                LocalServerSettings.shared.config = server
                if engine == .provider {
                    appState.appSettings.rewriteEngine = .automatic
                }
                appState.aiProvider = nil
                transferState = .idle
                testState = .idle
                transferMessage = "\(server.modelDescription) ist jetzt der lokale Modell-Server. "
                    + (aiModesWentHere
                       ? "Die KI-Modi laufen weiter dar\u{00FC}ber, jetzt unter \u{201E}\(TextRewriter.Engine.automatic.displayName)\u{201C}."
                       : "Die KI-Modi bleiben bei Apple Intelligence.")
            } catch {
                transferState = .failed("Nicht \u{00FC}bernommen: \(error.localizedDescription)")
            }
        }
    }

    private func test(_ config: AIProviderConfig) {
        testState = .testing
        Task {
            do {
                try await AIClient.testConnection(config: config)
                testState = .ok
            } catch {
                testState = .failed(error.localizedDescription)
            }
        }
    }
}

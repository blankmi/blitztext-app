import Foundation

/// Which model on this Mac summarizes meetings and writes the live notes. Automatic is the
/// order from before there was a choice: a model downloaded in Blitztext, the local model
/// server, Apple Intelligence.
enum MeetingModelChoice: Codable, Hashable, Sendable {
    case automatic
    /// A model downloaded in Blitztext, by `LocalModelVariant.id`.
    case builtIn(String)
    /// A model on the local model server. The port is part of the choice: another port is
    /// another server, where the same name may be another model.
    case localServer(port: Int, model: String)

    private static let defaultsKey = "MeetingModelChoice"

    static func load(from defaults: UserDefaults = .standard) -> MeetingModelChoice {
        guard let data = defaults.data(forKey: defaultsKey),
              let choice = try? JSONDecoder().decode(MeetingModelChoice.self, from: data)
        else { return .automatic }
        return choice
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    /// The server config for a server choice, when the server set up now is the one chosen;
    /// nil when the port changed since.
    func serverConfig(current: LocalServerConfig?) -> LocalServerConfig? {
        guard case .localServer(let port, let model) = self, var config = current, config.port == port else { return nil }
        config.model = model
        return config
    }
}

/// One way to run the meeting model, in the order it is tried. Apple Intelligence is not in
/// the list: callers fall back to it last.
enum MeetingCandidate: Equatable {
    case builtIn(LocalModelVariant)
    case localServer(LocalServerConfig)
    /// "Eigene Adresse" on this Mac, set up before the local server existed. Keeps working
    /// until it is taken over, checked at its own address and without redirects.
    /// `knownOllama`: Ollama's standard address or the port of the Ollama set up as local
    /// server, so the cloud check is required whatever the server answers otherwise.
    case legacyServer(AIProviderConfig, knownOllama: Bool)

    var name: String {
        switch self {
        case .builtIn(let variant): return variant.name
        case .localServer(let config): return config.modelDescription
        case .legacyServer(let config, _): return config.model
        }
    }

    var isServer: Bool {
        if case .builtIn = self { return false }
        return true
    }

    /// The order: the chosen model, the largest downloaded model, the local server, the old
    /// "Eigene Adresse". Each server model once: an old address with no key that reaches a
    /// model already in the list is left out, so it cannot slip past that model's check.
    static func list(
        chosenBuiltIn: LocalModelVariant?,
        chosenServer: LocalServerConfig?,
        preferredBuiltIn: LocalModelVariant?,
        server: LocalServerConfig?,
        legacy: AIProviderConfig?,
        legacyHasKey: Bool
    ) -> [MeetingCandidate] {
        var list: [MeetingCandidate] = []
        func reachesListedModel(port: Int, model: String) -> Bool {
            list.contains { if case .localServer(let listed) = $0 { return listed.port == port && listed.model == model } else { return false } }
        }
        if let chosenBuiltIn { list.append(.builtIn(chosenBuiltIn)) }
        if let chosenServer { list.append(.localServer(chosenServer)) }
        if let preferredBuiltIn, !list.contains(.builtIn(preferredBuiltIn)) { list.append(.builtIn(preferredBuiltIn)) }
        if let server, server.isUsable, !reachesListedModel(port: server.port, model: server.model) {
            list.append(.localServer(server))
        }
        if let legacy {
            let duplicate = !legacyHasKey
                && LocalServerAPI.transferablePort(fromCustomAddress: legacy.baseURL).map { reachesListedModel(port: $0, model: legacy.model) } == true
            let port = LocalServerAPI.transferablePort(fromCustomAddress: legacy.baseURL)
            let knownOllama = LocalServerAPI.isOllamaStandardEndpoint(legacy.baseURL)
                || (server?.kind == .ollama && port != nil && port == server?.port)
            if !duplicate { list.append(.legacyServer(legacy, knownOllama: knownOllama)) }
        }
        return list
    }

    /// For the servers: checks the server and the model, then sends. Fails before any text
    /// goes out when the server is not what it should be.
    func complete(instruction: String, text: String, transport: @escaping AIClient.Transport = LocalServerClient.noRedirects) async throws -> String {
        switch self {
        case .builtIn:
            preconditionFailure("A downloaded model is loaded by the caller.")
        case .localServer(let config):
            return try await LocalServerClient.complete(instruction: instruction, text: text, config: config, transport: transport)
        case .legacyServer(let config, let knownOllama):
            return try await LocalServerClient.completeLegacy(instruction: instruction, text: text, config: config, knownOllama: knownOllama,
                                                              key: legacyKey(config), transport: transport)
        }
    }

    /// The checks of `complete` without sending text, before the live notes start. Asks for
    /// the model too, so a deleted model falls through to the next one.
    func verify(transport: @escaping AIClient.Transport = LocalServerClient.noRedirects) async throws {
        switch self {
        case .builtIn: return
        case .localServer(let config): try await LocalServerClient.verify(config, checksModel: true, transport: transport)
        case .legacyServer(let config, let knownOllama):
            try await LocalServerClient.verifyLegacy(config, knownOllama: knownOllama, key: legacyKey(config), transport: transport)
        }
    }

    /// The key "Eigene Adresse" sends anyway, so the checks reach a server behind authentication.
    private func legacyKey(_ config: AIProviderConfig) -> String? {
        APIKeyStore.key(for: config.provider)
    }
}

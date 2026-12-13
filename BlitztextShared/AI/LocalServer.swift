import Foundation

/// A model server on this Mac that Blitztext talks to without a key: Ollama or LM Studio.
/// The kind only gives the default port and the name; what the server is, it says itself
/// (`LocalServerAPI.identity`).
enum LocalServerKind: String, Codable, CaseIterable, Identifiable {
    case ollama
    case lmStudio

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ollama: return "Ollama"
        case .lmStudio: return "LM Studio"
        }
    }

    var defaultPort: Int {
        switch self {
        case .ollama: return 11434
        case .lmStudio: return 1234
        }
    }
}

/// The server, its port and the model chosen for it. The host is always 127.0.0.1, so the
/// first hop never leaves the Mac. What the server does with a request (LM Studio's LM Link
/// can pass it on) is beyond Blitztext; the settings say so.
struct LocalServerConfig: Codable, Equatable, Sendable {
    var kind: LocalServerKind
    var port: Int
    /// Empty until a model is chosen.
    var model: String
    /// Under "Gerät zuerst", the AI modes run on this server instead of Apple Intelligence.
    var runsAIModes: Bool

    init(kind: LocalServerKind, port: Int? = nil, model: String = "", runsAIModes: Bool = false) {
        self.kind = kind
        self.port = port ?? kind.defaultPort
        self.model = model
        self.runsAIModes = runsAIModes
    }

    static func isValidPort(_ port: Int) -> Bool { (1...65_535).contains(port) }

    var address: String { "http://127.0.0.1:\(port)" }
    /// The OpenAI-compatible part, for chat.
    var chatBaseURL: String { address + "/v1" }
    /// "gemma-3-27b in LM Studio".
    var modelDescription: String { "\(model) in \(kind.displayName)" }
    var isUsable: Bool { Self.isValidPort(port) && !model.isEmpty }
}

enum LocalServerStore {
    private static let configKey = "LocalServerStore.config"

    /// The server set up under Modelle, nil for none. Only the Mac has one.
    static var config: LocalServerConfig? {
        get {
            #if os(macOS)
            guard let data = UserDefaults.standard.data(forKey: configKey) else { return nil }
            return try? JSONDecoder().decode(LocalServerConfig.self, from: data)
            #else
            return nil
            #endif
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: configKey)
            } else {
                UserDefaults.standard.removeObject(forKey: configKey)
            }
        }
    }

    /// The server the AI modes use under "Gerät zuerst", when the user chose it. Also without
    /// a model yet: the AI modes then fail on this Mac instead of going to a provider.
    static var forAIModes: LocalServerConfig? {
        guard let config, config.runsAIModes else { return nil }
        return config
    }
}

/// Reading the servers' answers. Pure, so the rules that keep text off cloud models are
/// tested without a server.
enum LocalServerAPI {
    enum Identity: Equatable {
        case ollama
        case lmStudio
        /// Neither answers clearly: timeout, server error, an unknown reply. No text goes there.
        case unclear
    }

    /// What LM Studio (0.4.31) answers to `GET /api/tags`: status 200 and this error.
    static let lmStudioUnknownTags = "Unexpected endpoint or method. (GET /api/tags)"

    /// From `GET /api/tags`. A valid Ollama list (even an empty one) means Ollama, LM Studio's
    /// exact answer to an unknown path means LM Studio. A generic error is no proof: Ollama
    /// itself answers errors as `{"error": …}`.
    static func identity(tagsStatus status: Int, data: Data) -> Identity {
        if status == 200, ollamaModelNames(fromTags: data) != nil { return .ollama }
        guard [200, 404].contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["models"] == nil,
              (json["error"] as? String) == lmStudioUnknownTags
        else { return .unclear }
        return .lmStudio
    }

    /// LM Studio's answer to a path it does not have: 404, or status 200 with its error.
    static func isUnsupportedEndpoint(status: Int, data: Data) -> Bool {
        if status == 404 { return true }
        guard status == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? String
        else { return false }
        return error.hasPrefix("Unexpected endpoint or method.")
    }

    /// Model names from Ollama's `GET /api/tags`, sorted; nil when the answer is no such list.
    static func ollamaModelNames(fromTags data: Data) -> [String]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]]
        else { return nil }
        let names = models.compactMap { $0["name"] as? String }
        guard names.count == models.count else { return nil }
        return sorted(names)
    }

    /// Text models from LM Studio's `GET /api/v1/models` (`type` "llm", by `key`); nil when the
    /// answer is no such list. LM Studio lists its embedding models there too.
    static func lmStudioTextModels(from data: Data) -> [String]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]]
        else { return nil }
        return sorted(models.compactMap { ($0["type"] as? String) == "llm" ? $0["key"] as? String : nil })
    }

    /// Model ids from the OpenAI-compatible `GET /v1/models`, for an LM Studio without the
    /// native list. Embedding models cannot be told apart there.
    static func openAIModelIDs(from data: Data) -> [String]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["data"] as? [[String: Any]]
        else { return nil }
        return sorted(models.compactMap { $0["id"] as? String })
    }

    enum ModelCheck: Equatable {
        case usable
        /// A cloud model Ollama only forwards (https://docs.ollama.com/cloud): the text
        /// would leave the Mac.
        case remote
        /// An embedding model like bge-m3, which cannot write text.
        case cannotWriteText
        /// No description of an Ollama model, e.g. an error or another server's answer.
        case unreadable
    }

    /// From Ollama's `POST /api/show`. Ollama before 0.6 names no capabilities; such a model
    /// counts as usable, but the answer must still describe a model: LM Studio answers this
    /// path with status 200 and an error.
    static func check(show data: Data) -> ModelCheck {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["error"] == nil
        else { return .unreadable }
        if json["remote_host"] != nil || json["remote_model"] != nil { return .remote }
        if let capabilities = json["capabilities"] as? [String] {
            return capabilities.contains("completion") ? .usable : .cannotWriteText
        }
        let describesModel = ["details", "modelfile", "model_info", "template", "parameters"].contains { json[$0] != nil }
        return describesModel ? .usable : .unreadable
    }

    /// True for Ollama's own address on this Mac, however it is written (localhost,
    /// 127.0.0.1 or ::1, with or without a trailing slash). For "Eigene Adresse" set up
    /// before the local server existed: text sent there gets the same cloud check.
    static func isOllamaStandardEndpoint(_ baseURL: String) -> Bool {
        guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host?.lowercased(), ["localhost", "127.0.0.1", "::1"].contains(host),
              url.port == 11434
        else { return false }
        return url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "v1"
    }

    /// The port of an "Eigene Adresse" that the local server can take over as it is: no key,
    /// http to localhost or 127.0.0.1 with a port, path /v1. Other loopback addresses (::1,
    /// 127.0.0.2) might be another service than the one at 127.0.0.1.
    static func transferablePort(fromCustomAddress baseURL: String) -> Int? {
        guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "http",
              let host = url.host?.lowercased(), ["localhost", "127.0.0.1"].contains(host),
              let port = url.port, LocalServerConfig.isValidPort(port),
              url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "v1",
              url.query == nil, url.user == nil
        else { return nil }
        return port
    }

    private static func sorted(_ names: [String]) -> [String] {
        names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// Talks to the local server: no key, no redirects, and before any text goes out the server
/// has to say what it is, and an Ollama model has to run on this Mac.
enum LocalServerClient {
    enum Failure: LocalizedError, Equatable {
        case unreachable(LocalServerKind, Int)
        case unclear(Int)
        /// "Eigene Adresse" on this Mac, set up before the local server existed.
        case addressUnreachable(String)
        case noModel
        case missing(String)
        case remote(String)
        case cannotWriteText(String)

        var errorDescription: String? {
            switch self {
            case .unreachable(let kind, let port):
                return "\(kind.displayName) antwortet nicht unter Port \(port). L\u{00E4}uft \(kind.displayName)?"
            case .unclear(let port):
                return "Unter Port \(port) antwortet weder Ollama noch LM Studio eindeutig. Blitztext schickt deshalb keinen Text dorthin."
            case .addressUnreachable(let address):
                return "Unter \(address) antwortet der Modell-Server nicht eindeutig. Blitztext schickt deshalb keinen Text dorthin."
            case .noModel:
                return "F\u{00FC}r den lokalen Modell-Server ist noch kein Modell gew\u{00E4}hlt (Einstellungen, Modelle)."
            case .missing(let model):
                return "\(model) ist auf dem lokalen Server nicht installiert."
            case .remote(let model):
                return "\(model) l\u{00E4}uft in der Ollama-Cloud. Blitztext schickt Texte nur an Modelle, die auf diesem Mac rechnen."
            case .cannotWriteText(let model):
                return "\(model) kann keinen Text schreiben."
            }
        }
    }

    /// The server's text models, for the pickers. Ollama's are checked one by one, so cloud
    /// and embedding models are left out.
    static func models(of config: LocalServerConfig, transport: @escaping AIClient.Transport = noRedirects) async throws -> [String] {
        let tags = try await get("/api/tags", config, transport: transport)
        switch LocalServerAPI.identity(tagsStatus: tags.status, data: tags.data) {
        case .unclear:
            throw Failure.unclear(config.port)
        case .ollama:
            var usable: [String] = []
            for name in LocalServerAPI.ollamaModelNames(fromTags: tags.data) ?? [] {
                if (try? await checkOllama(model: name, config, transport: transport)) != nil {
                    usable.append(name)
                }
            }
            return usable
        case .lmStudio:
            let native = try await get("/api/v1/models", config, transport: transport)
            if native.status == 200, let models = LocalServerAPI.lmStudioTextModels(from: native.data) {
                return models
            }
            // Only an LM Studio without the native list; a server error is no reason to
            // offer embedding models too.
            guard LocalServerAPI.isUnsupportedEndpoint(status: native.status, data: native.data) else {
                throw Failure.unclear(config.port)
            }
            let compatible = try await get("/v1/models", config, transport: transport)
            guard compatible.status == 200, let models = LocalServerAPI.openAIModelIDs(from: compatible.data) else {
                throw Failure.unclear(config.port)
            }
            return models
        }
    }

    /// What answers on a port, for taking over an "Eigene Adresse". Unclear answers throw.
    static func identify(port: Int, transport: @escaping AIClient.Transport = noRedirects) async throws -> LocalServerKind {
        let probe = LocalServerConfig(kind: .ollama, port: port)
        let tags = try await get("/api/tags", probe, transport: transport)
        switch LocalServerAPI.identity(tagsStatus: tags.status, data: tags.data) {
        case .ollama: return .ollama
        case .lmStudio: return .lmStudio
        case .unclear: throw Failure.unclear(port)
        }
    }

    /// Checked right before any text goes out. Labelled Ollama: the model must be an Ollama
    /// model on this Mac. Labelled LM Studio: the server must say so; if it turns out to be
    /// Ollama, the Ollama check applies.
    /// - Parameter checksModel: Also asks LM Studio whether it has the model, e.g. before the
    ///   live notes start or a transfer. Ollama's check covers that anyway.
    static func verify(_ config: LocalServerConfig, checksModel: Bool = false, transport: @escaping AIClient.Transport = noRedirects) async throws {
        guard config.isUsable else { throw Failure.noModel }
        switch config.kind {
        case .ollama:
            try await checkOllama(model: config.model, config, transport: transport)
        case .lmStudio:
            let tags = try await get("/api/tags", config, transport: transport)
            switch LocalServerAPI.identity(tagsStatus: tags.status, data: tags.data) {
            case .ollama:
                try await checkOllama(model: config.model, config, transport: transport)
            case .lmStudio:
                if checksModel {
                    let names = try await models(of: config, transport: transport)
                    guard names.contains(config.model) else { throw Failure.missing(config.model) }
                }
            case .unclear:
                throw Failure.unclear(config.port)
            }
        }
    }

    // MARK: - "Eigene Adresse" on this Mac

    /// The checks for an "Eigene Adresse" on this Mac from before the local server, at its own
    /// address. A known Ollama (its standard address, or the port of the Ollama set up as local
    /// server) must pass /api/show. Elsewhere, Ollama's answer leads to the same check; LM
    /// Studio's answer or a plain 404 (mlx_lm, llama.cpp) lets the text through as before.
    /// Anything else, including redirects, auth errors and an unknown 200, sends nothing.
    /// - Parameter key: The stored key, so a server behind authentication answers the checks.
    static func verifyLegacy(_ config: AIProviderConfig, knownOllama: Bool, key: String?, transport: @escaping AIClient.Transport = noRedirects) async throws {
        guard let origin = origin(of: config.baseURL) else { throw Failure.addressUnreachable(config.baseURL) }
        func probe(_ path: String, body: [String: Any]?) async throws -> (data: Data, status: Int) {
            do {
                return try await send(origin + path, body: body, key: key, transport: transport)
            } catch {
                throw Failure.addressUnreachable(origin)
            }
        }
        if !knownOllama {
            let tags = try await probe("/api/tags", body: nil)
            switch LocalServerAPI.identity(tagsStatus: tags.status, data: tags.data) {
            case .ollama: break
            case .lmStudio: return
            case .unclear:
                guard tags.status == 404 else { throw Failure.addressUnreachable(origin) }
                return
            }
        }
        let show = try await probe("/api/show", body: ["model": config.model])
        guard show.status != 404 else { throw Failure.missing(config.model) }
        guard show.status == 200 else { throw Failure.addressUnreachable(origin) }
        switch LocalServerAPI.check(show: show.data) {
        case .usable: return
        case .remote: throw Failure.remote(config.model)
        case .cannotWriteText: throw Failure.cannotWriteText(config.model)
        case .unreadable: throw Failure.addressUnreachable(origin)
        }
    }

    /// Sends as "Eigene Adresse" did, with its key if one is stored, but checked first and
    /// without redirects.
    static func completeLegacy(instruction: String, text: String, config: AIProviderConfig, knownOllama: Bool, key: String?, transport: @escaping AIClient.Transport = noRedirects) async throws -> String {
        try await verifyLegacy(config, knownOllama: knownOllama, key: key, transport: transport)
        return try await AIClient.complete(instruction: instruction, text: text, config: config, transport: transport)
    }

    /// "http://[::1]:8080" for "http://[::1]:8080/v1".
    static func origin(of baseURL: String) -> String? {
        guard var components = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.host?.isEmpty == false
        else { return nil }
        components.path = ""
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        return components.string
    }

    static func complete(instruction: String, text: String, config: LocalServerConfig, transport: @escaping AIClient.Transport = noRedirects) async throws -> String {
        try await verify(config, transport: transport)
        return try await AIClient.completeOnThisMac(instruction: instruction, text: text, model: config.model, baseURL: config.chatBaseURL, transport: transport)
    }

    static func testConnection(_ config: LocalServerConfig) async throws {
        _ = try await complete(instruction: "Antworte nur mit OK.", text: "Test", config: config)
    }

    /// The cloud check for a model at Ollama's address, also for "Eigene Adresse" from
    /// before the local server existed.
    static func checkOllama(model: String, _ config: LocalServerConfig, transport: @escaping AIClient.Transport = noRedirects) async throws {
        let show = try await request("/api/show", config, body: ["model": model], transport: transport)
        switch show.status {
        case 200: break
        case 404: throw Failure.missing(model)
        default: throw Failure.unclear(config.port)
        }
        switch LocalServerAPI.check(show: show.data) {
        case .usable: return
        case .remote: throw Failure.remote(model)
        case .cannotWriteText: throw Failure.cannotWriteText(model)
        case .unreadable: throw Failure.unclear(config.port)
        }
    }

    // MARK: - Requests

    /// URLSession without redirects: a server checked once must not hand the text to
    /// another, not even on this Mac.
    static let noRedirects: AIClient.Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request, delegate: RedirectRefusal())
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private final class RedirectRefusal: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            nil
        }
    }

    private static func get(_ path: String, _ config: LocalServerConfig, transport: AIClient.Transport) async throws -> (data: Data, status: Int) {
        try await request(path, config, body: nil, transport: transport)
    }

    private static func request(_ path: String, _ config: LocalServerConfig, body: [String: Any]?, transport: AIClient.Transport) async throws -> (data: Data, status: Int) {
        guard LocalServerConfig.isValidPort(config.port) else { throw Failure.unreachable(config.kind, config.port) }
        do {
            return try await send(config.address + path, body: body, key: nil, transport: transport)
        } catch {
            throw Failure.unreachable(config.kind, config.port)
        }
    }

    private static func send(_ address: String, body: [String: Any]?, key: String?, transport: AIClient.Transport) async throws -> (data: Data, status: Int) {
        guard let url = URL(string: address) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        if let key {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, status) = try await transport(request)
        return (data, status)
    }
}

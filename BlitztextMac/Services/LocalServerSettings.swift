import Foundation
import Observation

/// The local model server as the settings show it: the saved config, observable, and the
/// models the server offers. Saved in `LocalServerStore`, which the AI modes read.
@Observable
@MainActor
final class LocalServerSettings {
    enum Models: Equatable {
        case unknown
        case searching
        case found([String])
        case failed(String)
    }

    static let shared = LocalServerSettings()

    var config: LocalServerConfig? = LocalServerStore.config {
        didSet {
            LocalServerStore.config = config
            // Another server or port offers other models; the model alone keeps the list.
            if oldValue?.kind != config?.kind || oldValue?.port != config?.port {
                models = .unknown
            }
        }
    }

    private(set) var models: Models = .unknown

    var modelNames: [String] {
        if case .found(let names) = models { return names }
        return []
    }

    /// Asks the server set up now for its text models.
    func refreshModels() async {
        guard let config, LocalServerConfig.isValidPort(config.port) else {
            models = .unknown
            return
        }
        models = .searching
        do {
            let names = try await LocalServerClient.models(of: config)
            // The setting may have changed while the server answered.
            guard self.config?.kind == config.kind, self.config?.port == config.port else { return }
            models = .found(names)
        } catch {
            guard self.config?.kind == config.kind, self.config?.port == config.port else { return }
            models = .failed(error.localizedDescription)
        }
    }
}

import Foundation
import Observation

/// The model choice for meetings (Einstellungen, Meeting) and the order in which models on
/// this Mac are tried. Never a cloud provider.
@Observable
@MainActor
final class MeetingModel {
    typealias Candidate = MeetingCandidate

    static let shared = MeetingModel()

    var choice: MeetingModelChoice = .load() {
        didSet { choice.save() }
    }

    /// What to try, first to last, and why the chosen model is left out when it is.
    func candidates() -> (list: [Candidate], skipped: String?) {
        let server = LocalServerSettings.shared.config
        var chosenBuiltIn: LocalModelVariant?
        var chosenServer: LocalServerConfig?
        var skipped: String?
        switch choice {
        case .automatic:
            break
        case .builtIn(let id):
            if let variant = LocalModelVariant.all.first(where: { $0.id == id }),
               LocalModelStore.shared.state(of: variant) == .installed, variant.support() == .available {
                chosenBuiltIn = variant
            } else {
                let name = LocalModelVariant.all.first { $0.id == id }?.name ?? id
                skipped = "\(name) ist nicht mehr geladen."
            }
        case .localServer(let port, let model):
            chosenServer = choice.serverConfig(current: server)
            if chosenServer == nil {
                skipped = "\(model) (Port \(port)) ist nicht mehr als lokaler Modell-Server eingerichtet."
            }
        }
        let legacy = AIClient.providerOnThisMac
        let list = Candidate.list(
            chosenBuiltIn: chosenBuiltIn,
            chosenServer: chosenServer,
            preferredBuiltIn: LocalModelStore.shared.preferredInstalled,
            server: server,
            legacy: legacy,
            legacyHasKey: legacy != nil && APIKeyStore.key(for: .custom) != nil
        )
        return (list, skipped)
    }
}

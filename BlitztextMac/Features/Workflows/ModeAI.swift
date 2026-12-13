import Foundation

/// Which model and which context a mode's AI step gets, and how the settings describe it.
/// Pure, so the rules are tested without AppState. Own modes can override the settings
/// "KI-Modi" and "KI-Modi sehen den Text am Cursor" (`CustomMode.model`,
/// `CustomMode.seesFieldContext`); the built-in modes follow them.
enum ModeAI {
    /// The mode's own model, nil for Standard and for the built-in modes.
    static func choice(for type: WorkflowType, modes: [CustomMode]) -> ModeModel? {
        guard let id = type.customModeID else { return nil }
        return modes.first { $0.id == id }?.model
    }

    /// Whether the mode's AI step gets the text around the cursor.
    static func seesFieldContext(_ type: WorkflowType, modes: [CustomMode], global: Bool) -> Bool {
        guard let id = type.customModeID else { return global }
        return modes.first { $0.id == id }?.seesFieldContext ?? global
    }

    /// The field is read for fitting the insertion or for the AI context; a mode that opted
    /// out of the context is not read for it.
    static func readsField(fitsToSurroundingText: Bool, seesFieldContext: Bool) -> Bool {
        fitsToSurroundingText || seesFieldContext
    }

    // MARK: - Descriptions

    /// One sentence on where the text goes on this route, for every place that says it.
    /// A local server is only the first hop: what it does with the text is up to it.
    static func routeSentence(_ route: TextRewriter.Route, seesFieldContext: Bool) -> String? {
        switch route {
        case .onDevice:
            return "L\u{00E4}uft mit Apple Intelligence auf diesem Mac. Der Text verl\u{00E4}sst den Mac nicht."
        case .localServer(let server):
            return "Blitztext sendet den Text an \(server.modelDescription) auf diesem Mac. Ob der Server ihn weiterleitet, h\u{00E4}ngt von seinen Einstellungen ab."
        case .provider(let config):
            return seesFieldContext
                ? "L\u{00E4}uft \u{00FC}ber deinen Modell-Anbieter (\(config.provider.displayName)). Der erkannte Text und der Text am Cursor gehen an den Anbieter."
                : "L\u{00E4}uft \u{00FC}ber deinen Modell-Anbieter (\(config.provider.displayName)). Der erkannte Text geht an den Anbieter."
        case .none:
            return nil
        }
    }

    static let missingModelText = "Braucht Apple Intelligence, einen lokalen Modell-Server oder einen API-Key unter Modelle."

    /// Where an own mode's instruction runs, from its choice and the route that choice
    /// resolves to. An unavailable explicit choice names what is missing.
    static func note(choice: ModeModel?, route: TextRewriter.Route, seesFieldContext: Bool) -> (text: String, isProblem: Bool) {
        if case .localServer(let server) = route, server.model.isEmpty {
            return ("\(server.kind.displayName) ist gew\u{00E4}hlt, aber noch kein Modell. Unter Modelle ein Modell w\u{00E4}hlen.", true)
        }
        if let sentence = routeSentence(route, seesFieldContext: seesFieldContext) {
            return (choice == nil ? "Standard: \(sentence)" : sentence, false)
        }
        if let choice {
            return (TextRewriter.unavailableMessage(for: choice) + " Bis dahin l\u{00E4}sst sich der Modus nicht starten.", true)
        }
        return (missingModelText + " Bis dahin l\u{00E4}sst sich der Modus nicht starten.", true)
    }

    /// The name in the model picker: the configured server's kind, never a fixed name.
    static func pickerLabel(_ choice: ModeModel?, server: LocalServerConfig?, provider: AIProviderConfig?) -> String {
        switch choice {
        case nil: return "Standard"
        case .appleIntelligence: return "Apple Intelligence"
        case .localServer(let model):
            return "\(model) in \(server?.kind.displayName ?? "lokalem Server")"
        case .provider:
            return provider.map { "Modell-Anbieter (\($0.provider.displayName))" } ?? "Modell-Anbieter"
        }
    }
}

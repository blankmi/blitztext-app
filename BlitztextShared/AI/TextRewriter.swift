import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Rewrites a transcript with an instruction. Local first: Apple Foundation Models
/// on the device when available (iOS 26 / macOS 26 with Apple Intelligence), otherwise
/// the provider the user connected with their own API key.
enum TextRewriter {
    enum Engine: String, Codable, CaseIterable, Identifiable {
        /// On the device when possible, otherwise the connected provider.
        case automatic
        /// Always the connected provider (larger model, text leaves the device).
        case provider

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .automatic: return "Gerät zuerst"
            case .provider: return "Immer Modell-Anbieter"
            }
        }

        // Settings saved by builds with the Blitztext server decode as "server".
        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = raw == Engine.provider.rawValue || raw == "server" ? .provider : .automatic
        }
    }

    /// What the AI step does with the transcript.
    enum Purpose {
        /// Writes new text from it: own modes like „Antworten“, meeting summaries.
        case generate
        /// Edits what was said and never answers it: the built-in modes. The transcript goes
        /// to the model framed as material, and the result is checked (`RewriteGuard`).
        case editTranscript
    }

    enum Availability: Equatable {
        case available
        case unavailable(String)
    }

    enum RewriteError: LocalizedError {
        case noModel
        /// Apple Intelligence on the device gave up, in words for the user.
        case onDevice(String)
        /// A provider is set up, but the user has not allowed sending text to it.
        case noConsent(String)
        /// A built-in mode got back something that is no edit of the transcript.
        case notEdited(String)
        /// The model an own mode picked is not set up; nothing else is asked instead.
        case choiceUnavailable(ModeModel)

        var errorDescription: String? {
            switch self {
            case .noModel:
                return "Für diesen Modus braucht Blitztext Apple Intelligence, einen lokalen Modell-Server oder einen API-Key in den Einstellungen."
            case .onDevice(let message), .noConsent(let message), .notEdited(let message):
                return message
            case .choiceUnavailable(let choice):
                return TextRewriter.unavailableMessage(for: choice)
            }
        }
    }

    static var localAvailability: Availability {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(.deviceNotEligible):
                return .unavailable("Dieses Gerät unterstützt Apple Intelligence nicht.")
            case .unavailable(.appleIntelligenceNotEnabled):
                return .unavailable("Apple Intelligence ist in den Systemeinstellungen ausgeschaltet.")
            case .unavailable(.modelNotReady):
                return .unavailable("Apple Intelligence lädt das Modell noch.")
            case .unavailable:
                return .unavailable("Apple Intelligence ist gerade nicht verfügbar.")
            }
        }
        #endif
        return .unavailable("Braucht iOS 26 oder macOS 26 mit Apple Intelligence.")
    }

    static var isLocalAvailable: Bool { localAvailability == .available }

    /// Why a mode's own model cannot run, naming that model. No other model steps in.
    static func unavailableMessage(for choice: ModeModel) -> String {
        switch choice {
        case .appleIntelligence:
            if case .unavailable(let reason) = localAvailability {
                return "Dieser Modus nutzt Apple Intelligence. \(reason)"
            }
            return "Dieser Modus nutzt Apple Intelligence, das gerade nicht verfügbar ist."
        case .localServer(let model):
            return model.isEmpty
                ? "Dieser Modus nutzt den lokalen Modell-Server, aber kein Modell. Im Modus ein Modell wählen."
                : "Dieser Modus nutzt \(model) auf dem lokalen Modell-Server, unter Modelle ist aber kein Server eingerichtet."
        case .provider:
            return "Dieser Modus nutzt den Modell-Anbieter, unter Modelle ist aber keiner mit API-Key eingerichtet."
        }
    }

    /// Where the next rewrite goes. Decided from the settings alone, never from whether a
    /// server answers: a stopped local server must not hand the text to the provider.
    enum Route: Equatable {
        /// Apple Intelligence.
        case onDevice
        /// The model server on this Mac, chosen under "Gerät zuerst".
        case localServer(LocalServerConfig)
        case provider(AIProviderConfig)
        case none
    }

    static func route(engine: Engine) -> Route {
        route(engine: engine, choice: nil)
    }

    /// - Parameter choice: An own mode's model (`CustomMode.model`); nil follows `engine`.
    static func route(engine: Engine, choice: ModeModel?) -> Route {
        route(
            engine: engine,
            choice: choice,
            configuredServer: LocalServerStore.config,
            appleAvailable: isLocalAvailable,
            provider: AIProviderStore.isConfigured ? AIProviderStore.config : nil
        )
    }

    /// An explicit choice goes there or nowhere (`.none`): never to another model, so a mode
    /// pinned to this Mac never reaches a provider.
    /// - Parameter configuredServer: The server set up under Modelle, whether or not the AI
    ///   modes use it by default (`runsAIModes`); a mode that picks it needs only the server.
    static func route(
        engine: Engine,
        choice: ModeModel?,
        configuredServer: LocalServerConfig?,
        appleAvailable: Bool,
        provider: AIProviderConfig?
    ) -> Route {
        switch choice {
        case nil:
            let defaultServer = configuredServer?.runsAIModes == true ? configuredServer : nil
            return route(engine: engine, localServer: defaultServer, appleAvailable: appleAvailable, provider: provider)
        case .appleIntelligence:
            return appleAvailable ? .onDevice : .none
        case .localServer(let model):
            // The mode's model on the configured server; the saved server stays as it is.
            guard var server = configuredServer, !model.isEmpty else { return .none }
            server.model = model
            return .localServer(server)
        case .provider:
            return provider.map { .provider($0) } ?? .none
        }
    }

    /// - Parameter provider: The provider when it is ready (key, consent).
    static func route(engine: Engine, localServer: LocalServerConfig?, appleAvailable: Bool, provider: AIProviderConfig?) -> Route {
        if engine == .automatic {
            if let localServer { return .localServer(localServer) }
            if appleAvailable { return .onDevice }
        }
        return provider.map { .provider($0) } ?? .none
    }

    /// Whether any model can run the AI step with this engine setting.
    static func canRewrite(engine: Engine, choice: ModeModel? = nil) -> Bool {
        route(engine: engine, choice: choice) != .none
    }

    /// True when the next rewrite stays on this Mac or device: Apple Intelligence or the
    /// local server (whose first hop is this Mac).
    static func runsLocally(engine: Engine, choice: ModeModel? = nil) -> Bool {
        switch route(engine: engine, choice: choice) {
        case .onDevice, .localServer: return true
        case .provider, .none: return false
        }
    }

    /// - Parameters:
    ///   - dictationRules: Adds the rules for reading dictated speech (self-corrections, du/Sie).
    ///     Their examples name weekdays and numbers, which a small model copies into summaries.
    ///   - deterministic: On the device, always take the most likely wording, so the same text
    ///     gives the same result. Providers keep their default sampling.
    ///   - purpose: `.editTranscript` for the built-in modes; a result that is no edit throws
    ///     `RewriteError.notEdited`, so callers keep the word-for-word text (`AIStepFailed`).
    ///   - swissSpelling: Adds the Swiss spelling of the setting "Schreibweise". Meeting
    ///     summaries add it themselves, for German meetings and on every model.
    static func rewrite(
        _ text: String,
        instruction: String,
        engine: Engine,
        dictationRules: Bool = true,
        deterministic: Bool = false,
        purpose: Purpose = .generate,
        swissSpelling: Bool = true,
        choice: ModeModel? = nil
    ) async throws -> String {
        // Rules and frame follow the language of the dictation, like the mode instruction
        // the callers build (`PromptLanguage`): the on-device model drifts towards the
        // language of its instructions.
        let language = PromptLanguage.of(text)
        var instruction = dictationRules ? instruction + "\n\n" + ModePrompts.spokenTranscriptRules(language) : instruction
        // Swiss spelling: the model is asked for it, and its answer gets the same step as a
        // transcript, so no "ß" slips through. The rules sit right before the framing rule:
        // further up, Haiku turned a framed "23,50 Euro" into "Franken" in 6 of 22 runs.
        // Only German dictations: an English dictation must not get the German Swiss rules
        // (`PromptLanguage.of` is German for short or mixed text, so those keep them).
        let swiss = swissSpelling && language == .german && GermanVariant.current.isSwiss()
        instruction = SwissSpelling.addingRules(to: instruction, isSwiss: swiss)
        var prompt = text
        if purpose == .editTranscript {
            instruction += "\n\n" + RewriteGuard.framingRule(language)
            prompt = RewriteGuard.framed(text, language: language)
        }

        let result: String
        // No silent switch from a local model to a provider: the app promises the text stays
        // on this Mac. A local server that fails throws; the caller keeps the original text.
        switch route(engine: engine, choice: choice) {
        case .onDevice:
            result = try await rewriteLocally(prompt, instruction: instruction, deterministic: deterministic)
        case .localServer(let server):
            result = try await LocalServerClient.complete(instruction: instruction, text: prompt, config: server)
        case .provider(let config):
            result = try await AIClient.complete(instruction: instruction, text: prompt, config: config)
        case .none:
            // Only where the provider would have been asked: a mode pinned to this Mac says
            // what is missing on this Mac.
            if choice == nil || choice == .provider,
               let config = AIProviderStore.config, AIProviderStore.awaitsConsent {
                throw RewriteError.noConsent(AIProviderConsent.missingMessage(for: config))
            }
            if let choice { throw RewriteError.choiceUnavailable(choice) }
            throw RewriteError.noModel
        }

        var answer = result
        if purpose == .editTranscript {
            answer = RewriteGuard.unwrapped(result)
            if let problem = RewriteGuard.problem(in: answer, source: text) {
                throw RewriteError.notEdited(problem.message)
            }
        }
        return swiss ? SwissSpelling.apply(answer) : answer
    }

    /// Apple Intelligence on the device and nothing else, for features that promise the text
    /// stays on the device whatever the engine setting. Throws when it is not available.
    static func rewriteOnDevice(_ text: String, instruction: String, deterministic: Bool = false) async throws -> String {
        if case .unavailable(let reason) = localAvailability { throw RewriteError.onDevice(reason) }
        return try await rewriteLocally(text, instruction: instruction, deterministic: deterministic)
    }

    private static func rewriteLocally(_ text: String, instruction: String, deterministic: Bool) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let session = LanguageModelSession(instructions: instruction)
            let options = deterministic ? GenerationOptions(sampling: .greedy) : GenerationOptions()
            do {
                let response = try await session.respond(to: text, options: options)
                return response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch let error as LanguageModelSession.GenerationError {
                throw RewriteError.onDevice(Self.message(for: error))
            }
        }
        #endif
        throw RewriteError.noModel
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    private static func message(for error: LanguageModelSession.GenerationError) -> String {
        let reason: String
        switch error {
        case .exceededContextWindowSize:
            reason = "Der Text ist zu lang für Apple Intelligence auf dem Gerät."
        case .guardrailViolation:
            reason = "Apple Intelligence hat den Text abgelehnt."
        case .unsupportedLanguageOrLocale:
            reason = "Apple Intelligence kann diese Sprache auf dem Gerät nicht bearbeiten."
        default:
            reason = "Apple Intelligence konnte den Text nicht bearbeiten."
        }
        let way = AIProviderStore.isConfigured
            ? "Mit „\(Engine.provider.displayName)“ in den Einstellungen übernimmt dein Modell-Anbieter."
            : "Mit einem eigenen API-Key in den Einstellungen geht es über einen Modell-Anbieter."
        return reason + " " + way
    }
    #endif
}

import XCTest

/// An own mode's model and cursor context (`CustomMode.model`, `CustomMode.seesFieldContext`).
final class ModeAITests: XCTestCase {
    private let ollama = LocalServerConfig(kind: .ollama, model: "gemma4:e4b-mlx", runsAIModes: true)
    private let provider = AIProviderConfig(provider: .anthropic)

    private func route(
        _ choice: ModeModel?,
        engine: TextRewriter.Engine = .automatic,
        server: LocalServerConfig?,
        apple: Bool = true,
        provider: AIProviderConfig? = nil
    ) -> TextRewriter.Route {
        TextRewriter.route(engine: engine, choice: choice, configuredServer: server, appleAvailable: apple, provider: provider)
    }

    // MARK: - Routing

    func testStandardFollowsTheSettingAsBefore() {
        XCTAssertEqual(route(nil, server: ollama, provider: provider), .localServer(ollama))
        var notForAIModes = ollama
        notForAIModes.runsAIModes = false
        XCTAssertEqual(route(nil, server: notForAIModes, provider: provider), .onDevice)
        XCTAssertEqual(route(nil, server: notForAIModes, apple: false, provider: provider), .provider(provider))
        XCTAssertEqual(route(nil, engine: .provider, server: ollama, provider: provider), .provider(provider))
    }

    /// The mode's model on the configured server, also when the AI modes do not use that
    /// server by default; the saved server keeps its own model.
    func testExplicitLocalModelNeedsOnlyTheServer() {
        var server = ollama
        server.runsAIModes = false
        var expected = server
        expected.model = "qwen4:35b-a3b-nvfp4"
        XCTAssertEqual(route(.localServer(model: "qwen4:35b-a3b-nvfp4"), engine: .provider, server: server, provider: provider), .localServer(expected))
        XCTAssertEqual(server.model, "gemma4:e4b-mlx")
    }

    /// A mode kept on this Mac never reaches the provider, whatever else is ready.
    func testExplicitChoiceNeverFallsBack() {
        XCTAssertEqual(route(.localServer(model: "qwen4:35b-a3b-nvfp4"), server: nil, provider: provider), TextRewriter.Route.none)
        XCTAssertEqual(route(.localServer(model: ""), server: ollama, provider: provider), TextRewriter.Route.none)
        XCTAssertEqual(route(.appleIntelligence, server: ollama, apple: false, provider: provider), TextRewriter.Route.none)
        XCTAssertEqual(route(.provider, server: ollama, apple: true, provider: nil), TextRewriter.Route.none)
    }

    func testExplicitChoiceWinsOverTheSetting() {
        XCTAssertEqual(route(.appleIntelligence, engine: .provider, server: ollama, provider: provider), .onDevice)
        XCTAssertEqual(route(.provider, server: ollama, apple: true, provider: provider), .provider(provider))
    }

    /// A pinned local mode can start while the setting has no route, and the reverse.
    func testAvailabilityFollowsTheModesOwnRoute() {
        // Same setup for both: a server that the setting does not use, nothing else ready.
        var server = ollama
        server.runsAIModes = false
        XCTAssertEqual(route(nil, server: server, apple: false, provider: nil), TextRewriter.Route.none)
        XCTAssertNotEqual(route(.localServer(model: "qwen4:35b-a3b-nvfp4"), server: server, apple: false, provider: nil), TextRewriter.Route.none)
        XCTAssertNotEqual(route(nil, engine: .provider, server: nil, provider: provider), TextRewriter.Route.none)
        XCTAssertEqual(route(.localServer(model: "qwen4:35b-a3b-nvfp4"), engine: .provider, server: nil, provider: provider), TextRewriter.Route.none)
    }

    func testUnavailableChoiceNamesItsModel() {
        let error = TextRewriter.RewriteError.choiceUnavailable(.localServer(model: "qwen4:35b-a3b-nvfp4"))
        XCTAssertTrue(error.localizedDescription.contains("qwen4:35b-a3b-nvfp4"))
        XCTAssertTrue(TextRewriter.unavailableMessage(for: .provider).contains("Modell-Anbieter"))
    }

    // MARK: - Saving

    func testModelAndContextRoundTrip() throws {
        var mode = CustomMode.new(name: "Diktat", prompt: "Stichpunkte.")
        mode.model = .localServer(model: "qwen4:35b-a3b-nvfp4")
        mode.seesFieldContext = false
        let decoded = try JSONDecoder().decode(CustomMode.self, from: JSONEncoder().encode(mode))
        XCTAssertEqual(decoded, mode)

        for choice: ModeModel in [.appleIntelligence, .provider] {
            mode.model = choice
            XCTAssertEqual(try JSONDecoder().decode(CustomMode.self, from: JSONEncoder().encode(mode)).model, choice)
        }
    }

    func testModesFromEarlierBuildsFollowTheSettings() throws {
        let json = #"[{"id":"custom-1","name":"Diktat","icon":"list.bullet","prompt":"Stichpunkte.","color":"night"}]"#
        let mode = try XCTUnwrap(try JSONDecoder().decode([CustomMode].self, from: Data(json.utf8)).first)
        XCTAssertNil(mode.model)
        XCTAssertNil(mode.seesFieldContext)
    }

    // MARK: - Cursor context

    func testContextOverrideInBothDirections() {
        var on = CustomMode.new(name: "Antworten", prompt: "Antworte.")
        on.seesFieldContext = true
        var off = CustomMode.new(name: "Diktat", prompt: "Stichpunkte.")
        off.seesFieldContext = false
        let standard = CustomMode.new(name: "Mail", prompt: "Mail.")
        let modes = [on, off, standard]

        for global in [true, false] {
            XCTAssertTrue(ModeAI.seesFieldContext(.custom(on.id), modes: modes, global: global))
            XCTAssertFalse(ModeAI.seesFieldContext(.custom(off.id), modes: modes, global: global))
            XCTAssertEqual(ModeAI.seesFieldContext(.custom(standard.id), modes: modes, global: global), global)
            XCTAssertEqual(ModeAI.seesFieldContext(.textImprover, modes: modes, global: global), global)
        }
    }

    /// "Aus" with fitting on: the field is still read for fitting, but no context reaches
    /// the prompt. A mode that opted out is not read for the context alone.
    func testFieldReadAndPromptAreDecidedSeparately() {
        XCTAssertTrue(ModeAI.readsField(fitsToSurroundingText: true, seesFieldContext: false))
        XCTAssertFalse(ModeAI.readsField(fitsToSurroundingText: false, seesFieldContext: false))
        XCTAssertTrue(ModeAI.readsField(fitsToSurroundingText: false, seesFieldContext: true))

        let marker = "ZEBRA-7731-CURSOR"
        XCTAssertFalse(ModePrompts.withFieldContext("Stichpunkte.", context: nil).contains(marker))
        XCTAssertTrue(ModePrompts.withFieldContext("Stichpunkte.", context: marker).contains(marker))
    }

    // MARK: - Descriptions

    func testNoteMatchesWhatIsSelected() {
        let local = ModeAI.note(choice: .localServer(model: "qwen4:35b-a3b-nvfp4"), route: .localServer(LocalServerConfig(kind: .lmStudio, model: "qwen4:35b-a3b-nvfp4")), seesFieldContext: false)
        XCTAssertFalse(local.isProblem)
        XCTAssertTrue(local.text.contains("qwen4:35b-a3b-nvfp4 in LM Studio"))
        XCTAssertFalse(local.text.contains("verl\u{00E4}sst den Mac nicht"), "a server may pass the text on")

        let standard = ModeAI.note(choice: nil, route: .localServer(ollama), seesFieldContext: false)
        XCTAssertTrue(standard.text.hasPrefix("Standard:"))
        XCTAssertTrue(standard.text.contains("gemma4:e4b-mlx in Ollama"))

        XCTAssertTrue(ModeAI.note(choice: nil, route: .onDevice, seesFieldContext: true).text.contains("Apple Intelligence"))

        let toProvider = ModeAI.note(choice: .provider, route: .provider(provider), seesFieldContext: true)
        XCTAssertTrue(toProvider.text.contains("Text am Cursor"))

        let missing = ModeAI.note(choice: .localServer(model: "qwen4:35b-a3b-nvfp4"), route: .none, seesFieldContext: false)
        XCTAssertTrue(missing.isProblem)
        XCTAssertTrue(missing.text.contains("qwen4:35b-a3b-nvfp4"))

        var noModel = ollama
        noModel.model = ""
        XCTAssertTrue(ModeAI.note(choice: nil, route: .localServer(noModel), seesFieldContext: false).isProblem)
    }

    func testPickerNamesTheConfiguredServer() {
        let lmStudio = LocalServerConfig(kind: .lmStudio, model: "x")
        XCTAssertEqual(ModeAI.pickerLabel(.localServer(model: "qwen"), server: lmStudio, provider: nil), "qwen in LM Studio")
        XCTAssertEqual(ModeAI.pickerLabel(.localServer(model: "qwen"), server: ollama, provider: nil), "qwen in Ollama")
        XCTAssertEqual(ModeAI.pickerLabel(nil, server: ollama, provider: nil), "Standard")
    }
}

/// "Modus je Website" before "Modus je App" (`ModeRuleResolution`).
final class ModeRuleResolutionTests: XCTestCase {
    private let pinnedApple = WorkflowType.custom("custom-apple")
    private let viaProvider = WorkflowType.custom("custom-provider")
    private let chrome = "com.google.Chrome"

    private func mode(host: String?, available: Set<WorkflowType>) -> WorkflowType {
        ModeRuleResolution.mode(
            bundleID: chrome,
            host: host,
            appRules: [AppModeRule(bundleID: chrome, appName: "Chrome", mode: viaProvider)],
            websiteRules: [WebsiteModeRule(host: "mail.google.com", mode: pinnedApple)],
            isAvailable: { available.contains($0) }
        )
    }

    /// A website rule whose mode cannot run gives plain dictation, never the browser's mode.
    func testBlockedWebsiteRuleDoesNotFallThroughToTheBrowserRule() {
        XCTAssertEqual(mode(host: "mail.google.com", available: [viaProvider]), .tapTalk)
        XCTAssertEqual(mode(host: "mail.google.com", available: [viaProvider, pinnedApple]), pinnedApple)
    }

    func testUnrelatedSiteStillUsesTheBrowserRule() {
        XCTAssertEqual(mode(host: "example.com", available: [viaProvider]), viaProvider)
        XCTAssertEqual(mode(host: nil, available: [viaProvider]), viaProvider)
        XCTAssertEqual(mode(host: "example.com", available: []), .tapTalk)
    }
}

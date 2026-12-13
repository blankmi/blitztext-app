import XCTest

final class MeetingModelChoiceTests: XCTestCase {
    func testChoiceSurvivesARestart() {
        let defaults = UserDefaults(suiteName: "MeetingModelChoiceTests")!
        defaults.removePersistentDomain(forName: "MeetingModelChoiceTests")
        XCTAssertEqual(MeetingModelChoice.load(from: defaults), .automatic)
        for choice: MeetingModelChoice in [.localServer(port: 1234, model: "google/gemma-3-270m"), .builtIn("gemma-4-12b-it-4bit"), .automatic] {
            choice.save(to: defaults)
            XCTAssertEqual(MeetingModelChoice.load(from: defaults), choice)
        }
    }

    func testAServerChoiceBelongsToItsPort() {
        let choice = MeetingModelChoice.localServer(port: 11434, model: "gemma4:e4b-mlx")
        let ollama = LocalServerConfig(kind: .ollama, model: "other")
        XCTAssertEqual(choice.serverConfig(current: ollama)?.model, "gemma4:e4b-mlx")
        // Another port is another server, where the same name may be another model.
        XCTAssertNil(choice.serverConfig(current: LocalServerConfig(kind: .ollama, port: 11435)))
        XCTAssertNil(choice.serverConfig(current: nil))
        XCTAssertNil(MeetingModelChoice.automatic.serverConfig(current: ollama))
    }
}

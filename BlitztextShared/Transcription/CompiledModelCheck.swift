import Foundation

/// Whether a downloaded speech model is complete. A download that iOS or a quit interrupted
/// leaves folders without their weights, which then fail at every dictation. FluidAudio up to
/// 0.17 only checked that the model folders exist; since 0.18 `AsrModels.modelsExist` checks
/// the bundles it needs and the vocabulary, but not the rest of the folder (see
/// `isCutShort`).
enum CompiledModelCheck {
    /// Every compiled model in `directory` has its description, program and weights, and no
    /// file is still half downloaded.
    static func isComplete(_ directory: URL) -> Bool {
        let fileManager = FileManager.default
        guard let items = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return false
        }
        let models = items.filter { $0.pathExtension == "mlmodelc" }
        guard !models.isEmpty else { return false }
        for model in models {
            for part in ["coremldata.bin", "model.mil", "weights/weight.bin"]
            where !fileManager.fileExists(atPath: model.appendingPathComponent(part).path) {
                return false
            }
        }
        let files = fileManager.enumerator(at: directory, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            if file.pathExtension == "partial" { return false }
        }
        return true
    }

    /// A staged download that FluidAudio counts as complete although `isComplete` does not,
    /// e.g. a file outside the bundles FluidAudio checks still `.partial`. FluidAudio then
    /// downloads nothing and the staged folder is never moved into place, so such a folder
    /// has to start over. A download cut short inside a bundle is not this case: FluidAudio
    /// 0.18 sees it as missing (`reportedComplete` false) and resumes it itself.
    static func isCutShort(_ directory: URL, reportedComplete: Bool) -> Bool {
        reportedComplete && !isComplete(directory)
    }
}

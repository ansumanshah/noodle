import NoodleModels
import Testing
@testable import NoodleApp

/// A mixture-of-experts model reads only its active experts per word, so its speed estimate ignores the total size.
struct ModelMoESpeedTests {
    @Test(arguments: ["gemma4-26b-a4b", "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S"])
    func speedDoesNotDependOnTotalWeights(id: String) {
        func speed(_ gb: UInt64) -> Int? {
            ModelLibraryPolicy.libraryFit(LocalModel(id: id, name: id, bytes: gb * 1_000_000_000, installed: true, downloadable: true),
                                          totalMemory: 64 << 30, bandwidth: 800)?.wordsPerSecond
        }
        #expect(speed(8) == speed(40))
    }
}

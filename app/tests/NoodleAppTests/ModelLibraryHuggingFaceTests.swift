import Testing
@testable import NoodleApp
import NoodleModels

@Suite struct ModelLibraryHuggingFaceTests {
    private let catalog = [LocalModel(id: "gemma4", name: "Gemma 4 E2B", bytes: 1, installed: false, downloadable: true)]
    private func id(_ text: String) -> String? { ModelLibraryHuggingFace.reference(text, catalog: catalog)?.id }

    @Test func acceptsHFReferencesAndUppercasesQuant() {
        #expect(id("hf.co/org/repo") == "hf.co/org/repo")
        #expect(id("  hf.co/org/repo:q4_k_m ") == "hf.co/org/repo:Q4_K_M")
    }

    @Test func normalisesURLs() {
        #expect(id("https://huggingface.co/org/repo") == "hf.co/org/repo")
        #expect(id("https://huggingface.co/org/repo/tree/main") == "hf.co/org/repo")
        #expect(id("https://huggingface.co/org/repo/blob/main/model-Q4_K_M.gguf?download=true") == "hf.co/org/repo")
        #expect(id("https://example.com/org/repo") == nil)
        #expect(id("https://huggingface.co/org") == nil)
    }

    @Test func plainOrgRepoOnlyWhenNotACatalogMatch() {
        #expect(id("org/repo") == "hf.co/org/repo")
        #expect(id("gemma4/repo") == "hf.co/gemma4/repo")  // no catalog name contains "gemma4/repo"
        #expect(id("gemma") == nil)
    }

    @Test func rejectsUnsafeNames() {
        #expect(id("hf.co/../repo") == nil)
        #expect(id("hf.co/org/re po") == nil)
        #expect(id("hf.co/org/repo:Q4/../x") == nil)
        #expect(id("hf.co/org/repo:") == nil)
        #expect(id("hf.co/-org/repo") == nil)
        #expect(id("org/repo/extra") == nil)
    }
}

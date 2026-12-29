@testable import SubaCore
import Testing

struct ModelNamesTests {
    private func engine(_ name: String, _ models: KeyValuePairs<String, String>) -> Backend {
        Backend(name: name, label: name, installed: true, version: "", problem: .none, models: models.map { .init(id: $0, label: $1) },
                efforts: [], withholds: [], accounts: []).named
    }

    /// Without any list.
    @Test(arguments: [
        ("opus", "Opus"), ("sonnet[1m]", "Sonnet"), ("claude-opus-5-5[1m]", "Opus 5.5"), ("claude-sonnet-5-6-20260101", "Sonnet 5.6"),
        ("claude-opus-5", "Opus 5"), ("claude-3-5-sonnet-latest", "Sonnet 3.5"), ("claude-test", "Claude Test"),
        ("gpt-6-codex", "GPT-6 Codex"), ("gpt-5.1-codex-max", "GPT-5.1 Codex Max"), ("gpt-4o-2024-08-06", "GPT-4o"), ("o3-mini", "o3 Mini"),
        ("gemini-4-carbon", "Gemini 4 Carbon"), ("gemini-3.8-flash", "Gemini 3.8 Flash"), ("orchestrator", "Orchestrator"),
        ("anthropic/claude-sonnet-5-6", "Sonnet 5.6"), ("openrouter/moonshotai/kimi-k2-0905", "Kimi K2 0905"), ("openai/gpt-6#high", "GPT-6"),
        ("opencode/glm-4.6", "GLM 4.6"), ("groq/llama-3.3-70b", "Llama 3.3 70B"), ("ollama/qwen3:32b", "Qwen3 32B"),
        ("Gemini 4 Carbon (High)", "Gemini 4 Carbon (High)"), ("", ""), ("/", "/"), ("-", "-"),
    ])
    func derived(_ id: String, _ name: String) { #expect(Backend.modelName(id) == name) }

    /// What an answer says, or an old choice, is not always in the list.
    @Test func inTheListUnderAnotherID() {
        let claude = engine("claude", ["opus": "Opus 5.5", "opus[1m]": "Opus 5.5 (1M context)", "claude-opus-5": "Opus 5, le vieux"])
        #expect(claude.modelName("opus") == "Opus 5.5" && claude.modelName("opus[1m]") == "Opus 5.5 (1M context)")
        #expect(claude.modelName("claude-opus-5-20250801") == "Opus 5, le vieux" && claude.modelName("claude-opus-5-5-20260101") == "Opus 5.5")
        let agy = engine("agy", ["gemini-4-carbon": "Gemini 4 Carbon (Preview)", "gemini-next": "gemini-next"])
        #expect(agy.modelName("gemini-4-carbon-high") == "Gemini 4 Carbon (Preview)" && agy.modelName("gemini-next") == "Gemini Next")
        #expect(agy.modelName("gemini-5-low") == "Gemini 5")
        let codex = engine("codex", ["gpt-5.1-codex": "GPT-5.1-Codex"])
        #expect(codex.modelName("gpt-5.1-codex") == "GPT-5.1-Codex" && codex.modelName("gpt-5.1-codex-max") == "GPT-5.1 Codex Max", "another model")
    }

    /// opencode only has ids, and the same model from several providers.
    @Test func whatSetsThemApart() {
        let ids = ["anthropic/claude-sonnet-5-6", "github-copilot/claude-sonnet-5-6", "openrouter/anthropic/claude-sonnet-5-6", "openai/gpt-4o",
                   "openai/gpt-4o-2024-08-06", "xai/grok-5"]
        let models = Backend(name: "opencode", label: "", installed: true, version: "", problem: .none, models: ids.map { .init(id: $0, label: $0) },
                             efforts: [], withholds: [], accounts: []).named.models
        #expect(models.map(\.id) == ids)
        #expect(models.map(\.label) == ["Sonnet 5.6 · Anthropic", "Sonnet 5.6 · GitHub Copilot", "Sonnet 5.6 · OpenRouter / Anthropic",
                                        "GPT-4o · OpenAI", "GPT-4o · OpenAI (2024-08-06)", "Grok 5"])
    }
}

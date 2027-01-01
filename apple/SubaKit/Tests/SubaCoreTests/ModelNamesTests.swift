import Foundation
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
        #expect(claude.model("opus").label == "Opus 5.5" && claude.model("opus[1m]").label == "Opus 5.5 (1M context)")
        #expect(claude.model("claude-opus-5-20250801").label == "Opus 5, le vieux" && claude.model("claude-opus-5-5-20260101").label == "Opus 5.5")
        let agy = engine("agy", ["gemini-4-carbon": "Gemini 4 Carbon (Preview)", "gemini-next": "gemini-next"])
        #expect(agy.model("gemini-4-carbon-high").label == "Gemini 4 Carbon (Preview)" && agy.model("gemini-next").label == "Gemini Next")
        #expect(agy.model("gemini-5-low").label == "Gemini 5")
        let codex = engine("codex", ["gpt-5.1-codex": "GPT-5.1-Codex"])
        #expect(codex.model("gpt-5.1-codex").label == "GPT-5.1-Codex" && codex.model("gpt-5.1-codex-max").label == "GPT-5.1 Codex Max", "another model")
    }

    /// An older server only gives ids, and the same model may come from several providers.
    @Test func whatSetsThemApart() {
        let ids = ["anthropic/claude-sonnet-5-6", "github-copilot/claude-sonnet-5-6", "openrouter/anthropic/claude-sonnet-5-6",
                   "openrouter/other/claude-sonnet-5-6", "openai/gpt-4o", "openai/gpt-4o-2024-08-06", "opencode/nemotron-3-super-vl-free"]
        let models = Backend(name: "opencode", label: "", installed: true, version: "", problem: .none, models: ids.map { .init(id: $0, label: $0) },
                             efforts: [], withholds: [], accounts: []).named.models
        #expect(models.map(\.id) == ids)
        #expect(models.map(\.fullName) == [
            "Sonnet 5.6 · Anthropic", "Sonnet 5.6 · GitHub Copilot", "Sonnet 5.6 (Anthropic) · OpenRouter", "Sonnet 5.6 (Other) · OpenRouter",
            "GPT-4o · OpenAI", "GPT-4o (2024-08-06) · OpenAI", "Nemotron 3 Super VL Free · OpenCode",
        ])
        #expect(engine("claude", ["opus": "Opus 5.5"]).models[0].fullName == "Opus 5.5")
    }

    private static let listed = #"""
        {"name": "opencode", "label": "opencode", "installed": true, "version": "", "problem": "", "efforts": [], "withholds": [], "accounts": [], "models": [
            {"id": "deepseek/deepseek-flash", "label": "deepseek/deepseek-flash", "name": "DeepSeek V4.1 Flash", "provider": "DeepSeek", "payment": "key"},
            {"id": "opencode/big-pickle", "label": "opencode/big-pickle", "name": "Big Pickle", "provider": "OpenCode", "payment": "free"},
            {"id": "opencode/deepseek-v4.1-flash", "label": "opencode/deepseek-v4.1-flash", "name": "DeepSeek V4.1 Flash", "provider": "OpenCode", "payment": "key"},
            {"id": "opencode/deepseek-v4.1-flash-free", "label": "opencode/deepseek-v4.1-flash-free", "name": "DeepSeek V4.1 Flash Free", "provider": "OpenCode", "payment": "free"},
            {"id": "opencode/hy4-flash-free", "label": "opencode/hy4-flash-free", "name": "Hy4 flash Free", "provider": "OpenCode", "payment": "lottery"},
            {"id": "suba-maison-3fa2b1/llama3:8b", "label": "suba-maison-3fa2b1/llama3:8b", "provider": "Maison"}]}
        """#

    @Test func whereTheyComeFrom() throws {
        let engine = try Wire.decode(Backend.self, from: Data(Self.listed.utf8)).named, again = engine.named
        #expect(engine.models.map(\.fullName) == [
            "DeepSeek V4.1 Flash · DeepSeek · Clé API", "Big Pickle · OpenCode · Gratuit", "DeepSeek V4.1 Flash · OpenCode · Clé API",
            "DeepSeek V4.1 Flash · OpenCode · Gratuit", "Hy4 Flash Free · OpenCode", "Llama3 8B · Maison",
        ])
        #expect(engine == again && engine.model("deepseek/deepseek-chat").fullName == "DeepSeek Chat · DeepSeek")
        var choices = ModelChoices()
        choices.pin("opencode/big-pickle", of: engine)
        choices.hide("opencode/hy4-flash-free", of: engine)
        let groups = choices.groups(of: engine)
        #expect(groups.map(\.source?.title) == ["DeepSeek · Clé API", "Maison", "OpenCode · Clé API", "OpenCode · Gratuit"], "the free ones are last")
        #expect(groups.flatMap(\.models).map(\.id).sorted() == choices.others(of: engine).map(\.id).sorted())
        #expect(choices.groups(of: self.engine("claude", ["opus": "Opus 5.5", "haiku": "Haiku 5.5"])).map(\.source) == [nil])
    }
}

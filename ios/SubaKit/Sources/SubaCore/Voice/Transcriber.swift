import AVFAudio
import Foundation
import Speech

/// Speech to text on the iPhone, with Apple's recent model. Nothing leaves the device.
///
/// `DictationTranscriber` is not used when that model is missing: it is the dictation of the keyboard. A voice note goes instead,
/// and the server writes it down.
public struct Transcriber: Sendable {
    public enum Readiness: Equatable, Sendable {
        case ready
        /// The model has to be downloaded first: `prepare`.
        case needsModel
        /// This device, or this language, does not have the model.
        case unavailable
    }

    public struct Unavailable: Error {}
    private struct Nothing: Error {}

    private let locale: Locale
    private let context: AnalysisContext

    /// `words` are those that the model would not guess: see `Vocabulary`. On macOS 27.3 they change nothing: Apple only promises
    /// their effect for `DictationTranscriber`.
    public init(language: Locale = .current, words: [String] = []) async throws {
        guard let locale = await Self.supported(language) else { throw Unavailable() }
        self.locale = locale
        context = AnalysisContext()
        context.contextualStrings[.general] = words
    }

    /// French of Canada or of France, whichever the model has.
    private static func supported(_ language: Locale) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        return await SpeechTranscriber.supportedLocale(equivalentTo: language)
    }

    /// For the settings.
    public static func languages() async -> [Locale] {
        SpeechTranscriber.isAvailable ? await SpeechTranscriber.supportedLocales : []
    }

    public static func readiness(_ language: Locale = .current) async -> Readiness {
        guard let locale = await supported(language) else { return .unavailable }
        // `AssetInventory.status` says "supported" of a model that is here but that this app has not reserved yet.
        return await SpeechTranscriber.installedLocales.contains { $0.identifier == locale.identifier } ? .ready : .needsModel
    }

    /// Downloads the model if it is not here. It is kept by iOS, for all the apps.
    public func prepare(_ onProgress: @escaping @Sendable (Progress) -> Void = { _ in }) async throws {
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module()]) else { return }
        onProgress(request.progress)
        try await request.downloadAndInstall()
    }

    private func module(live: Bool = false) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, preset: live ? .progressiveTranscription : .transcription)
    }

    // MARK: A voice note

    public func text(of file: URL) async throws -> String {
        try await prepare()
        let module = module()
        let analyzer = try await SpeechAnalyzer(
            inputAudioFile: AVAudioFile(forReading: file), modules: [module], analysisContext: context, finishAfterFile: true)
        var text = DictatedText()
        for try await result in module.results { text.receive(String(result.text.characters), isFinal: result.isFinal) }
        withExtendedLifetime(analyzer) {}  // it stops when it goes away
        return text.text
    }

    // MARK: A dictation

    /// Writes while someone speaks. It ends with the last words, once `sound` is over. What comes before the model is loaded
    /// waits for it: the first words are not lost.
    @available(macOS 27, *)
    public func text(of sound: AsyncStream<AVReadOnlyAudioPCMBuffer>) -> AsyncThrowingStream<DictatedText, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await write(sound) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @available(macOS 27, *)
    private func write(_ sound: AsyncStream<AVReadOnlyAudioPCMBuffer>, _ show: @escaping @Sendable (DictatedText) -> Void) async throws {
        try await prepare()
        let module = module(live: true), (inputs, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let analyzer = SpeechAnalyzer(
            modules: [module], options: .init(priority: .userInitiated, modelRetention: .lingering))  // the next one starts faster
        try await analyzer.setContext(context)
        try await analyzer.start(inputSequence: inputs)
        try await withThrowingTaskGroup { group in
            group.addTask {
                var text = DictatedText()
                for try await result in module.results {
                    text.receive(String(result.text.characters), isFinal: result.isFinal)
                    show(text)
                }
            }
            group.addTask {
                let converter = try await AnalyzerInputConverter.converter(compatibleWith: [module])
                var isEmpty = true
                func add(_ pieces: [AnalyzerInput]) {
                    for piece in pieces { input.yield(piece) }
                    if !pieces.isEmpty { isEmpty = false }
                }
                for await buffer in sound { add(try converter.convert(AVAudioPCMBuffer(copying: buffer), at: nil)) }
                add(try converter.flush())
                input.finish()
                try Task.checkCancellation()
                if isEmpty { throw Nothing() }  // the analyzer would wait for a sound for ever
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            }
            do {
                for try await _ in group {}  // `waitForAll` would wait for the other task before it throws
            } catch {
                await analyzer.cancelAndFinishNow()
                if !(error is Nothing) { throw error }
                group.cancelAll()
            }
        }
    }
}

/// The words that the model is told to expect.
public enum Vocabulary {
    private static let known = [
        "Suba", "Claude", "Claude Code", "Codex", "Antigravity", "opencode", "homelab", "pull request", "Markdown", "GitHub",
    ]
    /// Too many of them, and it hears them everywhere.
    private static let most = 100

    /// `names` are those of the user's own things, the most useful first: agents, titles, secrets.
    public static func words(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return Array((names + known).map(\.trimmed).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.prefix(most))
    }
}

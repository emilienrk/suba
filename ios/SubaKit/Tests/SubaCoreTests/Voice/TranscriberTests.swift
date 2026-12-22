import AVFAudio
import Foundation
import Speech
import Testing
@testable import SubaCore

private let french = Locale(identifier: "fr_FR")

/// With the voice and the model of the Mac, where it already has them: nothing is downloaded.
@Suite(.enabled { await Transcriber.readiness(french) == .ready && AVSpeechSynthesisVoice(language: "fr-FR") != nil })
struct TranscriberTests {
    private func say(_ text: String) throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).aiff")
        let process = try Process.run(URL(filePath: "/usr/bin/say"), arguments: ["-v", "Thomas", "-o", url.path(), text])
        process.waitUntilExit()
        return url
    }

    @Test func aVoiceNote() async throws {
        let file = try say("Regarde pourquoi la sauvegarde a échoué cette nuit.")
        defer { try? FileManager.default.removeItem(at: file) }
        let text = try await Transcriber(language: french).text(of: file)
        #expect(text.lowercased().contains("pourquoi la sauvegarde a échoué cette nuit"))
    }

    @available(macOS 27, *)
    @Test func aDictation() async throws {
        let url = try say("Regarde pourquoi la sauvegarde a échoué cette nuit. Prépare aussi ce qu'il faut pour la refaire.")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url), (sound, continuation) = AsyncStream.makeStream(of: AVReadOnlyAudioPCMBuffer.self)
        while file.framePosition < file.length { continuation.yield(try file.read(frameCount: 4_096)) }
        continuation.finish()
        var states: [DictatedText] = []
        for try await state in try await Transcriber(language: french).text(of: sound) { states.append(state) }
        let last = try #require(states.last)
        #expect(states.count > 2 && last.changing.isEmpty)
        #expect(last.text.lowercased().contains("pourquoi la sauvegarde a échoué cette nuit"))
        #expect(last.text.lowercased().contains("pour la refaire"))
    }

    @available(macOS 27, *)
    @Test(.timeLimit(.minutes(1))) func nothingWasSaid() async throws {
        let (sound, continuation) = AsyncStream.makeStream(of: AVReadOnlyAudioPCMBuffer.self)
        continuation.finish()
        for try await state in try await Transcriber(language: french).text(of: sound) { #expect(state.text.isEmpty) }
    }

    @Test func aLanguageThatItDoesNotHave() async {
        let language = Locale(identifier: "sw_KE")
        #expect(await Transcriber.readiness(language) == .unavailable)
        await #expect(throws: Transcriber.Unavailable.self) { try await Transcriber(language: language) }
    }
}

import Foundation
import SubaCore

/// `-hear "ces mots-là"`: the simulator has no model, so these words are heard, one after the other, without the microphone.
/// `-limit 3`: how many seconds before it stops by itself.
@MainActor
final class TrialVoice {
    nonisolated static let words = UserDefaults.standard.string(forKey: "hear")
    nonisolated static let limit = UserDefaults.standard.object(forKey: "limit").flatMap { _ in Duration.seconds(UserDefaults.standard.integer(forKey: "limit")) }

    let text: AsyncThrowingStream<DictatedText, any Error>
    private let speaking: Task<Void, Never>
    private let end: () -> Void

    init(_ words: String) {
        let (text, texts) = AsyncThrowingStream.makeStream(of: DictatedText.self)
        self.text = text
        end = { texts.finish() }
        speaking = Task {
            var heard = DictatedText()
            for word in words.split(separator: " ") {
                guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
                heard.receive("\(word) ", isFinal: true)
                texts.yield(heard)
            }
        }
    }

    func close() {
        speaking.cancel()
        end()
    }
}

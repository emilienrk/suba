import SubaCore
import SubaUI
import SwiftUI

extension View {
    /// Asks what to do with a voice note that was left in the middle, in a conversation that does not exist yet.
    func asksForLostVoice() -> some View { modifier(LostVoice()) }
}

private struct LostVoice: ViewModifier {
    @Environment(Client.self) private var client
    @State private var errand = Errand()

    func body(content: Content) -> some View {
        content
            .alert("Envoyer ce vocal ?", isPresented: Binding { Voice.shared.lost != nil } set: { if !$0 { Voice.shared.lost = nil } },
                   presenting: Voice.shared.lost) { lost in
                Button("Envoyer") { errand.run { try await Voice.shared.send(lost, client) } }
                Button("Supprimer", role: .destructive) { Voice.shared.recorder.discard(lost.recording) }
                Button("Plus tard", role: .cancel) {}
            } message: { lost in
                let length = Duration.seconds(lost.seconds).formatted(.time(pattern: .minuteSecond))
                if let agent = lost.recording.first.flatMap({ client.agent($0.agent) }) ?? client.agents.first {
                    Text("Il dure \(length) et n’est pas parti. Il est pour \(agent.name), dans une nouvelle discussion.")
                } else {
                    Text("Il dure \(length) et n’est pas parti.")
                }
            }
            .alert(errand)
    }
}

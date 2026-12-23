import SubaCore
import SwiftUI

/// Everything about an agent. Null for a new one. Comes in A6.
struct AgentPage: View {
    let id: String?
    @Environment(Client.self) private var client

    var body: some View {
        EmptyPage(title: id.flatMap(client.agent).map { "\($0.name)" } ?? "Nouvel agent", symbol: "person.crop.circle")
    }
}

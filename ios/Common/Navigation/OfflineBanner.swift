import SubaCore
import SubaUI
import SwiftUI

extension View {
    /// Under the title, after three seconds without the server.
    func offlineBanner(_ client: Client) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            if client.isOffline {
                Label("Hors connexion", systemImage: "wifi.slash")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
                    .accessibilityIdentifier("offline")
            }
        }
        .animation(.easeOut(duration: 0.2), value: client.isOffline)
    }
}

import SubaCore
import SubaUI
import SwiftUI

struct PairScreen: View {
    let app: AppModel
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 16) {
            Logo(size: 72, isBusy: false)
            Text("Relier ce Mac à ton serveur").font(.title.bold())
            TextField("Colle le lien de `suba pair`", text: $text).frame(width: 360).onSubmit { app.link = URL(string: text.trimmed).flatMap(PairingLink.init) }
            if let problem { Text(problem).foregroundStyle(Palette.danger) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
        .task(id: app.link) {
            guard let link = app.link else { return }
            do { try await app.pair(link); app.link = nil } catch { problem = error.words() }
        }
    }
}

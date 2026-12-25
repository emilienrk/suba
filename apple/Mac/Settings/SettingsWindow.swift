import SubaCore
import SubaUI
import SwiftUI

struct SettingsWindow: View {
    let app: AppModel

    var body: some View {
        if let client = app.client {
            NavigationStack { ServerPage() }.environment(client).environment(app.router).environment(app).frame(width: 640, height: 480)
        }
    }
}

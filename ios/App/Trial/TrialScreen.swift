import SubaCore
import SubaSamples
import SwiftUI

/// The conversations that measure the message list, with a false server. Only the tests open it: `-trial long`, `samples` or
/// `list`, and `-answer long` to have an answer written at once.
struct TrialScreen: View {
    let name: String
    @State private var server: FalseServer?
    @State private var path: [String] = []

    static let asked = UserDefaults.standard.string(forKey: "trial").map { TrialScreen(name: $0) }

    var body: some View {
        Group {
            if name == "rows" {
                RowsTrial()
            } else if name == "phone" {
                PhoneTrial()
            } else if let server {
                NavigationStack(path: $path) {
                    List { NavigationLink(String("Discussion de 2 000 messages"), value: FalseServer.conversation) }
                        .navigationDestination(for: String.self) { ChatScreen(destination: .init(id: $0)) }
                }
                .environment(server.client)
            } else {
                ProgressView()
            }
        }
        .overlay(alignment: .top) {
            if let meter = FrameMeter.shared { Text(verbatim: meter.result).font(.caption2).accessibilityIdentifier("meter") }
            if let result = ListTour.shared.result { Text(verbatim: result).font(.caption2).accessibilityIdentifier("tour") }
        }
        .task {
            guard !["rows", "phone"].contains(name) else { return }
            server = try? await FalseServer(messages: name == "samples" ? FalseServer.samples : FalseServer.long())
            if name != "list" { path = [FalseServer.conversation] }
            guard let name = UserDefaults.standard.string(forKey: "answer"), let answer = FalseServer.Answer(rawValue: name),
                  (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            async let measure: Void? = FrameMeter.shared?.run()
            await server?.write(answer)
            _ = await measure
        }
        .task {
            // `-grow YES`: the size of the text changes while the conversation is open, as from the Control Center.
            guard UserDefaults.standard.bool(forKey: "grow"), (try? await Task.sleep(for: .seconds(8))) != nil else { return }
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?
                .traitOverrides.preferredContentSizeCategory = .accessibilityMedium
        }
        .task(id: path) {
            if UserDefaults.standard.integer(forKey: "tour") > 0, !path.isEmpty { await ListTour.shared.run() }
        }
    }
}

import Foundation

/// Answers shaped like those of the CLIs, for the tests and for trying the message list without a server.
public enum Samples {
    public static let answers: [(name: String, text: String)] = {
        let folder = Bundle.module.url(forResource: "Answers", withExtension: nil)!
        let files = try! FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return files.filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { ($0.deletingPathExtension().lastPathComponent, try! String(contentsOf: $0, encoding: .utf8)) }
    }()

    public static func answer(_ name: String) -> String {
        answers.first { $0.name == name }!.text
    }
}

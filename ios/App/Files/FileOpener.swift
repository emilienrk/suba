import Observation
import QuickLook
import SubaCore
import SubaUI
import SwiftUI

/// Opens a file, wherever it is shown: a page in its own screen, and the rest in the preview of iOS, once it is there.
@MainActor @Observable
final class FileOpener {
    /// What iOS shows.
    var shown: URL?
    var page: OpenedPage?
    var problem: FileProblem?

    struct OpenedPage: Identifiable {
        let file: File
        let url: URL
        var id: String { file.id }
    }

    /// The last file that was asked for: a slow download must not open over what came after it.
    @ObservationIgnored private var asked: String?

    /// Asked for again while it comes, it stops.
    func open(_ file: File, in files: Files) {
        if asked == file.id, case .moving = files.transfer(file.id).state { return cancel(file, in: files) }
        asked = file.id
        Task {
            do {
                let url = try await files.whole(file)
                guard asked == file.id else { return }
                asked = nil
                if file.kind == .page { page = OpenedPage(file: file, url: url) } else { shown = url }
            } catch is CancellationError {
            } catch {
                guard asked == file.id else { return }
                (asked, problem) = (nil, FileProblem(error))
            }
        }
    }

    private func cancel(_ file: File, in files: Files) {
        asked = nil
        Task { await files.cancel(file.id) }
    }
}

extension View {
    /// Where the files of a screen open. `onReply` gets what a form of a page says, for the field: nothing leaves by itself.
    func opensFiles(
        with opener: FileOpener, onReply: @escaping (File, String) -> Void, onChange: @escaping (File) -> Void
    ) -> some View {
        modifier(OpeningFiles(opener: opener, reply: onReply, change: onChange))
    }
}

private struct OpeningFiles: ViewModifier {
    @Bindable var opener: FileOpener
    let reply: (File, String) -> Void
    let change: (File) -> Void

    func body(content: Content) -> some View {
        content
            .quickLookPreview($opener.shown)
            .fullScreenCover(item: $opener.page) { page in
                PageScreen(file: page.file, url: page.url, onReply: { reply(page.file, $0) }, onChange: { change(page.file) })
            }
            .alert(opener.problem?.words ?? "", isPresented: Binding { opener.problem != nil } set: { if !$0 { opener.problem = nil } }) {} message: {
                if opener.problem == .network { Text("Ce fichier n’est pas encore sur ton iPhone. Il s’ouvrira une fois le serveur joint.") }
            }
    }
}

import SubaCore
import SwiftUI

extension File.Kind {
    public var symbol: String {
        switch self {
        case .image: "photo"
        case .video: "play.rectangle"
        case .audio: "music.note"
        case .voice: "waveform"
        case .page: "doc.richtext"
        case .document, .unknown: "doc"
        }
    }

    /// One of them.
    public var name: String {
        switch self {
        case .image: String(localized: "Image", bundle: .module)
        case .video: String(localized: "Vidéo", bundle: .module)
        case .audio: String(localized: "Son", bundle: .module)
        case .voice: String(localized: "Vocal", bundle: .module)
        case .page: String(localized: "Page", bundle: .module)
        case .document, .unknown: String(localized: "Fichier", bundle: .module)
        }
    }
}

extension File {
    /// The name of a page without its `.html`, which says nothing to anybody.
    public var title: String { kind == .page ? (name as NSString).deletingPathExtension : name }

    /// « PDF · 2,4 Mo », or « Page » for what an agent wrote to be read.
    public var details: String {
        let size = Int64(size).formatted(.byteCount(style: .file))
        let end = (name as NSString).pathExtension.uppercased()
        return kind == .page || end.isEmpty || end.count > 5 ? "\(kind.name) · \(size)" : "\(end) · \(size)"
    }

    /// Width over height, within what a message can show. Those of the agents do not say it.
    var ratio: CGFloat {
        guard let width = info.width, let height = info.height, width > 0, height > 0 else { return kind == .video ? 16 / 9 : 4 / 3 }
        return min(max(width / height, 0.75), 2)
    }
}

extension FileProblem {
    /// Short: it takes the place of the size of a file.
    public var words: String {
        switch self {
        case .noRoom: String(localized: "Plus de place sur \(ThisDevice.yours)", bundle: .module)
        case .gone: String(localized: "Ce fichier n’existe plus", bundle: .module)
        case .unreadable: String(localized: "Fichier illisible", bundle: .module)
        case .refused: String(localized: "Refusé par le serveur", bundle: .module)
        case .network: String(localized: "Pas de connexion", bundle: .module)
        }
    }
}

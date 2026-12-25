import AppKit
import SubaCore
import SwiftUI
import UniformTypeIdentifiers

/// Files that leave the app.
@MainActor
enum Export {
    /// « Enregistrer sous… ». It asks where first: `urls` may have to download them.
    static func save(_ names: [String], _ urls: () async throws -> [URL]) async throws {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        if names.count == 1 {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = names[0]
            guard await panel.beginSheetModal(for: window) == .OK, let target = panel.url, let url = try await urls().first else { return }
            try copy(url, over: target)
        } else {
            let panel = NSOpenPanel()
            (panel.canChooseFiles, panel.canChooseDirectories, panel.canCreateDirectories) = (false, true, true)
            panel.prompt = String(localized: "Enregistrer ici")
            guard await panel.beginSheetModal(for: window) == .OK, let folder = panel.url else { return }
            for url in try await urls() { try FileManager.default.copyItem(at: url, to: free(url.lastPathComponent, in: folder)) }
        }
    }

    /// The user has said yes to the panel, if there was one with this name.
    static func copy(_ url: URL, over target: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: target.path(percentEncoded: false)) else { return try files.copyItem(at: url, to: target) }
        // The former one only goes once the new one is there whole.
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? files.removeItem(at: folder) }
        let new = folder.appending(path: target.lastPathComponent)
        try files.copyItem(at: url, to: new)
        _ = try files.replaceItemAt(target, withItemAt: new)
    }

    /// « Carte.png », then « Carte 2.png ».
    static func free(_ name: String, in folder: URL) -> URL {
        let stem = (name as NSString).deletingPathExtension, end = (name as NSString).pathExtension
        var url = folder.appending(path: name), number = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = folder.appending(path: end.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(end)")
            number += 1
        }
        return url
    }

    /// The menu of macOS, where the mouse is.
    static func share(_ items: [Any]) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow, let view = window.contentView else { return }
        let mouse = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        NSSharingServicePicker(items: items).show(relativeTo: CGRect(origin: mouse, size: CGSize(width: 1, height: 1)), of: view, preferredEdge: .minY)
    }
}

extension File {
    /// For a drag to another app: downloaded once it is dropped.
    func provider(in files: Files) -> NSItemProvider {
        let provider = NSItemProvider(), type = UTType(filenameExtension: (name as NSString).pathExtension) ?? UTType(mimeType: mime) ?? .data
        provider.suggestedName = name
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { done in
            Task {
                do { done(try await files.whole(self), false, nil) } catch { done(nil, false, error) }
            }
            return nil
        }
        return provider
    }
}

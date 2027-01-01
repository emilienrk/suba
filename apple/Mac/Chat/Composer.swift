import PhotosUI
import SubaCore
import SubaUI
import SwiftUI
import UniformTypeIdentifiers

/// The field, and under it what goes with the message.
struct Composer: View {
    @Bindable var model: ChatModel
    @State private var isFull = false
    /// Among the commands that are listed.
    @State private var chosen = 0
    /// The user does not want the list for this word.
    @State private var isListClosed = false
    @State private var recall = Recall()

    private var voice: VoiceInput { model.voice }
    private var isEmpty: Bool { model.draft.text.trimmed.isEmpty && model.attachments.isEmpty }
    private var commands: [Command] {
        guard !isListClosed, let start = model.commandStart else { return [] }
        return model.commands(startingWith: start)
    }
    private var canSend: Bool { !isEmpty && model.attachments.isReady && !(model.isIncognito && model.errand.isRunning) }

    var body: some View {
        @Bindable var draft = model.draft
        VStack(alignment: .leading, spacing: 8) {
            if !commands.isEmpty { CommandList(commands: commands, chosen: min(chosen, commands.count - 1), choose: model.choose) }
            SubAgentBars(model: model)
            VoiceNotice(voice: voice)
            VStack(alignment: .leading, spacing: 10) {
                AttachmentsRow(attachments: model.attachments)
                MessageField(text: $draft.text, label: String(localized: "Message"), isAsking: $model.isAsking,
                             actions: .init(send: send, paste: paste, key: press))
                    .overlay(alignment: .topLeading) {
                        if draft.text.isEmpty { Text("Message").foregroundStyle(Palette.muted).allowsHitTesting(false).accessibilityHidden(true) }
                    }
                if voice.gesture.isRecording { recording } else { buttons }
            }
            .padding(EdgeInsets(top: 12, leading: 14, bottom: 10, trailing: 10))
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
        }
        .font(.body)
        .foregroundStyle(Palette.text)
        .frame(maxWidth: RowList.widest)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .onChange(of: draft.text) { recall.changed(to: draft.text) }
        .onChange(of: model.commandStart) { (chosen, isListClosed) = (0, isListClosed && model.commandStart != nil) }
        .task(id: [model.backend, model.choice.agent]) { await model.client.loadCommands(backend: model.backend, agent: model.choice.agent) }
        .onAppear {
            if model.isNew || !WindowState.shared.isBrowsing { model.isAsking = true }
            WindowState.shared.isBrowsing = false
        }
        .alert("Il n’y a plus de place sur ton Mac", isPresented: $isFull) {} message: {
            Text("Ton message est resté dans le champ. Libère de la place, puis envoie-le à nouveau.")
        }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            AttachMenu(attachments: model.attachments, record: record)
            EngineChoice(model: model)
            Spacer(minLength: 0)
            microphone
            if isEmpty, model.working != nil { stop } else { sendButton }
        }
    }

    // MARK: The voice

    /// What is said is written in the field, until the next click.
    private var microphone: some View {
        Button(action: dictate) {
            Image(systemName: voice.isDictating ? "waveform" : "mic")
                .font(.system(size: 15))
                .symbolEffect(.variableColor, isActive: voice.isDictating)
                .foregroundStyle(voice.isDictating ? Palette.danger : Palette.text)
                .frame(width: 24, height: 28)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(voice.isDictating ? "Arrêter la dictée" : "Dicter")
        .accessibilityLabel(voice.isDictating ? "Arrêter la dictée" : "Dicter")
        .accessibilityIdentifier("dictate")
    }

    private func dictate() {
        voice.language = Preferences.dictationLocale
        voice.words = Vocabulary.words(model.client.agents.map(\.name))
        voice.perform(.dictate, field: Bindable(model.draft).text)
    }

    private func record() {
        voice.language = Preferences.dictationLocale
        voice.words = Vocabulary.words(model.client.agents.map(\.name))
        voice.gesture.startLocked()
        voice.perform(.start, field: Bindable(model.draft).text)
    }

    private var recording: some View {
        HStack(spacing: 10) {
            RecordingBar(voice.gesture, state: voice.state, seconds: voice.seconds, heights: voice.heights) { voice.perform($0) }
            round("arrow.up", "Envoyer le vocal", isOn: voice.state != .starting) {
                voice.gesture.end()
                voice.perform(.send, field: Bindable(model.draft).text)
            }
            .accessibilityIdentifier("voice-send")
        }
    }

    // MARK: What is written

    private func send() {
        // The last words are still to come: they are read first, then sent.
        if voice.isDictating { return dictate() }
        guard canSend else { return }
        if model.run(model.draft.text) { return }
        if model.isIncognito { return model.sendIncognito() }
        if model.send(model.draft.text) { model.draft.text = "" } else { isFull = true }
    }

    private func press(_ key: MessageField.Key) -> Bool {
        if key == .escape, voice.isDictating {
            dictate()
            return true
        }
        if key == .older || key == .newer {
            guard !voice.isDictating else { return false }
            let text = model.draft.text
            guard let found = key == .older ? recall.older(than: text, in: model.sent) : recall.newer(than: text, in: model.sent) else { return false }
            model.draft.text = found
            return true
        }
        let commands = commands
        guard !commands.isEmpty else { return false }
        switch key {
        case .older, .newer: return false
        case .up: chosen = (min(chosen, commands.count - 1) + commands.count - 1) % commands.count
        case .down: chosen = (min(chosen, commands.count - 1) + 1) % commands.count
        case .escape: isListClosed = true
        case .tab: model.choose(commands[min(chosen, commands.count - 1)])
        case .send:
            // The whole name is there: the user sends it, as any other message.
            let command = commands[min(chosen, commands.count - 1)]
            if model.draft.text == "/\(command.name)" { return false }
            model.choose(command)
        }
        return true
    }

    private func paste(_ board: NSPasteboard) -> Bool {
        if let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            model.attachments.add(chosen: files)
            return true
        }
        // Words that were copied with their picture, as from a web page, are words.
        guard board.string(forType: .string) == nil, let image = NSImage(pasteboard: board), let data = image.png else { return false }
        let url = URL.temporaryDirectory.appending(path: "Image \(Date.now.formatted(.iso8601.year().month().day())) \(UUID().uuidString.prefix(4)).png")
        guard (try? data.write(to: url)) != nil else { return false }
        model.attachments.add(taken: url)
        return true
    }

    private var sendButton: some View {
        round("arrow.up", "Envoyer", isOn: canSend, action: send)
            .accessibilityIdentifier("send")
    }

    /// While an agent works. What is written meanwhile can still be sent: it waits for the end.
    private var stop: some View {
        round("stop.fill", "Arrêter la réponse", isOn: !model.errand.isRunning && !model.client.isOffline, action: model.stop)
            .accessibilityIdentifier("stop")
    }

    private func round(_ symbol: String, _ name: LocalizedStringKey, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Palette.accent.opacity(isOn ? 1 : 0.35), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(!isOn)
        .help(Text(name))
        .accessibilityLabel(name)
    }
}

extension NSImage {
    fileprivate var png: Data? { tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) }
}

/// « Sonnet 5.6 », who answers the next message.
private struct EngineChoice: View {
    let model: ChatModel
    @State private var isSearching = false

    var body: some View {
        Menu { EnginePickers(model: model) { isSearching = true } } label: { Text(verbatim: model.answering?.fullName ?? model.modelName) }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .foregroundStyle(Palette.muted)
            .fixedSize()
            .help("Moteur, modèle et effort")
            .accessibilityLabel("Moteur, modèle et effort")
            .accessibilityValue(model.answering?.fullName ?? model.modelName)
            .accessibilityIdentifier("engine")
            .searchingModels(of: model, $isSearching)
    }
}

private struct AttachMenu: View {
    let attachments: Attachments
    let record: () -> Void
    @State private var isChoosingPhotos = false
    @State private var isChoosingFiles = false
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
        Menu {
            Button("Fichier…", systemImage: "folder") { isChoosingFiles = true }
            Button("Photos…", systemImage: "photo") { isChoosingPhotos = true }
            Button("Enregistrer un vocal", systemImage: "waveform", action: record)
        } label: {
            Image(systemName: "plus").font(.system(size: 15, weight: .medium)).frame(width: 15, height: 28).contentShape(.rect.inset(by: -6))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Joindre des fichiers ou des photos")
        .accessibilityLabel("Joindre des fichiers ou des photos")
        .accessibilityIdentifier("attach")
        .photosPicker(isPresented: $isChoosingPhotos, selection: $photos, maxSelectionCount: 20, matching: .any(of: [.images, .videos]),
                      preferredItemEncoding: .current)
        .onChange(of: photos) {
            guard !photos.isEmpty else { return }
            attachments.add(photos)
            photos = []
        }
        .fileImporter(isPresented: $isChoosingFiles, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { attachments.add(chosen: urls) }
        }
    }
}

/// Above the field, while the name of a command is being typed. The arrows choose, Return or Tab takes.
private struct CommandList: View {
    let commands: [Command]
    let chosen: Int
    let choose: (Command) -> Void
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(commands.indices, id: \.self) { index in
                        Button { choose(commands[index]) } label: { line(commands[index], isChosen: index == chosen) }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(index == chosen ? .isSelected : [])
                            .accessibilityIdentifier("command-\(commands[index].name)")
                    }
                }
                .padding(6)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(height, 260))
            .onChange(of: chosen) { scroll.scrollTo(chosen) }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    private func line(_ command: Command, isChosen: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "/\(command.name)").fontWeight(.medium)
            Text(verbatim: command.description).foregroundStyle(isChosen ? .white.opacity(0.85) : Palette.muted).lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(isChosen ? .white : Palette.text)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isChosen ? Palette.accent : .clear, in: .rect(cornerRadius: 10))
        .contentShape(.rect)
    }
}

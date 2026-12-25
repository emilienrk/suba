import SubaCore
import SubaUI
import SwiftUI

/// The bar of the mockup.
struct ComposerView: View {
    let model: ChatModel
    /// The bar grows with the text, and the list has to make room.
    let onResize: (CGFloat) -> Void
    /// Where the choice of the model ends, from the top of the bar: the messages still show beside it.
    let onPlaceEngine: (CGFloat) -> Void
    private static let space = "composer"
    @State private var isFull = false
    /// The words were dictated, and the user has not touched them since.
    @State private var isDictated = false
    @FocusState private var isFocused: Bool

    private var isEmpty: Bool {
        model.draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.attachments.isEmpty && !model.attachments.isLocating
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let start = model.commandStart { CommandList(model: model, start: start) }
            EngineMenu(model: model).onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named(Self.space)).maxY }, action: onPlaceEngine)
            VoiceNotice(voice: model.voice)
            AttachmentsRow(attachments: model.attachments)
            field
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .fixedSize(horizontal: false, vertical: true)
        .coordinateSpace(.named(Self.space))
        .onGeometryChange(for: CGFloat.self, of: \.size.height, action: onResize)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .onChange(of: isFocused) {
            model.isWriting = isFocused
            isDictated = !isFocused && model.voice.isDictating
        }
        .onChange(of: model.voice.isDictating) { isDictated = model.voice.isDictating ? !isFocused : isDictated && !model.draft.text.isEmpty }
        .onChange(of: model.draft.text.isEmpty) { if model.draft.text.isEmpty, !model.voice.isDictating { isDictated = false } }
        .onChange(of: model.isAsking, initial: true) {
            guard model.isAsking else { return }
            (isFocused, model.isAsking) = (true, false)
        }
        .alert("Il n’y a plus de place sur ton iPhone", isPresented: $isFull) {} message: {
            Text("Ton message est resté dans le champ. Libère de la place, puis envoie-le à nouveau.")
        }
    }

    private var isRecording: Bool { model.voice.gesture.isRecording }
    /// During a dictation too, whose words fill the field: it is what stops it. And never away from under a finger.
    private var hasMicrophone: Bool { isEmpty && model.working == nil || model.voice.isDictating || model.voice.gesture.phase != .idle }

    private var field: some View {
        @Bindable var draft = model.draft
        @Bindable var voice = model.voice
        return GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                if !isRecording { AttachButton(attachments: model.attachments) }

                // Under the bar and not in its place: the keyboard would close, and take the microphone away from the finger.
                text($draft.text)
                    .allowsHitTesting(!isRecording)
                    .accessibilityHidden(isRecording)
                    .overlay(alignment: .bottom) {
                        if isRecording {
                            RecordingBar(voice.gesture, state: voice.state, seconds: voice.seconds, heights: voice.heights) { voice.perform($0) }
                        }
                    }

                if hasMicrophone {
                    MicrophoneButton($voice.gesture, isDictating: voice.isDictating, height: voice.height) { outcome in
                        voice.language = Preferences.dictationLocale
                        voice.words = Vocabulary.words(model.client.agents.map(\.name))
                        voice.perform(outcome, field: $draft.text)
                    }
                } else if isEmpty {
                    stop
                } else {
                    send
                }
            }
        }
    }

    private func text(_ text: Binding<String>) -> some View {
        TextField("Message", text: text, prompt: Text(prompt).foregroundStyle(Palette.muted), axis: .vertical)
            .lineLimit(1...6)
            .focused($isFocused)
            .pastesPictures(into: model.attachments)
            .font(.body)
            .foregroundStyle(isDictated ? .clear : Palette.text)
            .overlay { if isDictated { lastWords(text.wrappedValue) } }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .frame(minHeight: 44)
            .opacity(isRecording ? 0 : 1)  // before the glass, which would draw the text anyway
            .contentShape(.rect)
            .onTapGesture { isFocused = true }
            .glassEffect(isRecording ? .identity : .regular.interactive(), in: .rect(cornerRadius: 22))
            .accessibilityIdentifier("field")
    }

    /// Without the cursor, a field stays at its beginning: over it, the same words from their end.
    private func lastWords(_ text: String) -> some View {
        ScrollView {
            Text(text).font(.body).foregroundStyle(Palette.text).frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .onTapGesture { isFocused = true }
        .accessibilityHidden(true)
    }

    private var prompt: LocalizedStringKey { model.voice.isWriting ? "Ton vocal part…" : "Message" }

    /// While an agent works. What is written meanwhile can still be sent: it joins the turn.
    private var stop: some View {
        Button(action: model.stop) {
            Image(systemName: "stop.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .glassEffect(.regular.tint(Palette.accent.opacity(canStop ? 1 : 0.4)).interactive(), in: .circle)
        .disabled(!canStop)
        .accessibilityLabel("Arrêter la réponse")
        .accessibilityIdentifier("stop")
    }

    private var canStop: Bool { !model.errand.isRunning && !model.client.isOffline }

    private var send: some View {
        Button {
            if model.run(model.draft.text) { return }
            if model.isIncognito { return model.sendIncognito() }
            if model.send(model.draft.text) { model.draft.text = "" } else { isFull = true }
        } label: {
            Icon.send.sized(24)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .glassEffect(.regular.tint(Palette.accent.opacity(model.attachments.isReady ? 1 : 0.4)).interactive(), in: .circle)
        .disabled(!model.attachments.isReady || (model.isIncognito && model.errand.isRunning))
        .accessibilityLabel("Envoyer")
        .accessibilityIdentifier("send")
    }
}

/// What the microphone has to say, above the field, for a moment.
private struct VoiceNotice: View {
    let voice: VoiceInput
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let download = Voice.shared.dictation.download, voice.isDictating {
            HStack(spacing: 10) {
                Text("La dictée se télécharge, une seule fois")
                ProgressView(download).labelsHidden().frame(width: 80)
            }
            .modifier(Card())
        } else if let notice = voice.notice {
            HStack(spacing: 10) {
                Text(Self.words(notice))
                if notice == .microphoneRefused {
                    Button("Réglages") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                        .fontWeight(.semibold)
                        .tint(Palette.link)
                }
            }
            .modifier(Card())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("voice-notice")
            .task(id: notice) {
                AccessibilityNotification.Announcement(String(localized: Self.words(notice))).post()
                guard (try? await Task.sleep(for: .seconds(notice == .microphoneRefused ? 10 : 4))) != nil else { return }
                voice.notice = nil
            }
        }
    }

    private struct Card: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(.footnote)
                .foregroundStyle(Palette.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
        }
    }

    private static func words(_ notice: VoiceInput.Notice) -> LocalizedStringResource {
        switch notice {
        case .holdToRecord: "Touche le micro pour dicter, maintiens-le pour un vocal."
        case .microphoneRefused: "Suba n’a pas accès au micro."
        case .dictationUnavailable: "Cet iPhone n’a pas la dictée dans ta langue : enregistre un vocal."
        case .busy: "Le micro est déjà pris."
        case .failed: "Ça n’a pas marché. Un vocal déjà enregistré n’est pas perdu."
        case .failedIncognito: "Ça n’a pas marché. Réessaie."
        case .lost: "Ton vocal n’est pas parti. En incognito, il n’est pas gardé."
        case .leftAsWords: "Ton vocal n’est pas parti. Ses mots sont dans le champ."
        }
    }
}

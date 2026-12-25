import SubaCore
import SwiftUI

/// The options of buttons or of a question. Once answered they keep their place: only what was chosen stands out.
struct OptionsView: View {
    let options: [String]
    let block: Block
    let sending: Sending
    let fill: Color

    var body: some View {
        ButtonsLayout {
            ForEach(options.indices, id: \.self) { index in
                if block.open {
                    Button { sending.send(.option(index)) } label: { Text(options[index]) }
                        .buttonStyle(BlockButtonStyle(fill: fill, font: .subheadline))
                        .overlay(alignment: .topTrailing) { AnswerBadge(sending, .option(index)) }
                        .disabled(sending.answer != nil && sending.answer != .option(index))
                } else {
                    closed(index)
                }
            }
        }
    }

    private func closed(_ index: Int) -> some View {
        let isChosen = block.answer == .option(index)
        return Text(options[index])
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isChosen ? Palette.text : Palette.muted)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: Touch.size)
            .background(isChosen ? fill : .clear, in: .rect(cornerRadius: 14))
            .overlay(alignment: .topTrailing) { if isChosen { AnswerBadge(isWaiting: sending.isWaiting) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(options[index])
            .accessibilityValue(isChosen ? sending.isWaiting ? Text("Ta réponse, en attente d'envoi", bundle: .module)
                : Text("Ta réponse", bundle: .module) : Text("Pas choisi", bundle: .module))
            .accessibilityAddTraits(.isStaticText)
    }
}

/// On the corner of what was answered: a clock until it leaves, then a tick.
struct AnswerBadge: View {
    private enum State { case waiting, sent, failed }
    private let state: State?

    /// Of an answer that is closed.
    init(isWaiting: Bool) {
        state = isWaiting ? .waiting : .sent
    }

    /// Of an answer that is being given.
    init(_ sending: Sending, _ answer: BlockAnswer) {
        state = sending.answer == answer ? .waiting : sending.failed == answer ? .failed : nil
    }

    var body: some View {
        if let state { mark(state) }
    }

    private func mark(_ state: State) -> some View {
        Group {
            switch state {
            case .waiting: WaitingMark()
            case .sent: Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Palette.accent)
            case .failed:
                Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.danger)
                    .accessibilityLabel(Text("Pas envoyé", bundle: .module))
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Palette.muted)
        .padding(2)
        .background(Palette.background, in: .circle)
        .offset(x: 5, y: -6)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

struct QuestionView: View {
    let question: Block.Question
    let block: Block
    let sending: Sending
    let drafts: BlockDrafts
    @State private var reply: String
    @FocusState private var isTyping: Bool

    init(question: Block.Question, block: Block, sending: Sending, drafts: BlockDrafts) {
        self.question = question
        self.block = block
        self.sending = sending
        self.drafts = drafts
        _reply = State(initialValue: drafts.replies[block.id] ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(question.question)
                .font(.callout)
                .lineHeight(.multiple(factor: 1.35))
                .fixedSize(horizontal: false, vertical: true)
            if !question.options.isEmpty {
                OptionsView(options: question.options, block: block, sending: sending, fill: Palette.field)
            }
            if block.open {
                field
            } else if case .text(let text)? = block.answer {
                Text(text)
                    .font(.callout)
                    .padding(.vertical, 8)
                    .fieldBox()
                    .overlay(alignment: .topTrailing) { AnswerBadge(isWaiting: sending.isWaiting) }
                    .accessibilityElement(children: .combine)
            } else if block.answer == nil {
                Text("Sans réponse", bundle: .module).font(.subheadline).foregroundStyle(Palette.muted)
            }
        }
        .card()
    }

    private var field: some View {
        HStack(spacing: 0) {
            TextField(text: $reply, prompt: Text("Répondre", bundle: .module).foregroundStyle(Palette.muted)) {
                Text("Répondre", bundle: .module)
            }
            .font(.callout)
            .submitLabel(.send)
            .onSubmit(send)
            .focused($isTyping)
            .disabled(sending.answer != nil)
            if !words.isEmpty {
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.white, Palette.accent)
                        .frame(width: Touch.size, height: Touch.size)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.trailing, -12)
                .disabled(sending.answer != nil)
                .accessibilityLabel(Text("Envoyer", bundle: .module))
            }
        }
        .fieldBox()
        .contentShape(.rect(cornerRadius: 14))
        .onTapGesture { isTyping = true }
        .overlay(alignment: .topTrailing) { AnswerBadge(sending, .text(words)) }
        .onChange(of: reply) { drafts.replies[block.id] = $1 }
    }

    private var words: String { reply.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send() {
        if !words.isEmpty { sending.send(.text(words)) }
    }
}

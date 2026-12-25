import SubaCore
import SwiftUI

struct ChecklistView: View {
    let list: Block.Checklist
    let block: Block
    let isWaiting: Bool
    let answer: (BlockAnswer) -> Void
    @State private var draft: ChecklistDraft
    @State private var taps = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    init(list: Block.Checklist, block: Block, isWaiting: Bool, answer: @escaping (BlockAnswer) -> Void) {
        self.list = list
        self.block = block
        self.isWaiting = isWaiting
        self.answer = answer
        _draft = State(initialValue: ChecklistDraft(block))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            layout {
                if !list.title.isEmpty {
                    Text(list.title)
                        .font(.callout.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                }
                HStack(spacing: 6) {
                    if isWaiting { WaitingMark() }
                    Text("\(draft.done.count) sur \(list.items.count)", bundle: .module).monospacedDigit().fixedSize()
                }
                .font(.subheadline)
                .foregroundStyle(Palette.muted)
            }
            .padding(.top, 14)
            .padding(.bottom, 4)
            ForEach(list.items.indices, id: \.self, content: item)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
        .background(Palette.card, in: .rect(cornerRadius: 20))
        .onChange(of: block) { draft.receive($1) }
        .sensoryFeedback(.selection, trigger: taps)
    }

    private func item(_ index: Int) -> some View {
        let isDone = draft.done.contains(index)
        return Button {
            taps += 1
            answer(draft.toggle(index))
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                CheckMark(isOn: isDone)
                Text(list.items[index])
                    .strikethrough(isDone)
                    .foregroundStyle(isDone ? Palette.muted : Palette.text)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: Touch.size, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(block.open)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(list.items[index])
        .accessibilityValue(isDone ? Text("Fait", bundle: .module) : Text("À faire", bundle: .module))
        .accessibilityAddTraits(isDone ? [.isToggle, .isSelected] : .isToggle)
        .accessibilityAction { if block.open { answer(draft.toggle(index)) } }
    }
}

/// The round box of an item, on the line of its text.
struct CheckMark: View {
    let isOn: Bool

    var body: some View {
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
            .symbolRenderingMode(.palette)
            .foregroundStyle(isOn ? .white : Palette.muted, Palette.accent)
            .imageScale(.large)
            .font(.body.weight(.medium))
    }
}

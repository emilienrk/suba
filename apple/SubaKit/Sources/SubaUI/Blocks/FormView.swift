import SubaCore
import SwiftUI

struct FormView: View {
    let form: Block.Form
    let block: Block
    let sending: Sending
    let drafts: BlockDrafts
    @State private var draft: FormDraft
    @State private var showsProblems = false
    @FocusState private var focus: String?

    init(form: Block.Form, block: Block, sending: Sending, drafts: BlockDrafts) {
        self.form = form
        self.block = block
        self.sending = sending
        self.drafts = drafts
        _draft = State(initialValue: drafts.forms[block.id] ?? FormDraft(form))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !form.title.isEmpty {
                Text(form.title).font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
            }
            if block.open {
                ForEach(form.fields) { field in
                    FieldView(field: field, value: Binding { draft[field] } set: { draft[field] = $0 },
                              problem: showsProblems ? draft.problem(of: field) : nil, focus: $focus)
                }
                .disabled(sending.answer != nil)
                Button(action: submit) {
                    WorkingLabel(texts: [form.submit.isEmpty ? Text("Envoyer", bundle: .module) : Text(form.submit),
                                         Text("Pas envoyé. Réessayer", bundle: .module)],
                                 shown: sending.failed == nil ? 0 : 1, isWorking: sending.answer != nil)
                }
                    .buttonStyle(.main)
                    .disabled(sending.answer != nil)
            } else {
                answers
            }
        }
        .card()
        .onChange(of: draft) { drafts.forms[block.id] = $1 }
    }

    private func submit() {
        if let answer = draft.answer {
            focus = nil
            return sending.send(answer)
        }
        showsProblems = true
        let wrong = form.fields.filter { draft.problem(of: $0) != nil }
        focus = wrong.first?.id
        let names = wrong.map(\.label).formatted(.list(type: .and))
        AccessibilityNotification.Announcement(String(localized: "À corriger : \(names)", bundle: .module)).post()
    }

    // MARK: Answered

    @ViewBuilder private var answers: some View {
        let values: [String: JSON] = if case .values(let values)? = block.answer { values } else { [:] }
        ForEach(form.fields) { field in
            VStack(alignment: .leading, spacing: 2) {
                Text(field.label).font(.subheadline).foregroundStyle(Palette.muted)
                Text(field.words(values[field.id])).font(.callout)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        }
        HStack(spacing: 6) {
            if sending.isWaiting {
                WaitingMark()
                Text("En attente d'envoi", bundle: .module)
            } else {
                Image(systemName: "checkmark")
                Text("Envoyé", bundle: .module)
            }
        }
        .font(.subheadline)
        .foregroundStyle(Palette.muted)
        .accessibilityElement(children: .combine)
    }
}

/// A field and its control. The control has the same height empty and filled.
private struct FieldView: View {
    let field: Block.Form.Field
    @Binding var value: JSON
    let problem: FormDraft.Problem?
    let focus: FocusState<String?>.Binding
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        switch field.type {
        case .toggle:
            Toggle(isOn: Binding { value.bool ?? false } set: { value = .bool($0) }) { Text(field.label).font(.callout) }
                .tint(Palette.accent)
                .frame(minHeight: Touch.size)
        case .date, .time:
            VStack(alignment: .leading, spacing: 0) {
                title
                MomentField(kind: field.type, label: spoken, isRequired: field.required, value: $value)
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                title
                control
            }
        }
    }

    private var title: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            Text(field.label).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            if field.required || field.type == .number {
                note.lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(problem == nil ? Palette.muted : Palette.danger)
            }
        }
        .font(.subheadline)
        .accessibilityHidden(true)  // the control says it
    }

    private var note: Text {
        switch problem {
        case .missing: Text("\(Image(systemName: "exclamationmark.circle")) À remplir", bundle: .module)
        case .notANumber: Text("\(Image(systemName: "exclamationmark.circle")) Pas un nombre", bundle: .module)
        case nil: field.required ? Text("Obligatoire", bundle: .module) : Text(verbatim: " ")
        }
    }

    private var spoken: String {
        switch problem {
        case .missing: String(localized: "\(field.label), à remplir", bundle: .module)
        case .notANumber: String(localized: "\(field.label), pas un nombre", bundle: .module)
        case nil: field.required ? String(localized: "\(field.label), obligatoire", bundle: .module) : field.label
        }
    }

    @ViewBuilder private var control: some View {
        switch field.type {
        case .choice: choice
        case .choices: choices
        case .longText:
            text.lineLimit(3, reservesSpace: true).padding(.vertical, 11).modifier(TypingBox())
        case .number:
            text.numbersKeyboard().modifier(TypingBox())
        default:
            text.lineLimit(1).modifier(TypingBox())
        }
    }

    private var text: some View {
        TextField(spoken, text: Binding { value.string ?? "" } set: { value = .string($0) }, prompt: Text(verbatim: ""),
                  axis: field.type == .longText ? .vertical : .horizontal)
            .font(.callout)
            .focused(focus, equals: field.id)
            .accessibilityLabel(spoken)
    }

    private var choice: some View {
        Menu {
            Picker(field.label, selection: Binding { value.string } set: { value = $0.map(JSON.string) ?? .null }) {
                if !field.required { Text("Aucun", bundle: .module).tag(String?.none) }
                ForEach(field.options, id: \.self) { Text($0).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 8) {
                (value.string.map { Text($0) } ?? Text("Choisir", bundle: .module))
                    .foregroundStyle(value.string == nil ? Palette.muted : Palette.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
            }
            .font(.callout)
            .fieldBox()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken)
        .accessibilityValue(value.string.map { Text($0) } ?? Text("Rien de choisi", bundle: .module))
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(field.options, id: \.self) { option in
                let chosen = value.array ?? [], isOn = chosen.contains(.string(option))
                Button {
                    // In the order of the options, whatever was touched first.
                    value = .array(field.options.map(JSON.string).filter { $0 == .string(option) ? !isOn : chosen.contains($0) })
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        CheckMark(isOn: isOn)
                        Text(option).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: Touch.size, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(option)
                .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
            }
        }
        .fieldBox()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spoken)
    }
}

/// A date or a time, that may stay empty: the control of iOS always has one.
private struct MomentField: View {
    let kind: Block.Form.Field.Kind
    let label: String
    let isRequired: Bool
    @Binding var value: JSON

    var body: some View {
        HStack(spacing: 4) {
            ZStack(alignment: .leading) {
                picker.opacity(moment == nil ? 0 : 1).disabled(moment == nil).accessibilityHidden(moment == nil)
                if moment == nil {
                    Button { set(.now) } label: {
                        Text("Choisir", bundle: .module)
                            .font(.callout)
                            .foregroundStyle(Palette.muted)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(Palette.field, in: .capsule)
                            .frame(minWidth: Touch.size, minHeight: Touch.size)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label)
                }
            }
            if moment != nil, !isRequired {
                Button { value = .null } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted).frame(width: Touch.size, height: Touch.size).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Effacer", bundle: .module))
            }
        }
        .frame(minHeight: Touch.size)
    }

    private var picker: some View {
        DatePicker(label, selection: Binding { moment?.date ?? .now } set: { set($0) },
                   displayedComponents: kind == .date ? .date : .hourAndMinute)
            .datePickerStyle(.compact)
            .labelsHidden()
            .tint(Palette.link)
            .fixedSize()
    }

    private var moment: Moment? {
        value.string.flatMap { kind == .date ? Moment($0) : Moment(time: $0) }
    }

    private func set(_ date: Date) {
        value = .string(kind == .date ? Moment.day(date) : Moment.time(date))
    }
}

extension View {
    /// Not the pad of digits: it has no minus, and no key to close it.
    fileprivate func numbersKeyboard() -> some View {
        #if os(iOS)
        keyboardType(.numbersAndPunctuation)
        #else
        self
        #endif
    }
}

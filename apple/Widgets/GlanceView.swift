import SubaCore
import SubaUI
import SwiftUI
import WidgetKit

struct GlanceView: View {
    let entry: GlanceEntry
    @Environment(\.widgetFamily) private var family

    private var reading: Glance.Reading { entry.reading }

    var body: some View {
        Group {
            if let glance = reading.glance {
                switch family {
                case .accessoryCircular: Circular(glance: glance, entry: entry)
                case .accessoryRectangular: Rectangular(glance: glance, entry: entry)
                case _ where glance.isQuiet: Quiet(entry: entry)
                // The others have nothing more to show when the content is hidden.
                case _ where family == .systemSmall || glance.lines(1).isEmpty: Totals(glance: glance, entry: entry)
                case .systemMedium: Medium(glance: glance, entry: entry)
                default: Large(glance: glance, entry: entry)
                }
            } else {
                Note(problem: reading.problem)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(reading.glance?.link)
        .containerBackground(for: .widget) { if !family.isAccessory { Palette.card } }
    }
}

extension GlanceEntry {
    /// The app has not given the new ones yet.
    fileprivate func name(of agent: String) -> String { agents[agent]?.name ?? String(localized: "Un agent") }
}

extension WidgetFamily {
    fileprivate var isAccessory: Bool { self == .accessoryCircular || self == .accessoryRectangular }
}

// MARK: The three numbers

/// What is counted, in the order that matters.
private enum Count: CaseIterable {
    case questions, work, unread

    var symbol: String {
        switch self {
        case .questions: "questionmark.bubble.fill"
        case .work: "bolt.fill"
        case .unread: "tray.full.fill"
        }
    }

    var color: Color {
        switch self {
        case .questions: Palette.link
        case .work: Palette.live
        case .unread: Palette.muted
        }
    }

    func number(in glance: Glance) -> Int {
        switch self {
        case .questions: glance.questions.count
        case .work: glance.work.count
        case .unread: glance.unread.count
        }
    }

    func words(_ number: Int) -> LocalizedStringKey {
        switch self {
        case .questions: number < 2 ? "question" : "questions"
        case .work: "au travail"
        case .unread: "à lire"
        }
    }

    func label(_ number: Int) -> Text { Text("\(number) \(Text(words(number)))") }
}

/// All of them on one line, above the rows of a list.
private struct Numbers: View {
    let glance: Glance
    let entry: GlanceEntry

    var body: some View {
        HStack {
            ViewThatFits(in: .horizontal) {
                line(hasWords: true)
                line(hasWords: false)
            }
            Spacer(minLength: 0)
            Stamp(entry: entry)
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
    }

    private func line(hasWords: Bool) -> some View {
        HStack(spacing: 14) {
            ForEach(Count.allCases.filter { $0.number(in: glance) > 0 }, id: \.self) { count in
                let number = count.number(in: glance)
                HStack(spacing: 4) {
                    Image(systemName: count.symbol).foregroundStyle(count.color).widgetAccentable()
                    Text(number, format: .number).foregroundStyle(Palette.text)
                    if hasWords { Text(count.words(number)).foregroundStyle(Palette.muted) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(count.label(number))
            }
        }
    }
}

/// When the server could not be reached: what is shown is what it last said.
private struct Stamp: View {
    let entry: GlanceEntry
    var hasTime = true

    var body: some View {
        if entry.reading.problem == .unreachable {
            HStack(spacing: 3) {
                Image(systemName: "wifi.slash")
                if hasTime { Text(entry.reading.at, style: .time) }
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(Palette.muted)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Serveur injoignable depuis \(entry.reading.at, style: .time)"))
        }
    }
}

// MARK: One for each size

private struct Totals: View {
    let glance: Glance
    let entry: GlanceEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Count.allCases, id: \.self) { count in
                let number = count.number(in: glance)
                HStack(spacing: 8) {
                    Image(systemName: count.symbol).font(.body).foregroundStyle(count.color).frame(width: 24).widgetAccentable()
                    Text(number, format: .number).font(.title2.weight(.bold)).monospacedDigit().foregroundStyle(Palette.text)
                    Text(count.words(number)).font(.footnote).foregroundStyle(Palette.muted)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .opacity(number == 0 ? 0.4 : 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            Stamp(entry: entry)
        }
    }
}

private struct Medium: View {
    let glance: Glance
    let entry: GlanceEntry

    var body: some View {
        if let question = glance.questions.first.first {
            QuestionCard(question: question, glance: glance, entry: entry)
        } else {
            Rows(glance: glance, entry: entry, lines: glance.lines(3))
        }
    }
}

private struct Large: View {
    let glance: Glance
    let entry: GlanceEntry

    var body: some View {
        let lines = glance.lines(8)
        if let question = glance.questions.first.first {
            VStack(spacing: 14) {
                QuestionCard(question: question, glance: glance, entry: entry).fixedSize(horizontal: false, vertical: lines.count > 1)
                if lines.count > 1 {
                    Divider().overlay(Palette.line)
                    Rows(glance: glance, entry: entry, lines: Array(lines.dropFirst()))
                }
            }
        } else {
            Rows(glance: glance, entry: entry, lines: lines)
        }
    }
}

private struct Rectangular: View {
    let glance: Glance
    let entry: GlanceEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let question = glance.questions.first.first {
                HStack {
                    Label { Text(entry.name(of: question.agent)) } icon: { Image(systemName: Count.questions.symbol) }
                        .font(.headline)
                        .widgetAccentable()
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Stamp(entry: entry, hasTime: false)
                }
                Text(question.words).font(.footnote).lineLimit(2).privacySensitive()
            } else if glance.isQuiet {
                Label("Rien ne t’attend", systemImage: "checkmark.circle").font(.headline)
            } else {
                ForEach(Count.allCases.filter { $0.number(in: glance) > 0 }, id: \.self) { count in
                    let number = count.number(in: glance)
                    Label { count.label(number) } icon: { Image(systemName: count.symbol) }
                        .fontWeight(count == .questions ? .semibold : .regular)
                        .accessibilityElement(children: .combine)
                }
                Stamp(entry: entry)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The number that waits for the user.
private struct Circular: View {
    let glance: Glance
    let entry: GlanceEntry

    var body: some View {
        let count = glance.questions.count > 0 ? Count.questions : .unread, number = count.number(in: glance)
        ZStack {
            AccessoryWidgetBackground()
            if number == 0 {
                Image(systemName: glance.work.count > 0 ? Count.work.symbol : "checkmark").font(.title2).widgetAccentable()
                    .accessibilityLabel(glance.work.count > 0 ? "\(glance.work.count) au travail" : "Rien ne t’attend")
            } else {
                VStack(spacing: 0) {
                    Image(systemName: entry.reading.problem == .unreachable ? "wifi.slash" : count.symbol).font(.footnote)
                    Text(number, format: .number).font(.title2.weight(.bold)).minimumScaleFactor(0.6).widgetAccentable()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(count.label(number))
            }
        }
    }
}

// MARK: Nothing to say, or nobody to say it

private struct Quiet: View {
    let entry: GlanceEntry

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle").font(.largeTitle.weight(.light)).foregroundStyle(Palette.live).widgetAccentable()
            Text("Rien ne t’attend").font(.subheadline.weight(.medium)).foregroundStyle(Palette.text)
            Stamp(entry: entry)
        }
        .multilineTextAlignment(.center)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }
}

private struct Note: View {
    let problem: Glance.Reading.Problem?
    @Environment(\.widgetFamily) private var family

    private var symbol: String {
        switch problem {
        case .unpaired: "link"
        case .outdated: "arrow.up.circle"
        case .unreachable, nil: "wifi.slash"
        }
    }

    private var words: LocalizedStringKey {
        switch problem {
        case .unpaired: "Relie cet iPhone à ton serveur, dans Suba."
        case .outdated: "Mets ton serveur à jour pour voir ce qui t’attend."
        case .unreachable, nil: "Ton serveur est injoignable."
        }
    }

    var body: some View {
        if family == .accessoryCircular {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: symbol).font(.title3).accessibilityLabel(words)
            }
        } else if family == .accessoryRectangular {
            Label(words, systemImage: symbol).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.title2).foregroundStyle(Palette.muted).accessibilityHidden(true)
                Text(words).font(.footnote).foregroundStyle(Palette.muted).multilineTextAlignment(.center).minimumScaleFactor(0.7)
            }
        }
    }
}

// MARK: The first question

extension Glance.Question {
    fileprivate var words: String {
        switch type {
        case .question: text ?? ""
        case .approval: String(localized: "Demande ton accord.")
        case .phone: String(localized: "Demande quelque chose à ton iPhone.")
        case .unknown: String(localized: "A besoin de toi.")
        }
    }
}

private struct QuestionCard: View {
    let question: Glance.Question
    let glance: Glance
    let entry: GlanceEntry

    /// The question is read whole before it is answered: when it is long, or its text large, it takes the place of the face.
    var body: some View {
        ViewThatFits(in: .vertical) {
            card(hasFace: true) { $0.fixedSize(horizontal: false, vertical: true) }
            card(hasFace: false) { $0.fixedSize(horizontal: false, vertical: true) }
            card(hasFace: false) { $0.minimumScaleFactor(0.85) }
        }
        .invalidatableContent()
    }

    private func card(hasFace: Bool, words: (Text) -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Link(destination: link) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        if hasFace { Face(avatar: entry.agents[question.agent]?.avatar, size: 34) }
                        header(hasFace ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 6)))
                        Spacer(minLength: 0)
                        if glance.questions.count > 1 {
                            Text("1 sur \(glance.questions.count)").font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(Palette.muted)
                                .accessibilityLabel("Une question sur \(glance.questions.count)")
                        }
                        Stamp(entry: entry)
                    }
                    .lineLimit(1)
                    words(Text(question.words)).font(.subheadline).foregroundStyle(Palette.text).privacySensitive()
                }
                .accessibilityElement(children: .combine)
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            buttons
        }
    }

    private func header(_ layout: AnyLayout) -> some View {
        layout {
            Text(entry.name(of: question.agent)).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text).layoutPriority(1)
            Text(question.title.inUserWords).font(.caption).foregroundStyle(Palette.muted).privacySensitive()
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            ForEach(Array(question.choices.enumerated()), id: \.offset) { place, option in
                Button(intent: ChooseOptionIntent(option: place, block: question.block, conversation: question.conversation, message: question.message)) {
                    Text(option).lineLimit(option.contains(" ") ? 2 : 1).modifier(Pill(isAccent: place == 0))
                }
                .buttonStyle(.plain)
            }
            if question.hasMore {
                Link(destination: link) { more.lineLimit(1).modifier(Pill()) }
            }
        }
        .privacySensitive()
    }

    private var link: URL { Glance.link(question.conversation) }

    private var more: Text {
        question.type != .question ? Text("Ouvrir") : question.choices.isEmpty ? Text("Répondre") : Text("Autre…")
    }
}

private struct Pill: ViewModifier {
    var isAccent = false
    @Environment(\.widgetRenderingMode) private var mode

    func body(content: Content) -> some View {
        content
            .font(.footnote.weight(.semibold))
            .minimumScaleFactor(0.75)
            .multilineTextAlignment(.center)
            .foregroundStyle(isAccent && mode == .fullColor ? .white : Palette.text)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
            // `Palette.field` is lost on a dark widget: iOS lights its background.
            .background(isAccent && mode == .fullColor ? Palette.accent : Palette.text.opacity(isAccent ? 0.25 : 0.08), in: .rect(cornerRadius: 12))
            .contentShape(.rect)
    }
}

// MARK: The rows

private struct Rows: View {
    let glance: Glance
    let entry: GlanceEntry
    let lines: [Glance.Line]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Numbers(glance: glance, entry: entry)
            // As many as there is room for: it depends on the size of the text.
            ViewThatFits(in: .vertical) {
                ForEach((0...lines.count).reversed(), id: \.self) { count in
                    VStack(spacing: 10) {
                        ForEach(lines.prefix(count), id: \.self) { line in
                            Link(destination: Glance.link(line.conversation)) { Row(line: line, entry: entry) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

private struct Row: View {
    let line: Glance.Line
    let entry: GlanceEntry

    var body: some View {
        switch line {
        case .question(let question):
            row(question.agent, question.words, Text(question.title.inUserWords), .questions)
        case .work(let subject):
            let time = Text(timerInterval: subject.at...subject.at.addingTimeInterval(8 * 3_600), countsDown: false)  // as in a Live Activity
            row(subject.agent, subject.title.inUserWords, Text("\(entry.name(of: subject.agent)) · \(time)"), .work)
        case .unread(let subject):
            let time = Text(.currentDate, format: .reference(to: subject.at, maxFieldCount: 1))
            row(subject.agent, subject.title.inUserWords, Text("\(entry.name(of: subject.agent)) · \(time)"), .unread)
        }
    }

    private func row(_ agent: String, _ title: String, _ details: Text, _ count: Count) -> some View {
        HStack(spacing: 10) {
            Face(avatar: entry.agents[agent]?.avatar, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.text).lineLimit(count == .questions ? 2 : 1).privacySensitive()
                details.font(.caption).monospacedDigit().foregroundStyle(Palette.muted).lineLimit(1).privacySensitive()
            }
            Spacer(minLength: 0)
            Image(systemName: count.symbol).font(.footnote).foregroundStyle(count.color).widgetAccentable().accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// `AvatarView`, but for a home screen that is tinted or clear: iOS only keeps the opacity there, and a white symbol would be lost
/// in its circle.
private struct Face: View {
    let avatar: Agent.Avatar?
    let size: CGFloat
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        if mode == .fullColor {
            AvatarView(avatar, size: size)
        } else {
            AvatarView(symbol: avatar?.symbol ?? "sparkle", color: .white.opacity(0.2), size: size)
        }
    }
}

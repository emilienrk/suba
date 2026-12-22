import AVFAudio
import Speech
import SwiftUI

/// Probe 2: does SpeechTranscriber write French well, and does a list of words help it? The same recording is
/// transcribed twice, so that only the list changes.
@MainActor @Observable
final class DictationProbe {
    struct Result: Codable {
        var plain: String
        var helped: String
    }

    static let phrases = [
        "Regarde pourquoi la sauvegarde du homelab a échoué cette nuit.",
        "Redémarre le conteneur Caddy sur Proxmox, puis vérifie le certificat.",
        "Mets-moi un rappel demain à dix-huit heures pour la séance de jambes.",
        "Compare Claude, Codex et Antigravity sur cette question.",
        "Est-ce que restic a bien supprimé les copies de plus de trente jours ?",
        "Ajoute un index partiel dans SQLite et lance pytest.",
        "Ouvre une pull request sur le dépôt Suba, mais ne la fusionne pas.",
        "Il me faut la liste des courses pour samedi : des œufs, du beurre et du thym.",
        "Cherche les horaires du train Clermont-Ferrand Paris de vendredi soir.",
        "Résume l’article en trois phrases, sans jargon.",
    ]
    static let words = [
        "homelab", "Caddy", "Proxmox", "Claude", "Codex", "Antigravity", "restic", "SQLite", "pytest", "pull request", "Suba",
        "opencode", "Hermes", "workbench",
    ]

    private(set) var results: [Int: Result] = [:]
    private(set) var recording: Int?
    private(set) var status = ""
    @ObservationIgnored private var recorder: AVAudioRecorder?

    init() {
        if let data = UserDefaults.standard.data(forKey: "dictation") {
            results = (try? JSONDecoder().decode([Int: Result].self, from: data)) ?? [:]
        }
    }

    func prepare() async {
        guard SpeechTranscriber.isAvailable else { return status = "✗ SpeechTranscriber n’existe pas sur cet appareil" }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "fr_FR")) else {
            return status = "✗ le français n’est pas dans la liste de SpeechTranscriber"
        }
        do {
            let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                status = "Téléchargement du modèle français…"
                try await request.downloadAndInstall()
            }
            status = "✓ modèle prêt : \(locale.identifier)"
        } catch {
            status = "✗ modèle : \(error.localizedDescription)"
        }
    }

    func toggle(_ index: Int) async {
        let file = URL.temporaryDirectory.appending(path: "phrase.caf")
        if recording == index {
            recorder?.stop()
            recorder = nil
            recording = nil
            await transcribe(file, index: index)
            return
        }
        guard recording == nil, await AVAudioApplication.requestRecordPermission() else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.record, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            recorder = try AVAudioRecorder(url: file, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
            ])
            recorder?.record()
            recording = index
        } catch {
            status = "✗ micro : \(error.localizedDescription)"
        }
    }

    private func transcribe(_ file: URL, index: Int) async {
        status = "Transcription…"
        do {
            results[index] = try await Result(plain: text(file, words: []), helped: text(file, words: Self.words))
            UserDefaults.standard.set(try JSONEncoder().encode(results), forKey: "dictation")
            status = summary
        } catch {
            status = "✗ transcription : \(error.localizedDescription)"
        }
    }

    private func text(_ file: URL, words: [String]) async throws -> String {
        let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "fr_FR")) ?? Locale(identifier: "fr_FR")
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let context = AnalysisContext()
        context.contextualStrings[.general] = words
        let analyzer = try await SpeechAnalyzer(
            inputAudioFile: AVAudioFile(forReading: file), modules: [transcriber], analysisContext: context, finishAfterFile: true)
        var text = ""
        for try await result in transcriber.results { text += String(result.text.characters) }
        withExtendedLifetime(analyzer) {}  // it stops when it goes away
        return text.trimmingCharacters(in: .whitespaces)
    }

    var summary: String {
        let plain = results.map { Self.mistakes($1.plain, expected: Self.phrases[$0]) }.reduce(0, +)
        let helped = results.map { Self.mistakes($1.helped, expected: Self.phrases[$0]) }.reduce(0, +)
        let total = results.keys.map { Self.normalized(Self.phrases[$0]).count }.reduce(0, +)
        return "\(results.count) phrases, \(total) mots : \(plain) faux sans aide, \(helped) avec la liste"
    }

    /// Words added, lost or changed.
    static func mistakes(_ text: String, expected: String) -> Int {
        let heard = normalized(text), expected = normalized(expected)
        var row = Array(0...heard.count)
        for (i, word) in expected.enumerated() {
            var previous = row[0]
            row[0] = i + 1
            for (j, other) in heard.enumerated() {
                let best = min(row[j + 1] + 1, row[j] + 1, previous + (word == other ? 0 : 1))
                previous = row[j + 1]
                row[j + 1] = best
            }
        }
        return row[heard.count]
    }

    private static func normalized(_ text: String) -> [Substring] {
        text.lowercased().split { !($0.isLetter || $0.isNumber) }
    }
}

struct DictationProbeScreen: View {
    @State private var probe = DictationProbe()

    var body: some View {
        List {
            Section {
                Text("Touche une phrase, lis-la à voix haute comme tu parlerais, puis touche-la de nouveau.")
                Text(probe.status).font(.footnote.monospaced())
            }
            ForEach(DictationProbe.phrases.indices, id: \.self) { index in
                Section {
                    Button { Task { await probe.toggle(index) } } label: {
                        Label(DictationProbe.phrases[index], systemImage: probe.recording == index ? "stop.circle.fill" : "mic")
                    }
                    .tint(probe.recording == index ? .red : .primary)
                    if let result = probe.results[index] {
                        line("Sans aide", result.plain, index: index)
                        line("Avec la liste", result.helped, index: index)
                    }
                }
            }
        }
        .navigationTitle("Dictée")
        .navigationBarTitleDisplayMode(.inline)
        .task { await probe.prepare() }
    }

    private func line(_ title: LocalizedStringKey, _ text: String, index: Int) -> some View {
        let mistakes = DictationProbe.mistakes(text, expected: DictationProbe.phrases[index])
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text("\(mistakes) faux").foregroundStyle(mistakes == 0 ? .green : .orange)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            Text(text.isEmpty ? "(rien)" : text)
        }
    }
}

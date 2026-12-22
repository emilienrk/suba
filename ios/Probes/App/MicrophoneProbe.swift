import ActivityKit
import AppIntents
import AVFAudio
import SwiftUI

/// Probe 1: can the Action button open the microphone without opening the app, unlocked, then locked?
struct RecordProbeIntent: AudioRecordingIntent {
    static let title: LocalizedStringResource = "Sonde : micro"
    static let description = IntentDescription("Enregistre en arrière-plan. Un second appui arrête.")
    static let supportedModes: IntentModes = .background

    func perform() async throws -> some IntentResult {
        await MicrophoneProbe.shared.toggle(from: "bouton Action")
        return .result()
    }
}

struct ProbeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RecordProbeIntent(), phrases: ["Enregistrer avec \(.applicationName)"],
                    shortTitle: "Sonde : micro", systemImageName: "mic")
    }
}

@MainActor @Observable
final class MicrophoneProbe {
    static let shared = MicrophoneProbe()

    private(set) var log: [String] = UserDefaults.standard.stringArray(forKey: "microphone") ?? []
    private(set) var isRecording = false
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var peak: Float = -160
    @ObservationIgnored private var meter: Task<Void, Never>?

    func toggle(from origin: String) async {
        if isRecording { await stop() } else { await start(from: origin) }
    }

    private func start(from origin: String) async {
        let app = UIApplication.shared
        let state = switch app.applicationState {
        case .active: "app à l’écran"
        case .inactive: "app inactive"
        default: "app en arrière-plan"
        }
        write("— \(origin), \(state), iPhone \(app.isProtectedDataAvailable ? "déverrouillé" : "verrouillé")")
        guard AVAudioApplication.shared.recordPermission == .granted else {
            return write("✗ micro pas encore autorisé : lance une fois la sonde depuis l’app")
        }
        StopProbeIntent.stop = { await MicrophoneProbe.shared.stop() }
        do {
            // iOS wants the activity before the microphone, and stops the recording without one.
            _ = try Activity.request(
                attributes: ProbeActivity(startedAt: .now), content: .init(state: .init(status: "J’écoute", level: 0), staleDate: nil))
            write("✓ activité en direct affichée")
        } catch {
            write("✗ activité en direct refusée : \(error.localizedDescription)")
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
            let file = URL.temporaryDirectory.appending(path: "probe.m4a")
            let recorder = try AVAudioRecorder(url: file, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1,
            ])
            recorder.isMeteringEnabled = true
            guard recorder.record() else { throw CocoaError(.featureUnsupported) }
            self.recorder = recorder
            isRecording = true
            write("✓ micro ouvert")
        } catch {
            write("✗ micro refusé : \(error.localizedDescription) (\((error as NSError).code))")
            await end("Micro refusé")
            return
        }
        peak = -160
        meter = Task {
            while !Task.isCancelled, let recorder {
                recorder.updateMeters()
                peak = max(peak, recorder.peakPower(forChannel: 0))
                let level = Double(max(0, 1 + recorder.averagePower(forChannel: 0) / 50))
                await Self.show(level)
                if recorder.currentTime > 60 { return await stop() }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    func stop() async {
        guard let recorder else { return }
        meter?.cancel()
        let seconds = recorder.currentTime
        recorder.stop()
        self.recorder = nil
        isRecording = false
        // An open microphone that only gives silence would be a refusal too.
        write(String(format: "%@ %.1f s enregistrées, pic à %.0f dB", peak > -50 ? "✓ son reçu :" : "✗ silence :", seconds, peak))
        await end("Terminé")
    }

    private func end(_ status: String) async {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        await Self.close(status)
    }

    private nonisolated static func show(_ level: Double) async {
        for activity in Activity<ProbeActivity>.activities {
            await activity.update(.init(state: .init(status: "J’écoute", level: level), staleDate: nil))
        }
    }

    private nonisolated static func close(_ status: String) async {
        for activity in Activity<ProbeActivity>.activities {
            await activity.end(.init(state: .init(status: status, level: 0), staleDate: nil), dismissalPolicy: .after(.now + 4))
        }
    }

    func clear() {
        log = []
        UserDefaults.standard.set(log, forKey: "microphone")
    }

    private func write(_ line: String) {
        log.append("\(Date.now.formatted(date: .omitted, time: .standard))  \(line)")
        UserDefaults.standard.set(log, forKey: "microphone")
    }
}

struct MicrophoneProbeScreen: View {
    private let probe = MicrophoneProbe.shared

    var body: some View {
        List {
            Section {
                Text("1. Touche « Essayer ici » et autorise le micro. Parle, puis arrête.")
                Text("2. Réglages, Bouton Action, Raccourci, puis « Sonde : micro » de Suba.")
                Text("3. Ferme l’app en la balayant. Appuie longuement sur le bouton Action, parle, appuie de nouveau.")
                Text("4. Recommence avec l’iPhone verrouillé, puis reviens lire le journal.")
            }
            Section {
                Button(probe.isRecording ? "Arrêter" : "Essayer ici") {
                    Task {
                        guard await AVAudioApplication.requestRecordPermission() else { return }
                        await probe.toggle(from: "dans l’app")
                    }
                }
            }
            Section("Journal") {
                ForEach(probe.log.indices, id: \.self) { Text(probe.log[$0]).font(.footnote.monospaced()) }
                if !probe.log.isEmpty { Button("Effacer", role: .destructive) { probe.clear() } }
            }
        }
        .navigationTitle("Micro")
        .navigationBarTitleDisplayMode(.inline)
    }
}

import AVFAudio
import SubaCore

/// The only place that touches the audio session. Whoever wants the sound asks for it here, and gives it back.
@MainActor
final class AudioDesk {
    enum Event {
        /// Another part of the app took the sound, or iOS did, for a call or another app.
        case taken
        /// iOS gives it back, and says that going on is expected.
        case returned
        /// Nothing must come out of the speaker by surprise.
        case headphonesLeft
    }

    private var holder: (use: AudioUse, tell: (Event) -> Void)?
    /// Each change of the session waits for the one before.
    private var last: Task<Void, Never>?
    private var tokens: [NotificationCenter.ObservationToken] = []

    init() {
        let center = NotificationCenter.default, session = AVAudioSession.sharedInstance()
        tokens = [
            center.addObserver(of: session, for: .didBecomeInactive) { [weak self] message in
                if case .systemInterruption = message.deactivationResult { self?.holder?.tell(.taken) }
            },
            center.addObserver(of: session, for: .resumptionRecommendation) { [weak self] message in
                if message.recommendation == .shouldResume { self?.holder?.tell(.returned) }
            },
        ]
        Task { [weak self] in
            let reasons = center.notifications(named: AVAudioSession.routeChangeNotification)
                .compactMap { $0.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt }
            for await reason in reasons where reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                self?.holder?.tell(.headphonesLeft)
            }
        }
        Task { [weak self] in
            // Every player and every recorder is dead after this.
            for await _ in center.notifications(named: AVAudioSession.mediaServicesWereResetNotification).map({ _ in }) {
                self?.holder?.tell(.taken)
            }
        }
    }

    /// `busy`: the microphone is in use, here or by a call. Asking again for the same use opens the session again.
    func take(_ use: AudioUse, _ tell: @escaping (Event) -> Void) async throws {
        if let holder, holder.use != use {
            guard holder.use.gives(wayTo: use) else { throw VoiceError.busy }
            holder.tell(.taken)
        }
        holder = (use, tell)
        let opening = Task { [last] in
            await last?.value
            try await Self.open(use)
        }
        last = Task { _ = try? await opening.value }
        do {
            try await opening.value
        } catch {
            if holder?.use == use { holder = nil }
            throw VoiceError.busy
        }
    }

    func leave(_ use: AudioUse) {
        guard holder?.use == use else { return }
        holder = nil
        last = Task { [last] in
            await last?.value
            if holder == nil { await Self.close() }
        }
    }

    @concurrent private static func close() async {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)  // the music comes back
    }

    @concurrent private static func open(_ use: AudioUse) async throws {
        let session = AVAudioSession.sharedInstance()
        switch use {
        case .playback:
            try session.setCategory(.playback, mode: .spokenAudio)
        case .recording, .dictation:
            // The microphone of the headphones, in high quality where they can: that needs an output too.
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .bluetoothHighQualityRecording])
            try session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try session.setPrefersNoInterruptionsFromSystemAlerts(true)  // a call takes the sound when it is answered, not when it rings
        }
        // Not `activate`, new in iOS 27: the engine then finds an input without a format, and does not start.
        try session.setActive(true)
    }
}

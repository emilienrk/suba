import Foundation
import Observation
import SubaCore

/// Records a voice note. Everything is on the disk as it is said: whatever happens, `restore` finds it again.
@MainActor @Observable
final class VoiceRecorder {
    enum State {
        case idle
        /// The microphone is opening, which can take a moment.
        case starting
        case recording
        /// By the user, or by a call. The user goes on, sends or cancels.
        case paused
    }

    private(set) var state = State.idle
    private(set) var seconds = 0.0
    /// The last ones, ten for each second, between 0 and 1.
    private(set) var heights: [Double] = []

    @ObservationIgnored private let desk: AudioDesk
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var recordings: Recordings?
    @ObservationIgnored private var recording: Recordings.Recording?
    @ObservationIgnored private var finishing: Set<String> = []
    @ObservationIgnored private var microphone: Microphone?
    @ObservationIgnored private var opening: Task<Void, any Error>?
    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?

    private static let incognitoFolder = URL.temporaryDirectory.appending(path: "Voice", directoryHint: .isDirectory)
    private static let shown = 80

    init(desk: AudioDesk, folder: URL) {
        self.desk = desk
        self.folder = folder
        try? FileManager.default.removeItem(at: Self.incognitoFolder)
    }

    // MARK: What the user does

    /// Throws a `VoiceError`, or a `CancellationError` after `cancel`.
    func start(in conversation: String, first: Conversation.Choice? = nil, incognito: Bool = false) async throws {
        guard state == .idle else { throw VoiceError.busy }
        state = .starting
        try await open {
            if try await Voice.allowMicrophone() { throw VoiceError.justAllowed }
            let recordings = try Recordings(folder: incognito ? Self.incognitoFolder : self.folder)
            (self.recordings, self.recording) = (recordings, try recordings.begin(in: conversation, first: first))
        }
    }

    func pause() {
        guard state == .recording else { return }
        close()
        state = .paused
    }

    /// It is still paused if this throws.
    func resume() async throws {
        guard state == .paused else { return }
        state = .starting
        try await open {}
    }

    /// Null when nothing was said. The note stays on the disk until its `discard`.
    func finish() async throws -> VoiceNote? {
        _ = try? await opening?.value
        guard let recordings, let recording else { return nil }
        close()
        reset()
        finishing.insert(recording.id)
        defer { finishing.remove(recording.id) }
        await writing?.value
        return try await recordings.note(of: recording)
    }

    func cancel() {
        opening?.cancel()
        close()
        if let recording { recordings?.discard(recording) }
        reset()
    }

    /// The screen leaves in the middle. What was said stays on the disk, for `restore`.
    func leave() {
        opening?.cancel()
        close()
        reset()
    }

    /// In pause again, what was left in this conversation. False when there is nothing, or when another one records.
    func restore(in conversation: String) async -> Bool {
        await writing?.value
        guard let recordings = try? Recordings(folder: folder) else { return false }
        for left in halves(recordings) where left.conversation == conversation {
            guard let progress = await recordings.progress(of: left) else { continue }
            guard state == .idle, !Task.isCancelled else { return false }
            (self.recordings, recording, state) = (recordings, left, .paused)
            (seconds, heights) = (progress.seconds, progress.heights.suffix(Self.shown))
            return true
        }
        return false
    }

    /// The notes that the user sent, and that the app did not have the time to hand over, the first ones first.
    func leaving() async -> [VoiceNote] {
        guard let recordings = try? Recordings(folder: folder) else { return [] }
        var notes: [VoiceNote] = []
        for left in free(recordings) where recordings.isOver(left) {
            if let note = try? await recordings.note(of: left) { notes.append(note) }
        }
        return notes
    }

    /// The first one that was left in the middle, and that fits. With how long it is.
    func half(where fits: (Recordings.Recording) -> Bool) async -> (Recordings.Recording, seconds: Double)? {
        await writing?.value
        guard let recordings = try? Recordings(folder: folder) else { return nil }
        for left in halves(recordings) where fits(left) {
            if let progress = await recordings.progress(of: left) { return (left, progress.seconds) }
        }
        return nil
    }

    func note(of left: Recordings.Recording) async throws -> VoiceNote? { try await Recordings(folder: folder).note(of: left) }

    func discard(_ left: Recordings.Recording) { try? Recordings(folder: folder).discard(left) }

    private func halves(_ recordings: Recordings) -> [Recordings.Recording] { free(recordings).filter { !recordings.isOver($0) } }

    /// Neither the one that is being recorded, nor one that is on its way.
    private func free(_ recordings: Recordings) -> [Recordings.Recording] {
        recordings.waiting().filter { $0.id != recording?.id && !finishing.contains($0.id) }
    }

    /// Whether the app died, or failed, before the end of a note. Without a look inside.
    func hasLeft(in conversation: String) -> Bool { !left(in: conversation).isEmpty }

    /// The same, once it is ready. Null when nothing was said.
    func note(leftIn conversation: String) async throws -> VoiceNote? {
        guard let first = left(in: conversation).first else { return nil }
        return try await Recordings(folder: folder).note(of: first)
    }

    func discard(leftIn conversation: String) {
        for old in left(in: conversation) { try? Recordings(folder: folder).discard(old) }
    }

    private func left(in conversation: String) -> [Recordings.Recording] {
        ((try? Recordings(folder: folder))?.waiting() ?? []).filter { $0.conversation == conversation }
    }

    /// This iPhone is not paired any more.
    func forget() async {
        cancel()
        await writing?.value
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: The microphone

    private func open(_ prepare: @escaping () async throws -> Void) async throws {
        let opening = Task { [writing] in
            await writing?.value
            try await prepare()
            try Task.checkCancellation()
            try await desk.take(.recording) { event in if case .taken = event { self.pause() } }
            try Task.checkCancellation()
            guard let recordings, let recording else { return }
            let microphone = Microphone()
            try await microphone.open()
            if Task.isCancelled {
                microphone.close()
                throw CancellationError()
            }
            (self.microphone, state) = (microphone, .recording)
            follow(microphone)
            self.writing = Task {
                try? await recordings.write(microphone.sound, to: recording)
                // The microphone is lost, or the iPhone is full. What is written stays, and the user sees that it stopped.
                if self.microphone === microphone { pause() }
            }
        }
        self.opening = opening
        do {
            try await opening.value
        } catch {
            guard !opening.isCancelled else { throw CancellationError() }  // another one may have begun
            desk.leave(.recording)
            if seconds > 0 {
                state = .paused
            } else {
                if let recording { recordings?.discard(recording) }
                reset()
            }
            throw error
        }
    }

    private func follow(_ microphone: Microphone) {
        following = Task {
            for await moment in microphone.moments {
                seconds += moment.seconds
                heights = heights.suffix(Self.shown - 1) + [moment.height]
            }
        }
    }

    private func close() {
        following?.cancel()
        microphone?.close()
        microphone = nil
        desk.leave(.recording)
    }

    private func reset() {
        (state, seconds, heights) = (.idle, 0, [])
        (recording, opening) = (nil, nil)
    }
}

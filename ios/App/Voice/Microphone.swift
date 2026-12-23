import AVFAudio
import SubaCore

/// The microphone, from `open` to `close`. The audio session is already open.
@MainActor
final class Microphone {
    struct Moment: Sendable {
        let seconds: Double
        /// How loud it was, between 0 and 1.
        let height: Double
    }

    /// Both end with `close`, or alone if the microphone is lost.
    let sound: AsyncStream<AVReadOnlyAudioPCMBuffer>
    let moments: AsyncStream<Moment>
    private let give: @Sendable (AVReadOnlyAudioPCMBuffer) -> Void
    private let end: () -> Void
    private var engine: AVAudioEngine?
    private var changes: Task<Void, Never>?
    private var isClosed = false

    init() {
        let (sound, sounds) = AsyncStream.makeStream(of: AVReadOnlyAudioPCMBuffer.self)
        let (moments, times) = AsyncStream.makeStream(of: Moment.self)
        (self.sound, self.moments) = (sound, moments)
        give = { buffer in
            sounds.yield(buffer)
            times.yield(Moment(seconds: Double(buffer.frameLength) / buffer.format.sampleRate, height: buffer.height))
        }
        end = {
            sounds.finish()
            times.finish()
        }
    }

    /// Throws a `CancellationError` when nobody wants it any more: opening can take a second.
    func open() async throws {
        let engine = try await Self.start(give)
        guard !isClosed, !Task.isCancelled else {
            engine.stop()
            throw CancellationError()
        }
        self.engine = engine
        // The headphones came or left: the engine has stopped, and its input has another format.
        changes = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .AVAudioEngineConfigurationChange).map({ _ in }) {
                guard let self, self.engine?.isRunning == false else { continue }
                do { try await open() } catch { close() }
                return
            }
        }
    }

    func close() {
        isClosed = true
        changes?.cancel()
        engine?.stop()
        engine = nil
        end()
    }

    @concurrent private static func start(_ give: @escaping @Sendable (AVReadOnlyAudioPCMBuffer) -> Void) async throws -> sending AVAudioEngine {
        let engine = AVAudioEngine(), input = engine.inputNode
        try input.installAudioTap(onBus: 0, bufferSize: 4_800, format: input.outputFormat(forBus: 0)) { buffer, _ in give(buffer) }
        try engine.start()
        return engine
    }
}

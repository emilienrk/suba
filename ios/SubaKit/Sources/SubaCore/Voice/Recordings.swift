import AVFAudio
import Foundation

/// A voice note, ready to leave: `file` is what its message announces.
public struct VoiceNote: Equatable, Sendable {
    public let conversation: String
    public let url: URL
    public var file: NewFile
    /// See `Recordings.Recording`.
    public var first: Conversation.Choice?

    /// Once it has left, or when the user does not want it.
    public func discard() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

/// The voice notes that have not left yet, each one in a folder of its own.
///
/// A recording is made of parts, one for each time that the microphone opened. They are raw AAC (ADTS), which can be read
/// wherever it stops, unlike an M4A whose index comes at the end: a call or the death of the app loses nothing. Put end to end,
/// they are the note.
public struct Recordings: Sendable {
    public struct Recording: Identifiable, Equatable, Sendable {
        /// Also that of the file.
        public let id: String
        public let conversation: String
        public let startedAt: Date
        /// Who it is for, when its conversation did not exist yet.
        public var first: Conversation.Choice?
    }

    /// What was said so far.
    public struct Progress: Equatable, Sendable {
        public var seconds = 0.0
        /// Ten for each second, between 0 and 1.
        public var heights: [Double] = []
    }

    /// Shorter than this, nobody had the time to speak.
    public static let shortest = 0.5
    static let mime = "audio/aac"
    private static let noteName = "note.aac", firstName = "first.json"

    private let folder: URL

    /// In a temporary folder for an incognito conversation.
    public init(folder: URL) throws {
        var folder = folder, values = URLResourceValues()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        self.folder = folder
    }

    public func begin(in conversation: String, first: Conversation.Choice? = nil) throws -> Recording {
        let recording = Recording(id: newID(), conversation: conversation, startedAt: .now, first: first)
        try FileManager.default.createDirectory(at: place(of: recording), withIntermediateDirectories: false)
        if let first { try JSONEncoder().encode(first).write(to: place(of: recording).appending(path: Self.firstName)) }
        return recording
    }

    /// Writes a new part, until `sound` ends. A tenth of a second at a time: `AVAudioRecorder` keeps three seconds in memory, which
    /// would die with the app.
    @available(macOS 27, *)
    @concurrent public func write(_ sound: AsyncStream<AVReadOnlyAudioPCMBuffer>, to recording: Recording) async throws {
        let part = try Part(nextPart(of: recording))
        for await buffer in sound { try part.write(buffer) }
        try part.finish()
    }

    func nextPart(of recording: Recording) throws -> URL {
        place(of: recording).appending(path: "\(try parts(of: recording).count + 1).aac")
    }

    /// The first ones first. After a crash, they are still here.
    public func waiting() -> [Recording] {
        let places = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return places.compactMap { place in
            // An id has no dot.
            let names = place.lastPathComponent.split(separator: ".")
            guard names.count == 2 else { return nil }
            let date = try? place.resourceValues(forKeys: [.creationDateKey]).creationDate
            let first = try? JSONDecoder().decode(Conversation.Choice.self, from: Data(contentsOf: place.appending(path: Self.firstName)))
            return Recording(id: String(names[1]), conversation: String(names[0]), startedAt: date ?? .now, first: first)
        }
        .sorted { $0.startedAt < $1.startedAt }
    }

    /// The user sent it: `note` was asked for. Otherwise it was cut in the middle, and only the user can say that it leaves.
    public func isOver(_ recording: Recording) -> Bool {
        FileManager.default.fileExists(atPath: place(of: recording).appending(path: Self.noteName).path(percentEncoded: false))
    }

    /// Null when nothing was said: it is then forgotten. A part that cannot be read is kept, and counts for nothing.
    @concurrent public func progress(of recording: Recording) async -> Progress? {
        var progress = Progress(), isReadable = true
        for part in (try? parts(of: recording)) ?? [] where (try? part.resourceValues(forKeys: [.fileSizeKey]).fileSize) != 0 {
            guard let sound = try? Sound(part) else { isReadable = false; continue }
            progress.seconds += sound.seconds
            progress.heights += sound.heights
        }
        guard isReadable, progress.seconds < Self.shortest else { return progress }
        discard(recording)
        return nil
    }

    /// Null when nothing was said: it is then forgotten. Otherwise it stays here until `discard`, even if this throws.
    @concurrent public func note(of recording: Recording) async throws -> VoiceNote? {
        let url = place(of: recording).appending(path: Self.noteName), files = FileManager.default
        if !files.fileExists(atPath: url.path(percentEncoded: false)) { try join(parts(of: recording), into: url) }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        // Nothing but a file that is really empty is erased without a look inside.
        guard size > 0, case let sound = try Sound(url), sound.seconds >= Self.shortest else {
            discard(recording)
            return nil
        }
        let name = "Vocal \(recording.startedAt.formatted(Self.day)).aac"
        return VoiceNote(conversation: recording.conversation, url: url, file: NewFile(
            id: recording.id, name: name, size: size, kind: .voice, mime: Self.mime,
            info: File.Info(seconds: (sound.seconds * 10).rounded() / 10, waveform: Waveform.compact(sound.heights))), first: recording.first)
    }

    public func discard(_ recording: Recording) {
        try? FileManager.default.removeItem(at: place(of: recording))
    }

    private static let day = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))h\(minute: .twoDigits)",
        timeZone: .current, calendar: .current)

    private func place(of recording: Recording) -> URL {
        folder.appending(path: "\(recording.conversation).\(recording.id)", directoryHint: .isDirectory)
    }

    private func parts(of recording: Recording) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: place(of: recording), includingPropertiesForKeys: nil)
            .compactMap { url in Int(url.deletingPathExtension().lastPathComponent).map { ($0, url) } }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    /// The note appears whole or not at all, and the parts only leave after that.
    private func join(_ parts: [URL], into url: URL) throws {
        let files = FileManager.default, draft = url.appendingPathExtension("draft")
        try Data().write(to: draft)
        let output = try FileHandle(forWritingTo: draft)
        for part in parts {
            let input = try FileHandle(forReadingFrom: part)
            while let data = try input.read(upToCount: 1 << 20), !data.isEmpty { try output.write(contentsOf: data) }
            try input.close()
        }
        try output.close()
        try files.moveItem(at: draft, to: url)
        for part in parts { try? files.removeItem(at: part) }
    }
}

/// A part that is being written, whatever the format of the microphone: that of the headphones is not that of the iPhone.
@available(macOS 27, *)
private final class Part {
    /// Twenty minutes in 5 MB. Every engine reads it, and Whisper listens at 16 kHz.
    private static let settings: [String: any Sendable] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
    ]

    private let file: AVAudioFile
    private var converter: AVAudioConverter?

    init(_ url: URL) throws {
        file = try AVAudioFile(forWriting: url, settings: Self.settings)
    }

    func write(_ buffer: AVReadOnlyAudioPCMBuffer) throws {
        if converter?.inputFormat != buffer.format {
            try finish()
            converter = AVAudioConverter(from: buffer.format, to: file.processingFormat)
        }
        try convert(AVAudioPCMBuffer(copying: buffer))
    }

    /// What the converter still holds.
    func finish() throws {
        try convert(nil)
        converter = nil
    }

    private func convert(_ buffer: AVAudioPCMBuffer?) throws {
        guard let converter else { return }
        let frames = Double(buffer?.frameLength ?? 0) * file.processingFormat.sampleRate / converter.inputFormat.sampleRate
        guard let output = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames) + 1_024) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var next = buffer, error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            defer { next = nil }
            status.pointee = next != nil ? .haveData : buffer == nil ? .endOfStream : .noDataNow
            return next
        }
        if let error { throw error }
        if output.frameLength > 0 { try file.write(from: output) }
    }
}

/// How long a sound is, and its shape.
struct Sound {
    var seconds: Double
    /// Ten for each second.
    var heights: [Double]

    init(_ url: URL) throws {
        let file = try AVAudioFile(forReading: url), rate = file.processingFormat.sampleRate
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate / 10)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var frames = 0
        heights = []
        while file.framePosition < file.length, (try? file.read(into: buffer)) != nil, buffer.frameLength > 0 {
            frames += Int(buffer.frameLength)
            heights.append(Waveform.height(decibels: buffer.decibels))
        }
        seconds = Double(frames) / rate
    }
}

extension AVAudioPCMBuffer {
    /// How loud the first channel is.
    fileprivate var decibels: Float {
        guard frameLength > 0, let samples = floatChannelData?[0] else { return -160 }
        let sum = UnsafeBufferPointer(start: samples, count: Int(frameLength)).reduce(Float(0)) { $0 + $1 * $1 }
        return 10 * log10(max(sum / Float(frameLength), 1e-16))
    }
}

import AVFAudio
import NaturalLanguage
import NowPlaying
import Observation
import SubaCore
import UIKit

/// Reads aloud, one thing at a time: a voice note, or an answer. It goes on when the iPhone is locked, which then shows it.
@MainActor @Observable
final class VoicePlayer {
    struct Item: Identifiable, Equatable {
        /// Of the message or of the file.
        let id: String
        /// For the locked screen: nothing of a locked or an incognito conversation.
        let title: String
        var subtitle: String?
    }

    enum Source {
        /// A voice note, downloaded first if it is not here.
        case file(() async throws -> URL)
        /// An answer, read by the server. The file is the player's from then on.
        case download(() async throws -> URL)
        /// An answer in Markdown, read by the iPhone: the server would send an incognito one to Microsoft.
        case text(String)
    }

    enum State { case loading, playing, paused }

    /// Null when nothing is read.
    private(set) var item: Item?
    private(set) var state = State.paused
    /// From 0 to 1.
    private(set) var progress = 0.0
    /// Null for a text: nobody knows before it is read.
    private(set) var duration: Double?
    /// 1 is the normal speed.
    var speed = 1.0 { didSet { if speed != oldValue { changeSpeed() } } }

    static let speeds = [1, 1.25, 1.5, 1.75, 2, 0.75]

    // For the locked screen, which follows them: `progress` moves all the time, and iOS counts by itself.
    private var snapshot: MediaPlaybackSnapshot?

    @ObservationIgnored private let desk: AudioDesk
    @ObservationIgnored private var reading: (any Reading)?
    @ObservationIgnored private var session: MediaSession<VoicePlayer>?
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var resumesLater = false
    /// The last answer that was downloaded. To listen again does not send its text to Microsoft again.
    @ObservationIgnored private var kept: (id: String, file: URL)?

    init(desk: AudioDesk) {
        self.desk = desk
    }

    // MARK: What the user does

    /// Reads it, or pauses it, or goes on. It throws when it cannot be loaded, or when the microphone is in use.
    func toggle(_ item: Item, _ source: Source) async throws {
        guard item.id == self.item?.id else { return try await play(item, source) }
        switch state {
        case .loading: stop()
        case .playing: pause()
        case .paused: await resume()
        }
    }

    func play(_ item: Item, _ source: Source) async throws {
        stop()
        (self.item, state) = (item, .loading)
        // Locking the iPhone while the server writes the sound would suspend the app. The session is opened now for the same
        // reason: iOS refuses that in the background.
        let background = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(background) }
        do {
            try await open()
            let reading = try await load(source, for: item)
            guard self.item == item else { return }  // something else since
            reading.speed = speed
            reading.onEnd = { [weak self] in self?.stop() }
            (self.reading, duration) = (reading, reading.duration)
            let session = MediaSession(self)
            self.session = session
            Task { try? await session.requestToBecomeApplicationPrimary() }
            try start()
        } catch {
            guard self.item == item else { return }
            stop()
            throw error
        }
    }

    func pause() {
        guard state == .playing else { return }
        reading?.pause()
        (state, resumesLater) = (.paused, false)
        follow()
    }

    func resume() async {
        guard state == .paused, let item else { return }
        do {
            try await open()
            guard self.item == item, state == .paused else { return }
            try start()
        } catch {}  // it stays paused
    }

    func stop() {
        following?.cancel()
        reading?.pause()
        (item, reading, session, snapshot) = (nil, nil, nil, nil)
        (state, progress, duration, resumesLater) = (.paused, 0, nil, false)
        desk.leave(.playback)
    }

    /// From 0 to 1.
    func seek(to progress: Double) {
        guard let reading else { return }
        reading.progress = min(max(progress, 0), 1)
        follow()
    }

    /// Erases the sound of the last answer: its conversation is deleted, or the device is not paired any more.
    func forget() {
        stop()
        if let kept { try? FileManager.default.removeItem(at: kept.file) }
        kept = nil
    }

    /// The same, if it is one of these messages.
    func forget(_ messages: Set<String>) {
        if [item?.id, kept?.id].contains(where: { $0.map(messages.contains) == true }) { forget() }
    }

    // MARK: The sound

    private func open() async throws {
        try await desk.take(.playback, hear)
    }

    private func hear(_ event: AudioDesk.Event) {
        switch event {
        case .taken:
            switch state {
            case .loading: stop()  // or it would speak over the microphone
            case .playing:
                pause()
                resumesLater = true
            case .paused: break
            }
        case .returned:
            if resumesLater { Task { await resume() } }
        case .headphonesLeft: pause()
        }
    }

    private func load(_ source: Source, for item: Item) async throws -> any Reading {
        switch source {
        case .file(let find): return try FileReading(await find())
        case .text(let markdown):
            guard let reading = TextReading(SpokenText.passages(markdown)) else { throw VoiceError.failed }
            return reading
        case .download(let download):
            if let kept, kept.id == item.id, let reading = try? FileReading(kept.file) { return reading }
            let file = try await download()
            if let kept { try? FileManager.default.removeItem(at: kept.file) }
            kept = (item.id, file)
            return try FileReading(file)
        }
    }

    private func start() throws {
        guard let reading, reading.play() else { throw VoiceError.failed }
        (state, resumesLater) = (.playing, false)
        follow()
    }

    private func changeSpeed() {
        reading?.speed = speed
        follow()
    }

    /// Tells the locked screen, then the views as it goes.
    private func follow() {
        guard let reading else { return }
        progress = reading.progress
        let isPlaying = state == .playing
        snapshot = MediaPlaybackSnapshot(
            state: isPlaying ? .playing(rate: Float(speed)) : .paused, elapsedTime: duration.map { $0 * reading.progress }, timestamp: .now)
        following?.cancel()
        guard isPlaying else { return }
        following = Task {
            while (try? await Task.sleep(for: .milliseconds(50))) != nil { progress = reading.progress }
        }
    }

    private func skip(_ seconds: Double) {
        guard let duration else { return }
        seek(to: progress + seconds / duration)
    }
}

extension VoicePlayer: MediaSessionRepresentable {
    nonisolated var id: String { "suba" }

    var content: (any MediaContentRepresentable)? {
        guard let item else { return nil }
        var content = GenericContent(
            id: item.id, title: item.title, subtitle: item.subtitle, type: .audio, duration: duration.map { .finite($0) }, artwork: nil)
        content.isExcludedFromSuggestions = true
        return content
    }

    var playbackSnapshot: MediaPlaybackSnapshot? { snapshot }

    var commands: [MediaCommand] {
        let always: [MediaCommand] = [
            .play { [weak self] in await self?.resume() },
            .pause { [weak self] in self?.pause() },
            .togglePlayPause { [weak self] in await self?.togglePause() },
            .stop { [weak self] in self?.stop() },
        ]
        guard let duration else { return always }
        return always + [
            .skipForward(preferredIntervals: [15]) { [weak self] in self?.skip($0) },
            .skipBackward(preferredIntervals: [15]) { [weak self] in self?.skip(-$0) },
            .seekToPosition { [weak self] in self?.seek(to: $0 / duration) },
            .changePlaybackRate(supported: Self.speeds.sorted().map(Float.init)) { [weak self] in self?.setSpeed($0) },
        ]
    }

    private func togglePause() async {
        if state == .playing { pause() } else { await resume() }
    }

    private func setSpeed(_ speed: Float) {
        self.speed = Double(speed)
    }
}

/// A sound that is being read.
@MainActor
private protocol Reading: AnyObject {
    /// From 0 to 1.
    var progress: Double { get set }
    var duration: Double? { get }
    var speed: Double { get set }
    var onEnd: () -> Void { get set }
    func play() -> Bool
    func pause()
}

private final class FileReading: NSObject, Reading, AVAudioPlayerDelegate {
    private let player: AVAudioPlayer
    var onEnd: () -> Void = {}

    init(_ url: URL) throws {
        player = try AVAudioPlayer(contentsOf: url)
        super.init()
        player.delegate = self
        player.enableRate = true
        player.prepareToPlay()  // before that, the duration of a raw AAC file is only a guess
    }

    var progress: Double {
        get { player.duration > 0 ? player.currentTime / player.duration : 0 }
        set { player.currentTime = newValue * player.duration }
    }

    var duration: Double? { player.duration }

    var speed: Double {
        get { Double(player.rate) }
        set { player.rate = Float(newValue) }
    }

    func play() -> Bool { player.play() }

    func pause() { player.pause() }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { await self.end() }
    }

    private func end() { onEnd() }
}

/// The voice of the iPhone. A pause, a change of speed and an interruption are the same thing: it stops, then starts again at the
/// last word, which does not depend on what iOS kept of its state.
private final class TextReading: NSObject, Reading, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private let passages: [String]
    private let voice: AVSpeechSynthesisVoice?
    private let total: Int
    /// Where it is: a passage, and a place in it, in UTF-16.
    private var place = (passage: 0, offset: 0)
    private var utterance: (id: ObjectIdentifier, start: Int)?
    var onEnd: () -> Void = {}
    var speed = 1.0 {
        didSet {
            guard utterance != nil, speed != oldValue else { return }
            pause()
            _ = play()
        }
    }

    /// Null when there is nothing to say.
    init?(_ passages: [String]) {
        guard !passages.isEmpty else { return nil }
        self.passages = passages
        total = passages.reduce(0) { $0 + $1.utf16.count }
        voice = Self.voice(for: passages.joined(separator: "\n"))
        super.init()
        synthesizer.delegate = self
    }

    let duration: Double? = nil

    var progress: Double {
        get { Double(passages[..<place.passage].reduce(place.offset) { $0 + $1.utf16.count }) / Double(total) }
        set {
            let isPlaying = utterance != nil
            pause()
            var left = Int(newValue * Double(total)), passage = 0
            while passage < passages.count - 1, left >= passages[passage].utf16.count {
                left -= passages[passage].utf16.count
                passage += 1
            }
            place = (passage, 0)
            if isPlaying { _ = play() }
        }
    }

    func play() -> Bool {
        guard place.passage < passages.count else { return false }
        let passage = passages[place.passage] as NSString
        let utterance = AVSpeechUtterance(string: passage.substring(from: min(place.offset, passage.length)))
        utterance.voice = voice
        // Measured with a French voice: 0.6 is 1.6 times as fast as 0.5, which is the normal speed.
        let normal = Double(AVSpeechUtteranceDefaultSpeechRate)
        utterance.rate = Float(speed > 1 ? normal + (speed - 1) * 0.17 : normal * speed)
        utterance.postUtteranceDelay = 0.15
        self.utterance = (ObjectIdentifier(utterance), place.offset)
        synthesizer.speak(utterance)
        return true
    }

    func pause() {
        utterance = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance
    ) {
        let id = ObjectIdentifier(utterance)
        Task { await self.reach(range.location, of: id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { await self.finish(id) }
    }

    private func reach(_ location: Int, of id: ObjectIdentifier) {
        guard let utterance, utterance.id == id else { return }
        place.offset = utterance.start + location
    }

    private func finish(_ id: ObjectIdentifier) {
        guard utterance?.id == id else { return }
        place = (place.passage + 1, 0)
        if !play() {
            utterance = nil
            onEnd()
        }
    }

    /// In the language of the text. The best one that is installed, or else the one that the user chose in iOS.
    private static func voice(for text: String) -> AVSpeechSynthesisVoice? {
        let mine = Locale.current.language.languageCode?.identifier
        let language = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue ?? mine ?? "fr"
        let usual = AVSpeechSynthesisVoice(language: language == mine ? Locale.current.identifier(.bcp47) : language)
        let best = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(language) && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .max { $0.quality.rawValue < $1.quality.rawValue }
        guard let usual, let best else { return usual ?? best }
        return best.quality.rawValue > usual.quality.rawValue ? best : usual
    }
}

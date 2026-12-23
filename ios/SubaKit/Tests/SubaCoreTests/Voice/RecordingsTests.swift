import AVFAudio
import Foundation
import Testing
@testable import SubaCore

@Suite struct WaveformTests {
    @Test func bars() {
        #expect(Waveform.bars([0, 1, 0.5, 0.5], count: 2) == [0.5, 0.5])
        #expect(Waveform.bars([0.2, 0.8], count: 4) == [0.2, 0.2, 0.8, 0.8])
        #expect(Waveform.bars([], count: 3) == [0, 0, 0] && Waveform.bars([1], count: 0).isEmpty)
        #expect(Waveform.bars(Array(repeating: 0.3, count: 997), count: 48).allSatisfy { abs($0 - 0.3) < 0.001 })
    }

    @Test func heights() {
        #expect(Waveform.height(decibels: 0) == 1 && Waveform.height(decibels: -50) == 0 && Waveform.height(decibels: -160) == 0)
        #expect(Waveform.height(decibels: -25) == 0.5 && Waveform.height(decibels: 6) == 1)
    }

    @Test func whatGoesWithAFile() {
        let far = Waveform.compact((0..<600).map { $0 < 300 ? 0.1 : 0.3 })
        #expect(far.count == Waveform.stored && far.first == 0.33 && far.last == 1)
        #expect(Waveform.compact(Array(repeating: 0.05, count: 90)).allSatisfy { $0 == 0 })
        #expect(Waveform.compact([0.5]) == [1] && Waveform.compact([]).isEmpty)
    }
}

@Suite struct RecordingsTests {
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)

    /// What a microphone writes: half silent, half loud.
    private func record(_ seconds: Double, to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1,
        ])
        let frames = Int(seconds * 24_000)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)))
        let samples = try #require(buffer.floatChannelData)[0]
        for frame in 0..<frames { samples[frame] = frame < frames / 2 ? 0 : sin(Float(frame) * 0.1) * 0.5 }
        buffer.frameLength = AVAudioFrameCount(frames)
        try file.write(from: buffer)
    }

    private func with(_ test: (Recordings) async throws -> Void) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try await test(Recordings(folder: folder))
    }

    @Test func aNote() async throws {
        try await with { recordings in
            let recording = try recordings.begin(in: "chat")
            try record(4, to: recordings.nextPart(of: recording))
            let note = try #require(await recordings.note(of: recording)), info = note.file.info
            #expect(note.file.id == recording.id && note.file.kind == .voice && note.file.mime == "audio/aac")
            #expect(note.file.name.wholeMatch(of: /Vocal \d{4}-\d\d-\d\d \d\dh\d\d\.aac/) != nil)
            #expect(note.file.size == (try Data(contentsOf: note.url).count) && note.file.size > 1_000)
            #expect(abs(try #require(info.seconds) - 4) < 0.2)
            let waveform = try #require(info.waveform)
            #expect(waveform.count > 30 && waveform[3] < 0.1 && waveform[waveform.count - 5] > 0.9)
            // Until it has left.
            #expect(recordings.waiting().map(\.id) == [recording.id])
            recordings.discard(recording)
            #expect(recordings.waiting().isEmpty)
        }
    }

    /// A call in the middle, then the death of the app while it was writing.
    @Test func aRecordingCutShort() async throws {
        try await with { recordings in
            let recording = try recordings.begin(in: "chat")
            try record(3, to: recordings.nextPart(of: recording))
            let second = try recordings.nextPart(of: recording)
            #expect(second.lastPathComponent == "2.aac")
            try record(3, to: second)
            let whole = try Data(contentsOf: second)
            try whole.prefix(whole.count * 2 / 3 + 1).write(to: second)

            let again = try Recordings(folder: folder), found = try #require(again.waiting().first)
            #expect(found.id == recording.id && found.conversation == "chat")
            let note = try #require(await again.note(of: found))
            #expect(3.5...5.9 ~= (try #require(note.file.info.seconds)))
            #expect(try await again.note(of: found) == note)  // asked again after another crash
        }
    }

    /// Left in the middle: it waits, and goes on from where it was. Only what the user sent leaves by itself.
    @Test func aRecordingLeftInTheMiddle() async throws {
        try await with { recordings in
            let first = Conversation.Choice(agent: "coder", backend: "codex")
            let recording = try recordings.begin(in: "chat", first: first)
            try record(2, to: recordings.nextPart(of: recording))
            try Data().write(to: recordings.nextPart(of: recording))  // the app died as the microphone opened

            let again = try Recordings(folder: folder), found = try #require(again.waiting().first)
            #expect(found.first == first && !again.isOver(found))
            let progress = try #require(await again.progress(of: found))
            #expect(abs(progress.seconds - 2) < 0.2 && progress.heights.count >= 19)
            #expect(!again.isOver(found), "to look at it is not to send it")

            try record(2, to: again.nextPart(of: found))
            let note = try #require(await again.note(of: found))
            #expect(abs(try #require(note.file.info.seconds) - 4) < 0.3)
            #expect(note.first == first && again.isOver(found))
        }
    }

    @Test(arguments: [0.0, 0.2])
    func nothingWasSaidBeforeLeaving(seconds: Double) async throws {
        try await with { recordings in
            let recording = try recordings.begin(in: "chat")
            if seconds > 0 { try record(seconds, to: recordings.nextPart(of: recording)) }
            #expect(await recordings.progress(of: recording) == nil && recordings.waiting().isEmpty)
        }
    }

    /// The microphone of the headphones takes over from that of the iPhone, and the app dies: nothing was left in memory.
    @available(macOS 27, *)
    @Test func whatTheMicrophoneGives() async throws {
        try await with { recordings in
            let recording = try recordings.begin(in: "chat"), (sound, continuation) = AsyncStream.makeStream(of: AVReadOnlyAudioPCMBuffer.self)
            let writing = Task { try await recordings.write(sound, to: recording) }
            for (rate, count) in [(48_000.0, 20), (16_000, 20)] {
                let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 10)))
                buffer.frameLength = buffer.frameCapacity
                let samples = try #require(buffer.floatChannelData)[0]
                for frame in 0..<Int(buffer.frameLength) { samples[frame] = sin(Float(frame) / Float(rate) * 2_800) * 0.5 }
                for _ in 0..<count { continuation.yield(AVReadOnlyAudioPCMBuffer(copying: buffer)) }
            }
            try await Task.sleep(for: .milliseconds(300))
            let killed = folder.appending(path: "chat.killed")
            try FileManager.default.copyItem(at: folder.appending(path: "chat.\(recording.id)"), to: killed)
            continuation.finish()
            try await writing.value

            for left in recordings.waiting() {
                let info = try #require(await recordings.note(of: left)).file.info
                #expect(abs(try #require(info.seconds) - 4) < 0.2, "\(left.id)")
                #expect(try #require(info.waveform).dropFirst(2).dropLast(2).allSatisfy { $0 > 0.9 })
            }
        }
    }

    @Test func partsGoInOrderPastNine() async throws {
        try await with { recordings in
            let recording = try recordings.begin(in: "chat")
            for part in 1...11 { try record(part == 11 ? 2 : 0.2, to: recordings.nextPart(of: recording)) }
            let waveform = try #require(await recordings.note(of: recording)?.file.info.waveform)
            #expect(waveform.suffix(4).allSatisfy { $0 > 0.9 })
        }
    }

    @Test(arguments: [0.0, 0.2])
    func nothingWasSaid(seconds: Double) async throws {
        try await with { recordings in
            let recording = try recordings.begin(in: "chat")
            if seconds > 0 { try record(seconds, to: recordings.nextPart(of: recording)) }
            #expect(try await recordings.note(of: recording) == nil && recordings.waiting().isEmpty)
        }
    }

    @Test func whatCannotBeReadIsNotErased() async throws {
        try await with { recordings in
            let recording = try recordings.begin(in: "chat")
            try Data(repeating: 7, count: 5_000).write(to: recordings.nextPart(of: recording))
            await #expect(throws: (any Error).self) { try await recordings.note(of: recording) }
            #expect(recordings.waiting().count == 1)
            let another = try recordings.begin(in: "chat")
            try Data(repeating: 7, count: 5_000).write(to: recordings.nextPart(of: another))
            #expect(await recordings.progress(of: another) != nil && recordings.waiting().count == 2)
        }
    }

    @Test func theMicrophoneIsNeverTaken() {
        #expect(AudioUse.playback.gives(wayTo: .recording) && AudioUse.playback.gives(wayTo: .playback))
        #expect(!AudioUse.recording.gives(wayTo: .playback) && !AudioUse.dictation.gives(wayTo: .recording))
    }
}

@Suite struct DictatedTextTests {
    private func text(_ words: [(String, Bool)]) -> DictatedText {
        var text = DictatedText()
        for (words, isFinal) in words { text.receive(words, isFinal: isFinal) }
        return text
    }

    @Test func theLastWordsChange() {
        #expect(text([("Regarde", false), ("Regarde pour", false), ("Regarde pourquoi.", true), (" Prox", false)]).text ==
            "Regarde pourquoi. Prox")
    }

    @Test func afterWhatIsInTheField() {
        let heard = text([(" un mot", true)])
        #expect(heard.added(to: "") == "un mot" && heard.added(to: "Déjà") == "Déjà un mot")
        #expect(heard.added(to: "Déjà\n") == "Déjà\nun mot" && DictatedText().added(to: "Déjà ") == "Déjà ")
    }

    @Test func words() {
        let words = Vocabulary.words(["Proxmox", " proxmox", "", "Séance"] + (0..<200).map { "mot\($0)" })
        #expect(words.prefix(2) == ["Proxmox", "Séance"] && words.count == 100)
        #expect(Vocabulary.words([]).contains("Codex"))
    }
}

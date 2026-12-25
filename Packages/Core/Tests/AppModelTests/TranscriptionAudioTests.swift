import AdSkip
import Foundation
import Synchronization
import Testing

@testable import AppModel

/// `EpisodeTranscribing.transcript(of:windows:)`: a requirement, so dynamic dispatch reaches a
/// conformer's own implementation, with a file-only default for conformers that read files only.
@Suite struct TranscriptionAudioTests {

  /// Reads files only: takes the default.
  final class FileOnlyTranscriber: EpisodeTranscribing {
    let files = Mutex<[URL]>([])

    func transcript(ofFileAt url: URL, windows: [TimeSpan]) async throws -> Transcript {
      files.withLock { $0.append(url) }
      return Transcript(words: [], duration: 1)
    }
  }

  /// Implements the requirement itself, recording what it was asked to read.
  final class StreamingTranscriber: EpisodeTranscribing {
    let audio = Mutex<[TranscriptionAudio]>([])

    func transcript(ofFileAt url: URL, windows: [TimeSpan]) async throws -> Transcript {
      Issue.record("the file method ran instead of the requirement")
      return Transcript(words: [], duration: 1)
    }

    func transcript(of audio: TranscriptionAudio, windows: [TimeSpan]) async throws -> Transcript {
      self.audio.withLock { $0.append(audio) }
      return Transcript(words: [TranscriptWord(text: "word", start: 1, end: 2)], duration: 10)
    }
  }

  private let window = [TimeSpan(start: 0, end: 5)]
  private let file = URL(fileURLWithPath: "/book/0.m4b")
  private let stream = TranscriptionAudio.stream(
    URL(string: "https://abs.example/api/items/li/file/7")!, mimeType: "audio/mp4", duration: 600)

  @Test func aCallThroughTheExistentialReachesTheConformersImplementation() async throws {
    let base = StreamingTranscriber()
    let transcriber: any EpisodeTranscribing = base
    let transcript = try await transcriber.transcript(of: stream, windows: window)
    #expect(transcript.words.map(\.text) == ["word"])
    #expect(base.audio.withLock { $0 } == [stream])
  }

  @Test func theDefaultReadsAFileThroughTheFileMethod() async throws {
    let base = FileOnlyTranscriber()
    let transcriber: any EpisodeTranscribing = base
    _ = try await transcriber.transcript(of: .file(file), windows: window)
    #expect(base.files.withLock { $0 } == [file])
  }

  @Test func theDefaultRefusesAStream() async {
    let transcriber: any EpisodeTranscribing = FileOnlyTranscriber()
    await #expect(throws: TranscriptionAudioUnreachable.self) {
      _ = try await transcriber.transcript(of: stream, windows: window)
    }
  }

  @Test func theGateForwardsAStreamToItsBase() async throws {
    let base = StreamingTranscriber()
    let gated = TranscriberGate().gating(base)
    _ = try await gated.transcript(of: stream, windows: window)
    #expect(base.audio.withLock { $0 } == [stream])
  }

  @Test func lookBackTranscribesASegmentFromItsAudio() async throws {
    let base = StreamingTranscriber()
    let transcription = LookBackTranscription(transcriber: base, isTooHot: { false })
    let words = try await transcription.transcribe(
      LookBackSegment(audio: stream, localWindow: TimeSpan(start: 0, end: 5), startOffset: 100))
    #expect(base.audio.withLock { $0 } == [stream])
    #expect(words.map(\.start) == [101])
  }
}

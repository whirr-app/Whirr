import AVFoundation
import Foundation
import Synchronization

nonisolated extension AudioFileReadLoop {
  struct UnreliableSeek: Error {}
  private static let readerCount = 4
  private static let preroll = 8192
  private static let overlap = 1024

  /// Restart the whole analysis on an unreliable seek. Detectors, converters and the
  /// print may already hold a prefix, so they belong inside the retried closure.
  static func analyse<Result>(
    _ url: URL, chunk: Int = 8 * Int(framesPerRead),
    _ body: (AVAudioFile, Int?) throws -> Result
  ) throws -> Result {
    try Task.checkCancellation()
    let file = try AVAudioFile(forReading: url)
    guard file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEGLayer3,
      file.processingFormat.channelCount <= 2, file.length >= chunk * readerCount
    else { return try body(file, nil) }
    do {
      return try body(file, chunk)
    } catch is UnreliableSeek {
      try Task.checkCancellation()
      return try body(AVAudioFile(forReading: url), nil)
    }
  }

  /// Each reader owns its file and one reusable block. The batch completes before
  /// the caller consumes its blocks in order, including across filter and FFT windows.
  private final class Reader: Sendable {
    struct State {
      let file: AVAudioFile
      let buffer: AVAudioPCMBuffer
      var valid = false
    }

    let state: Mutex<State>

    init(url: URL, chunk: Int) throws {
      guard let file = try? AVAudioFile(forReading: url),
        let buffer = AVAudioPCMBuffer(
          pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(chunk + preroll))
      else { throw UnreliableSeek() }
      state = Mutex(State(file: file, buffer: buffer))
    }

    func read(start: Int, count: Int) {
      state.withLock { state in
        state.valid = false
        let skip = start == 0 ? 0 : preroll
        if start > 0 { state.file.framePosition = Int64(start - skip) }
        do {
          // Ask for a full block even on the tail. A short length estimate must
          // not silently discard the last packets of the sequential read.
          let capacity = state.buffer.frameCapacity - AVAudioFrameCount(preroll - skip)
          try state.file.read(into: state.buffer, frameCount: capacity)
          state.valid = state.buffer.frameLength == skip + count
        } catch {
          // A failed random read gets one sequential attempt through the original path.
        }
      }
    }
  }

  static func parallelBuffers(
    in file: AVAudioFile, chunk: Int,
    consumer: ([UnsafeBufferPointer<Float>], Int) throws -> Bool
  ) throws {
    precondition(chunk >= framesPerRead && chunk.isMultiple(of: Int(framesPerRead)))
    let length = Int(file.length)
    let readers = try (0..<readerCount).map { _ in try Reader(url: file.url, chunk: chunk) }
    var tail: [[Float]] = []
    for base in stride(from: 0, to: length, by: chunk * readerCount) {
      try Task.checkCancellation()
      let width = min(readerCount, (length - base + chunk - 1) / chunk)
      DispatchQueue.concurrentPerform(iterations: width) { i in
        let start = base + i * chunk
        readers[i].read(start: start, count: min(chunk, length - start))
      }
      for reader in readers.prefix(width) {
        let more = try reader.state.withLock { state in
          guard state.valid, state.buffer.format == file.processingFormat else { throw UnreliableSeek() }
          return try deliver(state.buffer, tail: &tail, consumer: consumer)
        }
        if !more { return }
      }
    }
  }

  /// Discard decoder warmup, checking the end of it against the previous block on
  /// every channel. Preserve the sequential buffer sizes expected by the mono mixers.
  private static func deliver(
    _ buffer: AVAudioPCMBuffer, tail: inout [[Float]],
    consumer: ([UnsafeBufferPointer<Float>], Int) throws -> Bool
  ) throws -> Bool {
    guard let data = buffer.floatChannelData else { throw UnreliableSeek() }
    let channels = 0..<Int(buffer.format.channelCount)
    let skip = tail.isEmpty ? 0 : preroll
    let end = Int(buffer.frameLength)
    for i in tail.indices {
      let prefix = UnsafeBufferPointer(start: data[i] + skip - overlap, count: overlap)
      guard prefix.elementsEqual(tail[i]) else { throw UnreliableSeek() }
    }
    for offset in stride(from: skip, to: end, by: Int(framesPerRead)) {
      try Task.checkCancellation()
      let count = min(Int(framesPerRead), end - offset)
      let slices = channels.map { UnsafeBufferPointer(start: data[$0] + offset, count: count) }
      if try !consumer(slices, count) { return false }
    }
    if end - skip >= overlap {
      tail = channels.map { Array(UnsafeBufferPointer(start: data[$0] + end - overlap, count: overlap)) }
    }
    return true
  }
}

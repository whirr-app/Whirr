#if targetEnvironment(simulator)
  import Foundation
  import TestSupport
  import Testing

  @testable import Whirr

  nonisolated final class SegmentDelegate: NSObject, URLSessionDownloadDelegate {
    static let size = 64 * 1_048_576 + 37
    private let directory: URL
    private let slots: Int
    private let completed = Locked(0)
    private let failures = Locked<[String]>([])

    init(directory: URL, slots: Int) {
      self.directory = directory
      self.slots = slots
    }

    private var count: Int { max(1, slots) }

    private func bounds(_ i: Int) -> Range<Int> {
      (i * Self.size / count)..<((i + 1) * Self.size / count)
    }

    private func part(_ i: Int) -> URL { directory.appendingPathComponent(String(i)) }

    func transfer(_ request: URLRequest) async throws {
      let config = RealBackgroundDownloadSessionFactory.makeConfiguration(identifier: "whirr.parts.\(UUID())")
      config.httpMaximumConnectionsPerHost = count
      config.urlCache = nil
      config.requestCachePolicy = .reloadIgnoringLocalCacheData
      let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
      defer { session.invalidateAndCancel() }
      for i in 0..<count {
        var piece = request
        let range = bounds(i)
        if slots > 0 {
          piece.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
          piece.setValue("\"fixture-v1\"", forHTTPHeaderField: "If-Range")
        }
        let task = session.downloadTask(with: piece)
        task.taskDescription = String(i)
        task.countOfBytesClientExpectsToReceive = Int64(range.count)
        task.resume()
      }
      _ = await awaitCondition("segments finished", timeout: 60, until: { self.completed.value == self.count })
      try #require(completed.value == count)
      try #require(failures.value.isEmpty, "\(failures.value)")
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
      guard let i = Int(downloadTask.taskDescription ?? ""), (0..<count).contains(i),
        let response = downloadTask.response as? HTTPURLResponse
      else {
        failures.withValue { $0.append("missing response or part index") }
        return
      }
      let range = bounds(i)
      let expected = "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(Self.size)"
      guard response.statusCode == (slots == 0 ? 200 : 206),
        response.value(forHTTPHeaderField: "ETag") == "\"fixture-v1\"",
        slots == 0 || response.value(forHTTPHeaderField: "Content-Range") == expected,
        (try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize) == range.count,
        (try? FileManager.default.moveItem(at: location, to: part(i))) != nil
      else {
        failures.withValue { $0.append("invalid part \(i), HTTP \(response.statusCode)") }
        return
      }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      if let error { failures.withValue { $0.append("transfer error \((error as NSError).code)") } }
      completed.withValue { $0 += 1 }
    }

    func assemble() throws -> URL {
      if count == 1 { return part(0) }
      let output = directory.appendingPathComponent("complete")
      try Data().write(to: output)
      let writer = try FileHandle(forWritingTo: output)
      defer { try? writer.close() }
      for i in 0..<count {
        let reader = try FileHandle(forReadingFrom: part(i))
        defer { try? reader.close() }
        while let chunk = try reader.read(upToCount: 1_048_576) {
          try writer.write(contentsOf: chunk)
        }
      }
      return output
    }

    func verify(_ url: URL) throws {
      let data = try Data(contentsOf: url, options: .mappedIfSafe)
      try #require(data.count == Self.size)
      let block = 256 * 1024
      for offset in stride(from: 0, to: data.count, by: block) {
        let end = min(data.count, offset + block)
        let expected = Data(repeating: UInt8(truncatingIfNeeded: offset / block), count: end - offset)
        let matches = data.subdata(in: offset..<end) == expected
        try #require(matches, "Incorrect data at \(offset)")
      }
    }
  }
#endif

#if targetEnvironment(simulator)
  import Foundation
  import SyncEngine
  import TestSupport
  import Testing

  @testable import Whirr

  /// Only the benchmark runner supplies the loopback port. Never bind to a physical device.
  @Suite struct DownloadLoopbackTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WHIRR_DL_PORT"] != nil))
    func measure() async throws {
      let env = ProcessInfo.processInfo.environment
      let port = try #require(UInt16(env["WHIRR_DL_PORT"] ?? ""))
      let base = try #require(URL(string: "http://127.0.0.1:\(port)"))
      let repeats = try #require(Int(env["WHIRR_DL_TRIALS"] ?? "5"))
      let output = URL.documentsDirectory.appendingPathComponent("loopback.jsonl")
      try Data().write(to: output)
      let file = try FileHandle(forWritingTo: output)
      defer { try? file.close() }
      if env["WHIRR_DL_SEGMENTS"] == "1" {
        try await segments(base: base, repeats: repeats, file: file)
        return
      }
      #if DEBUG
        if env["WHIRR_DL_MATRIX"] == "1" {
          try await matrix(base: base, repeats: repeats, file: file)
          return
        }
      #endif
      for trial in 0...repeats {
        for rss in [trial.isMultiple(of: 2), !trial.isMultiple(of: 2)] {
          for (count, size) in [(1, 64), (8, 8)] {
            let fixture = DownloadLoopbackFixture(base: base, rss: rss, bytes: Int64(size * 1_048_576), count: count)
            let modes = count == 1 ? ["foreground", "background", "whirr"] : ["whirr"]
            for index in modes.indices {
              let mode = modes[(index + trial) % modes.count]
              let result = try await run(fixture, mode: mode, trial: trial)
              try file.write(contentsOf: JSONSerialization.data(withJSONObject: result))
              try file.write(contentsOf: Data([10]))
            }
          }
        }
      }
    }

    private func segments(base: URL, repeats: Int, file: FileHandle) async throws {
      let limits = [0, 1, 2, 4, 8]  // Zero denotes an ordinary GET.
      for trial in 0...repeats {
        for step in limits.indices {
          let slots = limits[(trial + step) % limits.count]
          for rss in [trial.isMultiple(of: 2), !trial.isMultiple(of: 2)] {
            let fixture = DownloadLoopbackFixture(base: base, rss: rss, bytes: Int64(SegmentDelegate.size), count: 1)
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let delegate = SegmentDelegate(directory: directory, slots: slots)
            let start = DispatchTime.now().uptimeNanoseconds
            try await delegate.transfer(fixture.request(trial * 10 + slots))
            let received = DispatchTime.now().uptimeNanoseconds
            let output = try delegate.assemble()
            let end = DispatchTime.now().uptimeNanoseconds
            try delegate.verify(output)
            let row: [String: Any] = [
              "mode": "segments", "source": fixture.name, "trial": trial, "slots": slots,
              "bytes": fixture.bytes, "ns": end - start, "assembly_ns": end - received,
              "verify_ns": DispatchTime.now().uptimeNanoseconds - end,
            ]
            try file.write(contentsOf: JSONSerialization.data(withJSONObject: row))
            try file.write(contentsOf: Data([10]))
          }
        }
      }
    }

    #if DEBUG
      private func matrix(base: URL, repeats: Int, file: FileHandle) async throws {
        let limits = [1, 2, 3, 4, 6, 8]
        for trial in 0...repeats {
          for step in limits.indices {
            let slots = limits[(step + trial) % limits.count]
            let rssFirst = trial.isMultiple(of: 2)
            for rss in [rssFirst, !rssFirst] {
              // 24 is divisible by every tested cap, avoiding a partial final batch.
              let fixture = DownloadLoopbackFixture(base: base, rss: rss, bytes: 8 * 1_048_576, count: 24)
              try await DownloadCoordinator.$maxConcurrentTransfers.withValue(slots) {
                var result = try await run(fixture, mode: "whirr", trial: trial)
                result["slots"] = slots
                try file.write(contentsOf: JSONSerialization.data(withJSONObject: result))
                try file.write(contentsOf: Data([10]))
              }
              try #require(DownloadCoordinator.maxConcurrentTransfers == 2)
            }
          }
        }
      }
    #endif

    private func run(_ fixture: DownloadLoopbackFixture, mode: String, trial: Int) async throws -> [String: Any] {
      var result: [String: Any] = [
        "source": fixture.name, "mode": mode, "trial": trial,
        "count": fixture.count, "bytes": fixture.bytes * Int64(fixture.count),
      ]
      if mode == "whirr" {
        let timeline = try await withOnDiskDatabases { scope in try await fixture.runWhirr(in: scope) }
        result["timeline"] = timeline
        result["ns"] = try #require(timeline["complete_ns"]?.first)
      } else {
        let delegate = LoopbackDelegate()
        let config =
          mode == "foreground"
          ? URLSessionConfiguration.ephemeral
          : RealBackgroundDownloadSessionFactory.makeConfiguration(identifier: "whirr.control.\(UUID().uuidString)")
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: fixture.request(0))
        task.countOfBytesClientExpectsToReceive = fixture.bytes
        let start = DispatchTime.now().uptimeNanoseconds
        task.resume()
        _ = await awaitCondition("direct transfer completed", timeout: 60, until: { delegate.end.value != nil })
        let end = try #require(delegate.end.value)
        try #require(delegate.size.value == fixture.bytes)
        result["ns"] = end - start
        result["transactions"] = delegate.metrics.value
      }
      return result
    }
  }

  private nonisolated final class LoopbackDelegate: NSObject, URLSessionDownloadDelegate {
    let size = Locked<Int64?>(nil)
    let end = Locked<UInt64?>(nil)
    let metrics = Locked<[[String: Double]]>([])

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
      guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200,
        let bytes = try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize
      else { return }
      size.withValue { $0 = Int64(bytes) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      if error != nil { size.withValue { $0 = nil } }
      end.withValue { $0 = DispatchTime.now().uptimeNanoseconds }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
      self.metrics.withValue { rows in
        for transaction in metrics.transactionMetrics {
          var row: [String: Double] = ["reused": transaction.isReusedConnection ? 1 : 0]
          if let first = transaction.responseStartDate {
            row["first_ms"] = transaction.requestStartDate.map { first.timeIntervalSince($0) * 1000 }
            row["body_ms"] = transaction.responseEndDate.map { $0.timeIntervalSince(first) * 1000 }
          }
          rows.append(row)
        }
      }
    }
  }
#endif

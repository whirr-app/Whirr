#if DEBUG || PERF_INVESTIGATION
  import Foundation
  import Testing
  import PlayerCore
  import AppModel
  @testable import Whirr

  @MainActor
  struct SkipFlagTests {
    @Test func seeksStaySeparateAndBounded() {
      let trace = SkipTrace()
      let a = trace.begin(from: 10.1, target: 20)
      let b = trace.begin(from: 20, target: 40)
      trace.finish(a, success: false, at: 19)
      trace.finish(b, success: true, at: 40.05)
      trace.tick(40.3)
      trace.tick(41)
      #expect(trace.seeks.first?.success == false)
      #expect(trace.seeks.first?.firstTick == nil)
      #expect(trace.seeks.last?.landed == 40.05)
      #expect(trace.seeks.last?.firstTick == 40.3)
      for i in 1...20 { _ = trace.begin(from: 0, target: Double(i)) }
      #expect(trace.seeks.count == 12)
      #expect(trace.seeks.last?.target == 20)
    }

    @Test func missedAdAndOldReceipt() throws {
      let receipt = PlaybackSkipReceipt(range: .init(start: 10, end: 30, endsItem: false), sequence: 2)
      let trace = SkipTrace()
      #expect(trace.match(receipt) == nil)
      _ = trace.begin(from: 100, target: 123)
      #expect(trace.match(receipt) == nil)
      let id = trace.begin(from: 10.2, target: 30)
      #expect(trace.match(receipt) == id)
      #expect(trace.match(nil) == nil)
      let key = SkipFlag.key(item: "Private show", episode: "Private episode")
      #expect(!key.contains("Private"))
      #expect(key != SkipFlag.key(item: "Private show", episode: "Different"))
    }

    @Test func localReportsAreBounded() async throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      for _ in 0..<4 {
        try await SkipFlagStore.shared.save(Data("{}".utf8), directory: root, limit: 2)
      }
      let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
      #expect(files.count == 2)
    }
  }
#endif

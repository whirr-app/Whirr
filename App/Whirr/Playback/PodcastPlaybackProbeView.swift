#if DEBUG || PERF_INVESTIGATION
  import AppModel
  import DesignSystem
  import PlayerCore
  import SwiftUI

  /// Development-only launch surface. The optional startup batch is always muted.
  struct PodcastPlaybackProbeView: View {
    typealias Probe = PodcastPlaybackProbe
    @State private var ranBatch = false
    @State private var downloads: [Probe.Snapshot] = []
    @State private var selected = 0
    @State private var index = 0
    @State private var mode = Probe.Mode.current
    @State private var strength: TrimStrength?
    @State private var rate: Float = 1
    @State private var reuse = false
    @State private var comparison = UUID()
    @State private var retained: PodcastPlaybackTrial.Source?
    @State private var trial: PodcastPlaybackTrial?
    @State private var task: Task<Void, Never>?
    @State private var status = "Reading saved breaks…"
    @State private var last: PodcastPlaybackTrial.Report?

    var body: some View {
      NavigationStack {
        Form {
          if downloads.indices.contains(selected) {
            controls(downloads[selected])
          }
          Section("Run") {
            Text(status)
            if trial != nil {
              Button("Stop", role: .destructive) { stop() }
            }
            if let last {
              Text("\(last.mode) · \(last.precise ? "precise" : "estimated") · \(last.reused ? "retained" : "fresh")")
              ForEach(last.ms.keys.sorted { last.ms[$0, default: 0] < last.ms[$1, default: 0] }, id: \.self) { key in
                LabeledContent(key, value: "\(Int(last.ms[key,default:0].rounded())) ms")
              }
            }
          }
          Text("Times are cumulative from Play. Clock movement is a player signal. Check audible gaps by ear.")
        }.navigationTitle("Playback test")
      }
      .task {
        do {
          downloads = try await Probe.downloads()
          if !ranBatch, !downloads.isEmpty, Probe.batchEnabled(in: ProcessInfo.processInfo.environment) {
            ranBatch = true
            task = Task { await batch() }
          }
          status = downloads.isEmpty ? "No matching downloads with a non-terminal break." : "Ready"
        } catch { status = "Enable Reduce Ads and download an analysed episode before launching." }
      }
      .onChange(of: selected) { comparison = UUID() }
      .onChange(of: index) { comparison = UUID() }
      .onChange(of: strength) { comparison = UUID() }
      .onChange(of: rate) { comparison = UUID() }
      .onDisappear {
        stop()
        retained = nil
      }
      .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
        retained = nil
      }
    }

    @ViewBuilder private func controls(_ snapshot: Probe.Snapshot) -> some View {
      Section("Saved breaks") {
        Picker("Download", selection: $selected) {
          ForEach(downloads.indices, id: \.self) { i in
            Text("\(i+1) · \(downloads[i].fingerprint.byteSize/1_000_000) MB").tag(i)
          }
        }.onChange(of: selected) {
          index = 0
          retained = nil
        }
        Picker("Break", selection: $index) {
          ForEach(snapshot.ads.indices, id: \.self) { i in
            let ad = snapshot.ads[i]
            Text("\(Self.stamp(ad.start)) – \(Self.stamp(ad.end))").tag(i)
          }
        }
        Picker("Playback", selection: $mode) {
          Text("Current").tag(Probe.Mode.current)
          Text("Precise").tag(Probe.Mode.precise)
          Text("Composed").tag(Probe.Mode.composed)
        }.pickerStyle(.segmented)
        Picker("Trim Silences", selection: $strength) {
          Text("Off").tag(nil as TrimStrength?)
          Text("Moderate").tag(TrimStrength.moderate as TrimStrength?)
          Text("Maximum").tag(TrimStrength.maximum as TrimStrength?)
        }
        Picker("Speed", selection: $rate) {
          Text("1×").tag(Float(1))
          Text("2×").tag(Float(2))
        }
        Toggle("Retain source between plays", isOn: $reuse)
          .tint(AppChrome.brandTint)
          .onChange(of: reuse) { if !reuse { retained = nil } }
        Button("Play break") { start(snapshot) }
          .disabled(!snapshot.ads.indices.contains(index))
      }.disabled(task != nil)
    }

    private static func stamp(_ seconds: Double) -> String {
      String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }

    private func batch() async {
      let previous = UIApplication.shared.isIdleTimerDisabled
      UIApplication.shared.isIdleTimerDisabled = true
      defer {
        UIApplication.shared.isIdleTimerDisabled = previous
        trial = nil
        task = nil
      }
      let candidates = downloads.filter { $0.ads.contains { $0.start > 5 } }
      let pool = candidates.isEmpty ? downloads : candidates
      do {
        for _ in 0..<50 where UIApplication.shared.applicationState != .active {
          try await Task.sleep(for: .milliseconds(100))
        }
        for round in 0..<20 {
          let snapshot = pool[round % pool.count]
          guard let ad = snapshot.ads.first(where: { $0.start > 5 }) ?? snapshot.ads.first else { continue }
          let pair = UUID()
          for path in Probe.order(round: round / pool.count + round % pool.count) {
            var source: PodcastPlaybackTrial.Source?
            for _ in 0..<2 {
              try Task.checkCancellation()
              guard UIApplication.shared.applicationState == .active,
                ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
              else {
                status = "Batch interrupted"
                return
              }
              status = "Muted startup test \(round + 1) of 20 · \(path.rawValue)"
              let next = PodcastPlaybackTrial(
                snapshot: snapshot, ad: ad, mode: path, strength: nil, rate: 1, comparison: pair)
              trial = next
              let report = await next.run(reusing: source, startupOnly: true)
              try await Self.record(report)
              guard report.outcome == "complete" else {
                status = report.outcome
                return
              }
              source = next.source
              last = report
              trial = nil
            }
          }
        }
        status = "Startup tests complete. Ready to listen."
      } catch { status = Task.isCancelled ? "Stopped" : "Could not save the measurement." }
    }

    private func stop() {
      task?.cancel()
      trial?.stop()
    }

    private func start(_ snapshot: Probe.Snapshot) {
      guard trial == nil, snapshot.ads.indices.contains(index) else { return }
      let next = PodcastPlaybackTrial(
        snapshot: snapshot, ad: snapshot.ads[index], mode: mode, strength: strength, rate: rate, comparison: comparison)
      trial = next
      status = "Running…"
      last = nil
      task = Task {
        let report = await next.run(reusing: retained)
        retained = reuse && report.outcome == "complete" ? next.source : nil
        last = report
        status =
          report.outcome == Probe.Failure.audioSession.rawValue
          ? "Couldn’t start audio playback. Try again." : report.outcome
        do { try await Self.record(report) } catch { status = "Could not save the measurement." }
        trial = nil
        task = nil
      }
    }

    @concurrent private static func record(_ report: PodcastPlaybackTrial.Report) async throws {
      let directory = URL.cachesDirectory.appendingPathComponent("PlaybackMeasurements", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let data = try JSONEncoder().encode(report)
      try data.write(to: directory.appendingPathComponent(report.id.uuidString + ".json"), options: .atomic)
    }
  }
#endif

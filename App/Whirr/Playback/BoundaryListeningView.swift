#if DEBUG || PERF_INVESTIGATION
  import SwiftUI
  import PlayerCore
  import Persistence

  @MainActor
  struct BoundaryListeningView: View {
    typealias Snapshot = PodcastPlaybackProbe.Snapshot
    @State private var downloads: [Snapshot] = []
    @State private var selection = 0
    @State private var index = 0
    @State private var startMS = 0
    @State private var endMS = 0
    @State private var step = 250
    @State private var retained: PodcastPlaybackTrial.Source?
    @State private var trial: PodcastPlaybackTrial?
    @State private var task: Task<Void, Never>?
    @State private var status = "Reading saved breaks…"
    @State private var crossed = false

    var body: some View {
      NavigationStack {
        Form {
          if downloads.indices.contains(selection) {
            let snapshot = downloads[selection]
            Section {
              Menu {
                ForEach(downloads.indices, id: \.self) { i in
                  Button(title(i)) {
                    selection = i
                    select(BoundaryPreview.preferred(downloads[i].ads))
                    retained = nil
                  }
                }
              } label: {
                HStack {
                  Text(title(selection)).multilineTextAlignment(.leading)
                  Spacer()
                  Image(systemName: "chevron.up.chevron.down")
                }
              }
              Picker("Break", selection: Binding(get: { index }, set: { select($0) })) {
                ForEach(snapshot.ads.indices, id: \.self) { i in
                  let ad = snapshot.ads[i]
                  Text((ad.start == 0 ? "Opening · " : "") + stamp(ad.start) + " – " + stamp(ad.end)).tag(i)
                }
              }
            }.disabled(trial != nil)
            if snapshot.ads.indices.contains(index) {
              controls(snapshot, snapshot.ads[index])
            }
          }
        }
        .navigationTitle("Ad boundaries").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
          HStack {
            Image(systemName: crossed ? "scissors" : "waveform")
            Text(status).font(.subheadline)
            Spacer()
            if trial != nil { Button("Stop", role: .destructive) { stop() }.buttonStyle(.bordered) }
          }.padding().background(.regularMaterial)
        }
      }
      .task {
        do {
          let list = try await PodcastPlaybackProbe.downloads()
          guard !list.isEmpty else {
            status = "No saved breaks available."
            return
          }
          selection = list.firstIndex { $0.ads.contains { $0.start >= 5 } } ?? 0
          downloads = list
          select(BoundaryPreview.preferred(list[selection].ads))
        } catch { status = "Couldn’t load breaks. Check Reduce Ads and your downloads." }
      }
      .onDisappear {
        stop()
        retained = nil
      }
    }

    private func title(_ i: Int) -> String {
      let episode = downloads[i].episode
      return "\(i + 1) · "
        + [episode.showTitle, episode.episodeTitle ?? "Downloaded episode"].compactMap { $0 }.joined(separator: " — ")
    }

    private func select(_ i: Int) {
      index = i
      startMS = 0
      endMS = 0
      crossed = false
      status = "Ready"
    }

    private func stamp(_ seconds: Double) -> String {
      let ms = Int((seconds * 1000).rounded())
      return String(format: "%d:%02d.%03d", ms / 60000, ms / 1000 % 60, ms % 1000)
    }

    @ViewBuilder private func controls(_ snapshot: Snapshot, _ ad: PlayerTrimMap.Cut) -> some View {
      let edit = BoundaryPreview.adjusted(startMS: startMS, endMS: endMS)
      let valid = (try? edit.plan(for: ad)) != nil
      Group {
        Section {
          HStack {
            play("Start", .originalStart, snapshot)
            play("End", .originalEnd, snapshot)
          }
        } header: {
          Text("Original · no skip")
        } footer: {
          Text("Hear up to 5 seconds either side of the saved edge. Watch the marker below.")
        }
        Section {
          HStack {
            play("Saved", .saved, snapshot)
            play("Adjusted", edit, snapshot)
              .disabled(!valid || (startMS == 0 && endMS == 0))
          }
        } header: {
          Text("Compare cuts")
        } footer: {
          Text(
            ad.start == 0
              ? "Opening ad. Saved starts immediately after the skip."
              : "Listen for the join about 5 seconds in. The final stop is intentional.")
        }
        Section {
          Picker("Step", selection: $step) {
            Text("50 ms").tag(50)
            Text("250 ms").tag(250)
            Text("1 s").tag(1000)
          }.pickerStyle(.segmented)
          edge("Start", ad.start, $startMS)
          edge("End", ad.end, $endMS)
          if !valid { Text("Start must come before end.").foregroundStyle(.red) }
          Button("Reset both edges") { select(index) }.disabled(startMS == 0 && endMS == 0)
        } header: {
          Text("Adjust the skip")
        } footer: {
          Text(
            "Minus moves earlier. Plus moves later. To remove more, move Start earlier or End later. Changes only affect this preview."
          )
        }
      }.disabled(trial != nil)
    }

    private func edge(_ name: String, _ time: Double, _ offset: Binding<Int>) -> some View {
      Stepper(value: offset, in: max(-30000, -Int(time * 1000))...30000, step: step) {
        VStack(alignment: .leading) {
          Text(name + " · " + stamp(time + Double(offset.wrappedValue) / 1000)).monospacedDigit()
          Text(String(format: "%+d ms", offset.wrappedValue)).font(.caption).foregroundStyle(.secondary)
        }
      }
    }

    private func play(_ label: String, _ preview: BoundaryPreview, _ snapshot: Snapshot) -> some View {
      Button {
        guard trial == nil else { return }
        let next = PodcastPlaybackTrial(
          snapshot: snapshot, ad: snapshot.ads[index], mode: .composed, strength: nil, rate: 1)
        next.preview = preview
        next.onBoundary = {
          crossed = true
          status = label + " · past the edge"
        }
        trial = next
        crossed = false
        status = label + " · before the edge…"
        task = Task {
          let result = await next.run(reusing: retained)
          next.onBoundary = nil
          retained = next.source
          switch result.outcome {
          case "complete": status = label + " · finished"
          case "cancelled": status = "Stopped"
          case "invalidEdit": status = "Check the start and end against the episode length."
          case "changed": status = "Download or saved breaks changed. Reopen the test."
          default: status = "Playback failed (\(result.outcome)). Try again."
          }
          trial = nil
          task = nil
        }
      } label: {
        Label(label, systemImage: "play.fill").frame(maxWidth: .infinity)
      }.appPrimaryCapsule()
    }

    private func stop() {
      task?.cancel()
      trial?.stop()
    }
  }
#endif

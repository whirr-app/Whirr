import Persistence
import SwiftUI

struct PodcastCutDurationSheet: View {
  let title: String
  @State var seconds: Int
  let onDone: (Int) -> Void
  @Environment(\.dismiss) private var dismiss

  private static let maximum = PodcastCutSettings.range.upperBound

  static func secondsRange(minutes: Int) -> ClosedRange<Int> {
    0...min(59, maximum - minutes * 60)
  }

  var body: some View {
    NavigationStack {
      Form {
        HStack(spacing: 0) {
          Picker("Minutes", selection: minutesSelection) {
            ForEach(0...(Self.maximum / 60), id: \.self) { value in
              Text("\(value) min").tag(value)
            }
          }
          Picker("Seconds", selection: secondsSelection) {
            ForEach(Self.secondsRange(minutes: seconds / 60), id: \.self) { value in
              Text("\(value) sec").tag(value)
            }
          }
        }
        .pickerStyle(.wheel)
      }
      .formStyle(.grouped)
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(role: .close) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { onDone(seconds) }
            .appPrimaryCapsule()
        }
      }
    }
  }

  private var minutesSelection: Binding<Int> {
    Binding(
      get: { seconds / 60 },
      set: { seconds = min(Self.maximum, $0 * 60 + seconds % 60) })
  }

  private var secondsSelection: Binding<Int> {
    Binding(
      get: { seconds % 60 },
      set: { seconds = min(Self.maximum, seconds / 60 * 60 + $0) })
  }
}

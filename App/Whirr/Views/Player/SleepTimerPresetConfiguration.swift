import Foundation

/// App-wide quick choices for the sleep timer. The compact comma-separated representation is
/// stable and human-readable because it lives in `AppStorage` and may be mirrored through iCloud,
/// rather than entering the Audiobookshelf preference model.
nonisolated struct SleepTimerPresetConfiguration: Equatable, Sendable {
  static let defaults = [15, 30, 45, 60]
  static let allowedRange = 1...240
  static let maximumCount = 6

  let minutes: [Int]

  init(minutes: [Int]) {
    var seen = Set<Int>()
    let sanitized = minutes.filter { minute in
      Self.allowedRange.contains(minute) && seen.insert(minute).inserted
    }
    let normalized = Array(sanitized.sorted().prefix(Self.maximumCount))
    self.minutes = normalized.isEmpty ? Self.defaults : normalized
  }

  var encoded: String {
    minutes.map(String.init).joined(separator: ",")
  }

  var isDefault: Bool { minutes == Self.defaults }

  var isFull: Bool { minutes.count >= Self.maximumCount }

  /// The timers with `minutes` sorted in. A full set or a value already present is left as it is,
  /// since the initializer would otherwise drop the longest timer to stay under the limit.
  func adding(_ value: Int) -> Self {
    guard isFull == false, minutes.contains(value) == false else { return self }
    return Self(minutes: minutes + [value])
  }

  /// Settings' Add Timer commit: whole minutes clamped to `allowedRange`, since an alert cannot
  /// grey out its Add button. Nil unless the text is a whole number.
  static func minutes(fromInput text: String) -> Int? {
    guard let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
    return min(max(value, allowedRange.lowerBound), allowedRange.upperBound)
  }

  /// The reset confirmation's message, naming exactly what the shortcuts become.
  static var resetMessage: String {
    let names = defaults.map(String.init)
    let list = names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
    return "Your sleep timers will go back to \(list) minutes."
  }

  static func decode(_ encoded: String) -> Self {
    let values = encoded.split(separator: ",").compactMap { Int($0) }
    return Self(minutes: values)
  }
}

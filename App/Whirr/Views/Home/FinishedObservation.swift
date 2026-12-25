import AppModel
import Foundation
import Persistence
import SwiftUI
import UIKit

struct FinishedRequest: Equatable {
  let filter: MediaFilter
  let includeRSS: Bool
  let limit: Int?
  var enabled = true
}

enum FinishedDates {
  static func caption(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
    if calendar.isDate(date, inSameDayAs: now) { return "Finished today" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(date, inSameDayAs: yesterday)
    {
      return "Finished yesterday"
    }
    var style = Date.FormatStyle.dateTime.day().month(.abbreviated)
    style.calendar = calendar
    style.timeZone = calendar.timeZone
    return "Finished " + date.formatted(style)
  }
}

@MainActor @Observable
final class FinishedResults {
  private var request: FinishedRequest?
  private var rows: [SavedShelfItem] = []
  private(set) var hasMore = false
  private(set) var referenceDate = Date()

  func loaded(_ input: FinishedRequest) -> Bool {
    input.enabled && request?.filter == input.filter && request?.includeRSS == input.includeRSS
  }

  func entries(for input: FinishedRequest) -> [SavedShelfItem] {
    loaded(input) ? rows : []
  }

  func observe(_ input: FinishedRequest, reader: any RecentlyFinishedReading) async {
    referenceDate = Date()
    for await snapshot in reader.observeFinished(
      filter: input.filter.category, includeRSS: input.includeRSS,
      limit: input.limit.map { $0 + 1 })
    {
      guard !Task.isCancelled else { return }
      let page = Array(snapshot.prefix(input.limit ?? FinishedWindow.previewCount))
      if request != input { request = input }
      if rows != page { rows = page }
      if hasMore != (page.count < snapshot.count) { hasMore = page.count < snapshot.count }
    }
  }
}

/// SQLite observes mutations. The wall clock also changes membership and day labels.
struct FinishedObservation: ViewModifier {
  let results: FinishedResults
  let reader: (any RecentlyFinishedReading)?
  let request: FinishedRequest
  @State private var revision = 0
  @Environment(\.scenePhase) private var phase

  private struct Window: Equatable {
    let request: FinishedRequest
    let revision: Int
  }

  func body(content: Content) -> some View {
    let expiry = results.entries(for: request).last?.activityDate.addingTimeInterval(FinishedWindow.duration)
    content
      .task(id: Window(request: request, revision: revision)) {
        guard request.enabled, let reader else { return }
        await results.observe(request, reader: reader)
      }
      .task(id: expiry) {
        guard let expiry else { return }
        do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow) + 0.01)) } catch { return }
        revision += 1
      }
      .onChange(of: phase) { _, value in if value == .active { revision += 1 } }
      .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
        revision += 1
      }
  }
}

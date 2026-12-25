import SwiftUI

/// One explanation row on the Reduce Ads page and in the setup sheet: a tinted symbol, a title,
/// and a footnote detail where there is room for one. The sheet passes no detail.
struct AdSkipExplanationRow: View {
  let title: String
  let detail: String?
  let systemImage: String

  var body: some View {
    Label {
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
        if let detail {
          Text(detail)
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }
    } icon: {
      Image(systemName: systemImage)
        .foregroundStyle(AppChrome.brandTint)
    }
    .accessibilityElement(children: .combine)
  }
}

extension AdSkipExplanationRow {
  /// The rows of one copy table, keyed by title. `showsDetail` false draws the titles alone.
  @ViewBuilder
  static func rows(
    _ rows: [(title: String, detail: String?, systemImage: String)], showsDetail: Bool = true
  ) -> some View {
    ForEach(rows, id: \.title) { row in
      AdSkipExplanationRow(
        title: row.title, detail: showsDetail ? row.detail : nil, systemImage: row.systemImage)
    }
  }
}

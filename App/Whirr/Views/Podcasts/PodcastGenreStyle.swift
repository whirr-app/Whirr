import DesignSystem
import SwiftUI

/// Browse chips and their destinations share a symbol and a tint, independent of the shows returned.
struct PodcastGenreStyle {
  let symbol: String
  let tint: Color

  init(_ genre: String) {
    (symbol, tint) =
      switch genre {
      case "Arts": ("theatermasks", .purple)
      case "Business": ("chart.bar.fill", .blue)
      case "Comedy": ("face.smiling", .orange)
      case "Education": ("graduationcap", .green)
      case "Fiction": ("book", .blue)
      case "Government": ("building.columns.circle", .indigo)
      case "Health & Fitness": ("heart.text.clipboard", .mint)
      case "History": ("building.columns.fill", .orange.mix(with: .yellow, by: 0.35))
      case "Kids & Family": ("person.2", .pink)
      case "Leisure": ("beach.umbrella", .teal)
      case "Music": ("music.note", .pink)
      case "News": ("newspaper", .blue)
      case "Religion & Spirituality": ("sun.horizon", .purple)
      case "Science": ("atom", .mint)
      case "Society & Culture": ("person.3", .indigo)
      case "Sports": ("figure.run", .green)
      case "Technology": ("laptopcomputer", .blue)
      case "True Crime": ("touchid", .pink)
      case "TV & Film": ("film", .indigo)
      default: ("mic", .secondary)
      }
  }
}

struct PodcastGenreChip: View {
  let genre: String
  @Environment(\.colorScheme) private var scheme
  @ScaledMetric(relativeTo: .subheadline) private var iconSize = 20.0

  var body: some View {
    let style = PodcastGenreStyle(genre)
    HStack(spacing: WhirrSpacing.xSmall) {
      Image(systemName: style.symbol)
        .resizable()
        .scaledToFit()
        .foregroundStyle(style.tint.mix(with: .primary, by: scheme == .dark ? 0.18 : 0.32))
        .frame(width: iconSize * 1.1, height: iconSize)
        .accessibilityHidden(true)
      Text(genre)
        .font(.subheadline.weight(.semibold))
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, WhirrSpacing.small)
    .padding(.vertical, WhirrSpacing.xxSmall)
    .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget, alignment: .leading)
    .background(style.tint.opacity(scheme == .dark ? 0.19 : 0.13), in: Capsule())
    .contentShape(Capsule())
  }
}

import AppModel
import DesignSystem
import Persistence
import SwiftUI

extension PodcastShowViewPresentation {
  /// Leave at least 544 points for the episode list, including its native swipe controls.
  static func infoColumnWidth(width: CGFloat, regular: Bool, typeSize: DynamicTypeSize) -> CGFloat? {
    guard regular, width.isFinite, width >= 880, typeSize <= .xLarge else { return nil }
    return min(420, width * 0.36)
  }

  static func publisher(title: String, author: String?) -> String? {
    guard let name = author?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
    return [title, title + " (Copy)"].contains { $0.caseInsensitiveCompare(name) == .orderedSame } ? nil : name
  }
}

extension PodcastShowView {
  func showInformation(_ item: ItemSummary, width: CGFloat) -> some View {
    ScrollView {
      VStack(spacing: WhirrSpacing.medium) {
        CoverImageView(
          itemID: itemID, title: item.title, displaySize: artworkDisplaySize,
          client: coverClient, source: item.providerArtworkSource, role: .homeCard,
          cornerRadius: WhirrSpacing.medium, revision: item.artworkRevision
        )
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
        VStack(spacing: WhirrSpacing.xSmall) {
          Text(item.title)
            .font(.title.bold())
            .accessibilityAddTraits(.isHeader)
          if let publisher = PodcastShowViewPresentation.publisher(title: item.title, author: item.author) {
            Text(publisher).foregroundStyle(.secondary)
          }
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(PodcastAccessibilityID.showHeader)
        .accessibilityValue(PodcastShowSourcePresentation.showCaption(itemID: itemID) ?? "")
        showControls(item)
        if let synopsis = PodcastShowPresentation.synopsis(from: item.itemDescription) {
          ShowDescription(text: synopsis)
        }
      }
      .padding(WhirrSpacing.medium)
    }
    .frame(width: width)
  }

  private func showControls(_ item: ItemSummary) -> some View {
    HStack(spacing: WhirrSpacing.small) {
      if model.isNativeFeed {
        Menu {
          Button("Unfollow Show", role: .destructive) { isConfirmingUnsubscribe = true }
        } label: {
          Label("Following", systemImage: "checkmark")
        }
        .appPrimaryCapsule(accent: showPalette.accent)
      }
      Button {
        onOpenShowSettings(item.title)
      } label: {
        if model.isNativeFeed {
          Label("Show Settings", systemImage: "gearshape").labelStyle(.iconOnly)
        } else {
          Label("Show Settings", systemImage: "gearshape")
        }
      }
      .buttonStyle(.bordered)
    }
    .controlSize(.large)
    .buttonBorderShape(.capsule)
    .disabled(editMode.isEditing)
  }
}

private struct ShowDescription: View {
  let text: String
  @State private var expanded = false
  @State private var truncated = false

  var body: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
      ViewThatFits(in: .vertical) {
        Text(text).fixedSize(horizontal: false, vertical: true)
        Text(text).lineLimit(4)
          .onAppear { truncated = true }
      }
      .frame(maxHeight: expanded ? nil : limit, alignment: .topLeading)
      if truncated {
        Button(expanded ? "Less" : "More") { expanded.toggle() }
          .foregroundStyle(AppChrome.actionInk)
          .frame(minHeight: WhirrMetric.minimumTouchTarget)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ScaledMetric private var limit: CGFloat = 90
}

import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI
import SyncEngine

/// The "Downloading" section above the completed rows: every book and episode on its way to the
/// phone, by hand or by auto-download, in the shell's activity model's order. The completed rows
/// come from Home's downloaded projection, which leaves partial items out.
///
/// A view of its own, not a property of `DownloadsView`, so that only this section reads
/// `activity.rows`. They change every second while Downloads samples speed, and a read from the
/// screen's body would rebuild every completed row with them. `List` flattens the header and rows
/// into its own rows across this boundary.
struct DownloadsDownloadingSection: View {
  let activity: DownloadActivityModel
  let downloadIntents: any DownloadIntents
  let washProvider: HomeWashProvider
  let coverClient: any ArtworkServing

  var body: some View {
    let rows = activity.rows
    if rows.isEmpty == false {
      HStack(alignment: .firstTextBaseline) {
        Text(DownloadsInProgressPresentation.sectionTitle)
          .font(WhirrTypeToken.headline.font)
          .foregroundStyle(WhirrColorToken.textPrimary.color)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        if let rate = DownloadsInProgressPresentation.headerRate(for: rows) {
          Text(rate)
            .font(WhirrTypeToken.caption.font.monospacedDigit())
            .foregroundStyle(WhirrColorToken.textSecondary.color)
            .accessibilityLabel("Total \(rate)")
        }
      }
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
      .listRowInsets(
        EdgeInsets(
          top: WhirrSpacing.small, leading: WhirrSpacing.medium,
          bottom: 0, trailing: WhirrSpacing.medium)
      )
      .selectionDisabled()
      .accessibilityIdentifier("downloads.downloading.header")

      ForEach(rows) { row in
        DownloadingItemRow(
          row: row, downloadIntents: downloadIntents, washProvider: washProvider,
          coverClient: coverClient
        )
        .selectionDisabled()
      }
    }
  }
}

/// The "on this device" figure above the list. It counts partial files, so it moves with every
/// progress write while a transfer runs; reading it here keeps that redraw to this one row.
struct DownloadsStorageTotalRow: View {
  let storageModel: StorageModel

  var body: some View {
    Text(HomeCopy.downloadedStorageAmount(bytes: storageModel.downloadedItemsTotalBytes))
      .font(WhirrTypeToken.caption.font)
      .foregroundStyle(WhirrColorToken.textSecondary.color)
      .monospacedDigit()
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
      .listRowInsets(
        EdgeInsets(
          top: WhirrSpacing.xxSmall, leading: WhirrSpacing.medium,
          bottom: WhirrSpacing.xSmall, trailing: WhirrSpacing.medium)
      )
      .accessibilityIdentifier(ScreenAccessibilityID.storageTotals)
  }
}

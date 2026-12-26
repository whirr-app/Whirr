import ABSApi
import AppModel
import DesignSystem
import SwiftUI

/// Paste a public podcast URL, inspect the bounded preview, then commit a device-owned follow, or
/// follow any number of directory results in place. Tapping a directory result zooms it into
/// `DirectoryPodcastDetailView`; its trailing control still follows without opening it.
/// Feed previews stay icon-only until followed. Directory thumbnails use the bounded RSS artwork
/// provider and never carry feed credentials.
struct AddFeedSheetView: View {
  @Bindable var model: AddFeedModel
  @Bindable var opmlModel: PodcastSubscriptionOPMLModel
  let artworkClient: any ArtworkServing
  /// Only the directory page uses it, for an unsaved preview wash.
  let paletteService: CoverPaletteService
  @Environment(\.dismiss) private var dismiss
  @State private var address = ""
  @FocusState private var addressIsFocused: Bool
  @State private var isImporterPresented = false
  @State private var isImportPreviewPresented = false
  @Binding var pendingLink: String?
  /// Closes the sheet to open a show followed from a directory page, by its item ID.
  let onOpenShow: (String) -> Void

  var body: some View {
    NavigationStack {
      PodcastDirectoryHost(
        model: model, artworkClient: artworkClient, paletteService: paletteService,
        openShow: onOpenShow
      ) { directory in
        Form {
          idleSection
          previewSection
          directory
        }
      }
      .formStyle(.grouped)
      // A URL-shaped value is previewed as a feed, anything else searched in the directory. Not
      // `.searchable`: it moves into the navigation bar on focus (shifting the layout as the sheet
      // opens focused) and its Search key stays disabled while empty. Links are pasted, so the
      // default keyboard stays; `.webSearch` would replace Search with Go.
      .safeAreaInset(edge: .top, spacing: 0) { addressField }
      .onSubmit { submitAddress() }
      // The commit is pinned outside the scroll, matching the import preview: a directory search
      // below the preview can otherwise push it past the bottom of the sheet.
      .safeAreaInset(edge: .bottom, spacing: 0) { commitBar }
      .sensoryFeedback(ItemActionHaptics.mutation, trigger: model.isPreviewFollowed)
      .navigationTitle(AddFeedSheetPresentation.navigationTitle)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(role: .close) { dismiss() }
        }
      }
    }
    .task {
      if let link = pendingLink {
        pendingLink = nil
        address = link
        model.startSubmission(link)
      } else {
        await model.loadFollowedFeeds()
      }
    }
    .onAppear { addressIsFocused = pendingLink == nil && address.isEmpty }
    .onChange(of: model.isFollowed) { _, followed in
      if followed { dismiss() }
    }
    .fileImporter(
      isPresented: $isImporterPresented,
      allowedContentTypes: OPMLFileSupport.allowedContentTypes
    ) { result in
      guard case .success(let url) = result else { return }
      Task {
        let data = (try? OPMLFileSupport.read(url)) ?? Data()
        await opmlModel.loadImport(data: data)
        isImportPreviewPresented = true
      }
    }
    .sheet(isPresented: $isImportPreviewPresented) {
      OPMLImportPreviewView(model: opmlModel)
        .adaptiveSheetPresentation(role: .large)
    }
  }

  @ViewBuilder
  private var idleSection: some View {
    if model.isIdle {
      switch PodcastSearchInput(address) {
      case .empty:
        PodcastDiscoveryIdle { genre in
          addressIsFocused = false
          model.startGenre(genre)
        }
        opmlSection
      case .term:
        Section {
          Button("Search Podcast Directory", action: submitAddress)
        } footer: {
          Text(AddFeedSheetPresentation.directoryDisclosure)
        }
      case .link:
        Button("Preview podcast", action: submitAddress)
      case .invalidLink:
        Text("Paste a complete podcast link on its own.")
      }
    }
  }

  @ViewBuilder
  private var opmlSection: some View {
    if model.offersOPMLImport {
      Section {
        Button {
          isImporterPresented = true
        } label: {
          Label(PodcastSubscriptionOPMLPresentation.importLabel, systemImage: "square.and.arrow.down")
        }
      } footer: {
        Text("Import subscriptions from another podcast app using an OPML file.")
      }
    }
  }

  @ViewBuilder
  private var previewSection: some View {
    if model.isLoadingPreview {
      Section { statusRow(AddFeedSheetPresentation.previewingLabel) }
    } else if let preview = model.previewDisplay {
      Section {
        previewRows(preview)
      } footer: {
        if model.didExtractCredentials {
          Text(AddFeedSheetPresentation.extractedCredentialNotice)
        }
      }
    } else if let failure = model.failure {
      Section {
        Text(AddFeedSheetPresentation.message(for: failure))
          .foregroundStyle(.red)
        Button("Edit link") { addressIsFocused = true }
        if case .link = PodcastSearchInput(address) {
          Button("Retry", action: submitAddress)
        }
      }
    }
  }

  private func submitAddress() {
    addressIsFocused = false
    model.startSubmission(address)
  }

  private func statusRow(_ label: String) -> some View {
    HStack(spacing: WhirrSpacing.small) {
      ProgressView()
      Text(label).foregroundStyle(WhirrColorToken.textSecondary.color)
    }
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
  }

  private func previewRows(_ preview: AddFeedPreviewDisplay) -> some View {
    HStack(spacing: WhirrSpacing.small) {
      RoundedRectangle(cornerRadius: WhirrSpacing.xSmall, style: .continuous)
        .fill(WhirrColorToken.groupedSurface.color)
        .overlay { Image(systemName: "antenna.radiowaves.left.and.right") }
        .frame(width: 56, height: 56)
      VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
        Text(preview.title).font(.headline)
        if let author = preview.author, author.isEmpty == false {
          Text(author).font(.subheadline)
            .foregroundStyle(WhirrColorToken.textSecondary.color)
        }
        Text(AddFeedSheetPresentation.episodeCountText(preview.episodeCount))
          .font(.caption)
          .foregroundStyle(WhirrColorToken.textSecondary.color)
      }
      Spacer(minLength: 0)
    }
  }

  private var addressField: some View {
    HStack(spacing: WhirrSpacing.small) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      TextField(
        AddFeedSheetPresentation.addressFieldPrompt,
        text: Binding(
          get: { address },
          set: { value in
            guard !model.isCommitting, value != address else { return }
            address = value
            model.clearQuery()
          }),
        prompt: Text(AddFeedSheetPresentation.addressFieldPrompt).foregroundColor(AppChrome.promptInk)
      )
      .focused($addressIsFocused)
      .submitLabel(.search)
      .autocorrectionDisabled()
      .textInputAutocapitalization(.never)
      if address.isEmpty == false {
        Button {
          guard !model.isCommitting else { return }
          address = ""
          model.clearQuery()
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear")
      }
    }
    .padding(.horizontal, WhirrSpacing.medium)
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
    .glassEffect(.regular, in: .capsule)
    .padding(.horizontal, WhirrSpacing.medium)
    .padding(.bottom, WhirrSpacing.small)
  }

  @ViewBuilder
  private var commitBar: some View {
    if model.isPreviewFollowed {
      Label(AddFeedSheetPresentation.followedLabel, systemImage: "checkmark.circle.fill")
        .font(.headline)
        .foregroundStyle(WhirrColorToken.accent.color)
        .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
        .padding(.horizontal, WhirrSpacing.medium)
        .padding(.vertical, WhirrSpacing.small)
        .background(.bar)
    } else if model.previewDisplay != nil {
      Button {
        Task { await model.follow() }
      } label: {
        HStack(spacing: WhirrSpacing.small) {
          if model.isFollowing { ProgressView().tint(AppChrome.onTint) }
          Text(
            model.isFollowing
              ? AddFeedSheetPresentation.followingLabel
              : AddFeedSheetPresentation.followButtonLabel)
        }
        .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
      }
      .appPrimaryCapsule()
      // Not disabled while following, for the reason `OPMLImportPreviewView.commitBar` states:
      // `.glassProminent` drops its fill when disabled, so the in-flight follow would empty the
      // capsule reporting it.
      .disabled(model.canFollow == false && model.isFollowing == false)
      .padding(.horizontal, WhirrSpacing.medium)
      .padding(.vertical, WhirrSpacing.small)
      .background(.bar)
    }
  }
}

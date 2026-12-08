import AppModel

/// Builds Play's listen offer for one book, for the phone and the car alike (format offers plan
/// §3.4). The car passes `leasing`, which keeps the offer's loads and plays inside its graph.
@MainActor
enum ListenOfferComposition {
  static func model(
    itemID: String, playback: PlaybackModel, environment: AppEnvironment,
    leasing: ((any ReaderPickUpAudio) -> any ReaderPickUpAudio)? = nil
  ) -> ListenOfferModel {
    let audio = PlaybackPickUpAudio(
      playback: playback, downloads: environment.dependencies.downloadReading,
      library: environment.dependencies.library)
    return ListenOfferModel(
      itemID: itemID,
      dependencies: ListenOfferDependencies(
        lookBack: LookBackComposition.dependencies(),
        audio: leasing?(audio) ?? audio,
        library: environment.dependencies.library,
        readerState: environment.readerStateReading,
        progress: environment.readerProgress, text: environment.readerText,
        preference: UserDefaultsPickUpOfferPreference()))
  }
}

import Foundation

/// Item detail's Read, after listening: the reverse of the listen offer.
/// Only the question lives here; Jump opens the reader, which runs Go There itself.
extension ListenOfferModel {
  /// Decides on a Read tap whether to ask first, by the pick-up offer's own rules (§4.2). False
  /// means open at the saved page as today.
  public func offersOnRead() async -> Bool {
    guard dependencies.preference.offersPickUp,
      let inputs = await dependencies.audio.offerInputs(itemID: itemID)
    else { return false }
    let offers = PickUpOfferPolicy.shouldOffer(inputs)
    isOfferingRead = offers
    readOfferGap = offers ? inputs.gap : nil
    if offers { isOffering = false }
    return offers
  }
}

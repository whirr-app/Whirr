extension ExpandedPlayerView {
  /// The ambient canvas latch's key for one drawn cover. The latch memoizes per key, so the key
  /// names the image the page draws rather than the item: episodes of one followed show share an
  /// item id but can draw different images, and each must select on its own. The revision and the
  /// provisional flag are deliberately excluded: both change as one image's identity settles, and
  /// either would re-key (and re-read) a cover that has not changed.
  nonisolated static func canvasLatchKey(
    itemID: String, identity: CoverPaletteIdentity
  ) -> String {
    "\(itemID)|\(identity.rowID)"
  }

  /// Before its item loads the player can reuse the mini-player's colour for this image.
  /// Another episode can share the item ID but draw a different cover. Borrowing its colour
  /// would commit the wrong answer to the latch even after the correct palette arrives.
  @MainActor
  static func canvasPalette(
    for identity: CoverPaletteIdentity, in service: CoverPaletteService
  ) -> CoverPalette? {
    if let palette = service.palette(for: identity) { return palette }
    guard identity.isProvisional else { return nil }
    return service.palette(forItem: identity.itemID, matchingRowID: identity.rowID)
  }
}

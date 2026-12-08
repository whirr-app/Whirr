/// The order of books within one series, shared by Continue Series and the successor read so the
/// two never disagree about which book comes next. Mirrors the server's
/// `CAST(sequence AS FLOAT)` ordering: a numeric value first (absent last), then the raw sequence
/// text, then title, then server id for a stable tie-break.
struct SeriesOrderKey: Equatable {
  let sequenceValue: Double?
  let sequence: String?
  let sortTitle: String
  let serverItemId: String

  static func precedes(_ lhs: SeriesOrderKey, _ rhs: SeriesOrderKey) -> Bool {
    switch (lhs.sequenceValue, rhs.sequenceValue) {
    case (let left?, let right?) where left != right:
      return left < right
    case (.some, .none):
      return true
    case (.none, .some):
      return false
    default:
      break
    }

    if lhs.sequence != rhs.sequence {
      return (lhs.sequence ?? "") < (rhs.sequence ?? "")
    }
    if lhs.sortTitle != rhs.sortTitle {
      return lhs.sortTitle < rhs.sortTitle
    }
    return lhs.serverItemId < rhs.serverItemId
  }
}

import Foundation

extension Date {
  /// The time as the server states it, in whole milliseconds. A `Date` read back from the database
  /// can differ from the one decoded from the same server value in its last bit, so compare a
  /// stored time with a server time through this, never directly. A `Double`, because a server can
  /// send a number too large for an integer.
  public var epochMilliseconds: Double {
    (timeIntervalSince1970 * 1000).rounded()
  }
}

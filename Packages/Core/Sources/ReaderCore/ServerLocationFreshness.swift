import Foundation

/// Whether a resolved server CFI still agrees with the row's whole-book fraction.
///
/// A row can pair a new fraction with an old CFI: a fraction-only write leaves the server's CFI in
/// place. The two numbers are on different bases (the walked element's fraction is an element
/// count within its resource's span; the row's is Readium's positions or epub.js's character
/// locations), so the tolerance widens with the resource: half its span, at least two points and
/// at most five. With no fraction the CFI is the only place there is, and is accepted.
public enum ServerLocationFreshness {
  public static let minimumTolerance = 0.02
  public static let maximumTolerance = 0.05

  public static func tolerance(resourceSpan: Double) -> Double {
    min(maximumTolerance, max(minimumTolerance, max(0, resourceSpan) / 2))
  }

  public static func accepts(resolved: Double, resourceSpan: Double, fraction: Double?) -> Bool {
    guard let fraction else { return true }
    return abs(resolved - fraction) <= tolerance(resourceSpan: resourceSpan)
  }
}

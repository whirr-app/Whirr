import Foundation

/// An EPUB Canonical Fragment Identifier reduced to what a position needs: which spine itemref,
/// which element under the content document, and an optional terminal text step and offset.
///
/// Parsing is strict and fails closed (nil) on anything it does not model, because a CFI from the
/// server is another client's value. The formatter emits only the narrow shape epub.js can place
/// (`epubcfi(/S/N!/4/…/k)`); see `outbound(spineStep:itemrefIndex:elementSteps:)`.
public struct EPUBCFI: Equatable, Sendable {
  public struct Step: Equatable, Sendable {
    /// The CFI step number as written (even for an element, one-based child position times two).
    public let index: Int
    /// The unescaped `[id]` assertion. It is advisory: a CFI without one is as valid.
    public let id: String?

    public init(index: Int, id: String? = nil) {
      self.index = index
      self.id = id
    }
  }

  /// Total steps accepted, base and content together.
  public static let maximumSteps = 64
  public static let maximumOutboundBytes = 255

  private static let maximumStepNumber = 999_999_999
  private static let prefix = Array("epubcfi(".utf8)

  /// Zero-based position of the itemref in `<spine>`, from the second base step (`N / 2 - 1`).
  public let spineIndex: Int
  /// Steps below the content document's root element, each an even index.
  public let elementSteps: [Step]
  /// An odd terminal step (`/1` in `/4/2/1:3`), when the CFI ends in text.
  public let textStep: Int?
  public let characterOffset: Int?

  public init?(parsing string: String) {
    let bytes = Array(string.utf8)
    guard bytes.count <= ReadingPosition.maximumStringBytes,
      bytes.starts(with: Self.prefix), bytes.last == UInt8(ascii: ")"),
      bytes.count > Self.prefix.count
    else { return nil }
    let inner = Array(bytes[Self.prefix.count..<(bytes.count - 1)])

    guard let parts = Self.split(inner, on: UInt8(ascii: ",")) else { return nil }
    let path: [UInt8]
    switch parts.count {
    case 1: path = parts[0]
    case 3:
      guard !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
      path = parts[0] + parts[1]
    default: return nil
    }

    guard let sections = Self.split(path, on: UInt8(ascii: "!")), sections.count == 2,
      var base = Self.Scanner(sections[0]).steps(allowTerminal: false),
      var content = Self.Scanner(sections[1]).steps(allowTerminal: true),
      base.steps.count == 2, base.offset == nil,
      !content.steps.isEmpty, 2 + content.steps.count <= Self.maximumSteps,
      base.steps.allSatisfy({ $0.index.isMultiple(of: 2) })
    else { return nil }

    var textStep: Int?
    if let last = content.steps.last, !last.index.isMultiple(of: 2) {
      textStep = last.index
      content.steps.removeLast()
    }
    guard content.steps.allSatisfy({ $0.index.isMultiple(of: 2) }) else { return nil }
    base.steps.removeFirst()
    self.spineIndex = base.steps[0].index / 2 - 1
    self.elementSteps = content.steps
    self.textStep = textStep
    self.characterOffset = content.offset
  }

  /// The one shape Whirr writes, or nil when it cannot be expressed safely for epub.js.
  ///
  /// `spineStep` is `<spine>`'s even index among `<package>`'s element children, `itemrefIndex` the
  /// zero-based itemref (counting `linear="no"`), and `elementSteps` the even indices from the
  /// document's root element down to the target, starting with `<body>` (4). Refused: a body-only
  /// path, a first step other than 4 (a document without a `<head>` is re-parsed by epub.js with
  /// one implied, shifting every index), a non-even step, and a result over 255 bytes. No
  /// assertions are written: epub.js requires index and id to agree and does not unescape.
  public static func outbound(spineStep: Int, itemrefIndex: Int, elementSteps: [Int]) -> String? {
    guard isElementStep(spineStep), (0..<EPUBPackageSpine.maximumItemrefs).contains(itemrefIndex),
      elementSteps.count >= 2, 2 + elementSteps.count <= maximumSteps,
      elementSteps.first == 4, elementSteps.allSatisfy(isElementStep)
    else { return nil }
    let content = elementSteps.map { "/\($0)" }.joined()
    let result = "epubcfi(/\(spineStep)/\((itemrefIndex + 1) * 2)!\(content))"
    return result.utf8.count <= maximumOutboundBytes ? result : nil
  }

  private static func isElementStep(_ step: Int) -> Bool {
    step >= 2 && step <= maximumStepNumber && step.isMultiple(of: 2)
  }

  /// Splits on an unescaped separator outside `[...]`; nil when brackets or escapes are malformed.
  private static func split(_ bytes: [UInt8], on separator: UInt8) -> [[UInt8]]? {
    var segments: [[UInt8]] = [[]]
    var inBracket = false
    var index = 0
    while index < bytes.count {
      let byte = bytes[index]
      if byte == UInt8(ascii: "^") {
        guard index + 1 < bytes.count else { return nil }
        segments[segments.count - 1] += [byte, bytes[index + 1]]
        index += 2
        continue
      }
      if byte == UInt8(ascii: "[") {
        guard !inBracket else { return nil }
        inBracket = true
      } else if byte == UInt8(ascii: "]") {
        guard inBracket else { return nil }
        inBracket = false
      }
      if byte == separator && !inBracket {
        segments.append([])
      } else {
        segments[segments.count - 1].append(byte)
      }
      index += 1
    }
    return inBracket ? nil : segments
  }

  /// Reads `/n[id]/n[id]…` and an optional `:offset[…]`.
  private struct Scanner {
    let bytes: [UInt8]
    var position = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    func steps(allowTerminal: Bool) -> (steps: [Step], offset: Int?)? {
      var scanner = self
      return scanner.readSteps(allowTerminal: allowTerminal)
    }

    private mutating func readSteps(allowTerminal: Bool) -> (steps: [Step], offset: Int?)? {
      var steps: [Step] = []
      var offset: Int?
      while position < bytes.count {
        let lead = bytes[position]
        position += 1
        if lead == UInt8(ascii: "/") {
          guard offset == nil, let number = readNumber(), number > 0,
            let id = readAssertion()
          else { return nil }
          steps.append(Step(index: number, id: id.isEmpty ? nil : id))
          if steps.count > EPUBCFI.maximumSteps { return nil }
        } else if lead == UInt8(ascii: ":"), allowTerminal, offset == nil, !steps.isEmpty {
          guard let number = readNumber(), readAssertion() != nil else { return nil }
          offset = number
        } else {
          return nil
        }
      }
      if steps.dropLast().contains(where: { !$0.index.isMultiple(of: 2) }) { return nil }
      return (steps, offset)
    }

    private mutating func readNumber() -> Int? {
      var value = 0
      var digits = 0
      while position < bytes.count, (0x30...0x39).contains(bytes[position]) {
        value = value * 10 + Int(bytes[position] - 0x30)
        digits += 1
        position += 1
        if digits > 9 { return nil }
      }
      return digits > 0 ? value : nil
    }

    /// An optional `[value;parameters]`: returns the unescaped value ("" when absent), nil when
    /// malformed.
    private mutating func readAssertion() -> String? {
      guard position < bytes.count, bytes[position] == UInt8(ascii: "[") else { return "" }
      position += 1
      var value: [UInt8] = []
      var inParameters = false
      while position < bytes.count {
        let byte = bytes[position]
        position += 1
        switch byte {
        case UInt8(ascii: "^"):
          guard position < bytes.count else { return nil }
          if !inParameters { value.append(bytes[position]) }
          position += 1
        case UInt8(ascii: "]"):
          return String(bytes: value, encoding: .utf8)
        case UInt8(ascii: "["):
          return nil
        case UInt8(ascii: ";"):
          inParameters = true
        default:
          if !inParameters { value.append(byte) }
        }
      }
      return nil
    }
  }
}

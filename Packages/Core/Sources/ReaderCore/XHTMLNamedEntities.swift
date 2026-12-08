import Foundation

/// HTML named character references that XML does not predefine, rewritten as numeric ones before
/// `XMLParser` reads a resource.
///
/// Without a DTD (`<!DOCTYPE html>` or none), `XMLParser` stops at the first `&nbsp;` and offers no
/// way to continue (`foundUndeclaredEntityWithName` is not called); with an external DOCTYPE it
/// continues but drops the character, and an internal subset declaring it is not substituted
/// either. Numeric references parse in every case. The rewrite moves no element, so CFI steps are
/// unaffected. A name outside the table becomes U+FFFD: the walk continues and only that character
/// differs. References inside a CDATA section or a comment are rewritten too, which changes only
/// that text.
enum XHTMLNamedEntities {
  static let maximumNameLength = 32

  /// `data` with every `&name;` outside XML's five predefined names replaced by `&#n;`.
  static func numeric(_ data: Data) -> Data {
    guard data.contains(UInt8(ascii: "&")) else { return data }
    let bytes = [UInt8](data)
    var output: [UInt8] = []
    output.reserveCapacity(bytes.count)
    var index = 0
    while index < bytes.count {
      guard bytes[index] == UInt8(ascii: "&"), let end = nameEnd(in: bytes, from: index + 1) else {
        output.append(bytes[index])
        index += 1
        continue
      }
      let name = String(decoding: bytes[(index + 1)..<end], as: UTF8.self)
      if predefined.contains(name) {
        output.append(contentsOf: bytes[index...end])
      } else {
        output.append(contentsOf: Array("&#\(codePoints[name] ?? 0xFFFD);".utf8))
      }
      index = end + 1
    }
    return Data(output)
  }

  /// The index of the `;` closing a letter-led alphanumeric name that starts at `start`.
  private static func nameEnd(in bytes: [UInt8], from start: Int) -> Int? {
    guard start < bytes.count, isLetter(bytes[start]) else { return nil }
    var index = start + 1
    while index < bytes.count, index - start <= maximumNameLength {
      let byte = bytes[index]
      if byte == UInt8(ascii: ";") { return index }
      guard isLetter(byte) || (0x30...0x39).contains(byte) else { return nil }
      index += 1
    }
    return nil
  }

  private static func isLetter(_ byte: UInt8) -> Bool {
    (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
  }

  private static let predefined: Set<String> = ["amp", "lt", "gt", "quot", "apos"]

  /// HTML's ISO 8859-1 names, U+00A0 through U+00FF in order.
  static let latin1 = [
    "nbsp", "iexcl", "cent", "pound", "curren", "yen", "brvbar", "sect",
    "uml", "copy", "ordf", "laquo", "not", "shy", "reg", "macr",
    "deg", "plusmn", "sup2", "sup3", "acute", "micro", "para", "middot",
    "cedil", "sup1", "ordm", "raquo", "frac14", "frac12", "frac34", "iquest",
    "Agrave", "Aacute", "Acirc", "Atilde", "Auml", "Aring", "AElig", "Ccedil",
    "Egrave", "Eacute", "Ecirc", "Euml", "Igrave", "Iacute", "Icirc", "Iuml",
    "ETH", "Ntilde", "Ograve", "Oacute", "Ocirc", "Otilde", "Ouml", "times",
    "Oslash", "Ugrave", "Uacute", "Ucirc", "Uuml", "Yacute", "THORN", "szlig",
    "agrave", "aacute", "acirc", "atilde", "auml", "aring", "aelig", "ccedil",
    "egrave", "eacute", "ecirc", "euml", "igrave", "iacute", "icirc", "iuml",
    "eth", "ntilde", "ograve", "oacute", "ocirc", "otilde", "ouml", "divide",
    "oslash", "ugrave", "uacute", "ucirc", "uuml", "yacute", "thorn", "yuml",
  ]

  /// HTML's special and typographic names that books use in running text.
  private static let typographic: [String: Int] = [
    "OElig": 338, "oelig": 339, "Scaron": 352, "scaron": 353, "Yuml": 376, "fnof": 402,
    "circ": 710, "tilde": 732, "ensp": 8194, "emsp": 8195, "thinsp": 8201, "zwnj": 8204,
    "zwj": 8205, "lrm": 8206, "rlm": 8207, "ndash": 8211, "mdash": 8212, "lsquo": 8216,
    "rsquo": 8217, "sbquo": 8218, "ldquo": 8220, "rdquo": 8221, "bdquo": 8222, "dagger": 8224,
    "Dagger": 8225, "bull": 8226, "hellip": 8230, "permil": 8240, "prime": 8242, "Prime": 8243,
    "lsaquo": 8249, "rsaquo": 8250, "oline": 8254, "euro": 8364, "trade": 8482, "larr": 8592,
    "rarr": 8594, "minus": 8722,
  ]

  static let codePoints: [String: Int] = Dictionary(
    uniqueKeysWithValues: latin1.enumerated().map { ($1, 0xA0 + $0) }
  ).merging(typographic) { latin, _ in latin }
}

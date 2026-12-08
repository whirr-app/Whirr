import Foundation

/// Resolves a CFI's element steps to one element of an XHTML resource and returns its text.
///
/// The walk counts XML element children only (child `k`, one-based, sits at step `2k`), the way a
/// CFI numbers them. It parses with Foundation's `XMLParser` in two passes: the first records
/// structure and ids only, the second keeps text for the single target, so no page of book text is
/// held beyond the bounded result.
public enum XHTMLElementPath {
  public static let maximumTextBytes = 16 * 1024
  public static let maximumElements = 500_000

  /// The target element's text (descendants included), or nil when a step has no element, the
  /// document is not well-formed XML, or it is oversized.
  ///
  /// An `[id]` assertion that disagrees with its index wins: the deepest asserted id is searched
  /// for document-wide and the remaining steps walk from there; if no element carries it the index
  /// path is used. Well-formedness is required end to end, once HTML named references such as
  /// `&nbsp;` are rewritten as numeric ones (`XHTMLNamedEntities`), which `XMLParser` would
  /// otherwise stop at.
  public static func text(in data: Data, steps: [EPUBCFI.Step]) -> String? {
    guard !steps.isEmpty, steps.allSatisfy({ $0.index >= 2 && $0.index.isMultiple(of: 2) })
    else { return nil }
    let data = XHTMLNamedEntities.numeric(data)
    guard let structure = StructureDelegate.parse(data),
      let target = structure.resolve(steps)
    else { return nil }
    return TextDelegate.text(of: target, in: data)
  }

  /// The text of the element `depth` steps down the CFI's path that precedes the CFI's text point,
  /// or nil when the CFI has no text point, the point is not inside that element, or the text is
  /// oversized.
  ///
  /// The point is epub.js's: its odd step `2i + 1` is the element's `i`-th text-node child
  /// (XPath `text()[i + 1]`), not the gap between element children the specification counts, and
  /// its offset counts UTF-16 code units, as the DOM does.
  public static func text(in data: Data, before point: EPUBCFI, within depth: Int) -> String? {
    let steps = point.elementSteps
    guard let textStep = point.textStep, let offset = point.characterOffset,
      (1...steps.count).contains(depth)
    else { return nil }
    let data = XHTMLNamedEntities.numeric(data)
    guard let structure = StructureDelegate.parse(data),
      let ancestor = structure.resolve(Array(steps.prefix(depth))),
      let target = structure.resolve(steps)
    else { return nil }
    return PointDelegate.text(
      in: data, ancestor: ancestor, target: target, textNode: textStep / 2, offset: offset)
  }
}

extension XHTMLElementPath {
  fileprivate struct Structure {
    struct Node {
      var id: String?
      var children: [Int] = []
    }

    var nodes: [Node]

    func resolve(_ steps: [EPUBCFI.Step]) -> Int? {
      var current = 0
      var remaining = steps[...]
      if let asserted = steps.lastIndex(where: { $0.id != nil }), let id = steps[asserted].id {
        let indexed = walk(from: 0, steps[...asserted])
        if indexed.map({ nodes[$0].id }) != id,
          let found = nodes.firstIndex(where: { $0.id == id })
        {
          current = found
          remaining = steps[(asserted + 1)...]
        }
      }
      return walk(from: current, remaining)
    }

    private func walk(from start: Int, _ steps: ArraySlice<EPUBCFI.Step>) -> Int? {
      var current = start
      for step in steps {
        let children = nodes[current].children
        let child = step.index / 2 - 1
        guard child < children.count else { return nil }
        current = children[child]
      }
      return current
    }
  }

  fileprivate final class StructureDelegate: NSObject, XMLParserDelegate {
    private var nodes: [Structure.Node] = []
    private var stack: [Int] = []
    private var overflowed = false

    static func parse(_ data: Data) -> Structure? {
      let delegate = StructureDelegate()
      let parser = XMLParser(data: data)
      parser.shouldResolveExternalEntities = false
      parser.delegate = delegate
      guard parser.parse(), !delegate.overflowed, !delegate.nodes.isEmpty else { return nil }
      return Structure(nodes: delegate.nodes)
    }

    func parser(
      _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
      qualifiedName: String?, attributes: [String: String]
    ) {
      guard nodes.count < XHTMLElementPath.maximumElements else {
        overflowed = true
        parser.abortParsing()
        return
      }
      let index = nodes.count
      nodes.append(Structure.Node(id: attributes["id"]))
      if let parent = stack.last { nodes[parent].children.append(index) }
      stack.append(index)
    }

    func parser(
      _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
      qualifiedName: String?
    ) {
      stack.removeLast()
    }
  }

  /// Collects the text under the element whose start-order ordinal is `target`.
  fileprivate final class TextDelegate: NSObject, XMLParserDelegate {
    private let target: Int
    private var ordinal = -1
    private var depth = 0
    private var targetDepth: Int?
    private var text = ""
    private var bytes = 0
    private var done = false

    private init(target: Int) { self.target = target }

    static func text(of target: Int, in data: Data) -> String? {
      let delegate = TextDelegate(target: target)
      let parser = XMLParser(data: data)
      parser.shouldResolveExternalEntities = false
      parser.delegate = delegate
      _ = parser.parse()
      return delegate.done ? delegate.text : nil
    }

    func parser(
      _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
      qualifiedName: String?, attributes: [String: String]
    ) {
      ordinal += 1
      depth += 1
      if ordinal == target { targetDepth = depth }
    }

    func parser(
      _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
      qualifiedName: String?
    ) {
      if depth == targetDepth {
        done = true
        parser.abortParsing()
      }
      depth -= 1
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { append(string) }

    func parser(_ parser: XMLParser, foundCDATA cdataBlock: Data) {
      append(String(decoding: cdataBlock, as: UTF8.self))
    }

    private func append(_ string: String) {
      guard targetDepth != nil, bytes < XHTMLElementPath.maximumTextBytes else { return }
      for character in string {
        let size = character.utf8.count
        guard bytes + size <= XHTMLElementPath.maximumTextBytes else {
          bytes = XHTMLElementPath.maximumTextBytes
          return
        }
        text.append(character)
        bytes += size
      }
    }
  }

  /// Collects the text under `ancestor` up to the point `offset` UTF-16 units into the
  /// `textNode`-th text-node child of `target`.
  fileprivate final class PointDelegate: NSObject, XMLParserDelegate {
    private let ancestor: Int
    private let target: Int
    private let textNode: Int
    private var remaining: Int
    private var ordinal = -1
    private var depth = 0
    private var ancestorDepth: Int?
    private var targetDepth: Int?
    /// The target's text-node child being read, -1 before the first; `inTextNode` is whether the
    /// text arriving at the target's own level continues it.
    private var currentTextNode = -1
    private var inTextNode = false
    private var text = ""
    private var bytes = 0
    private var reached = false
    private var overflowed = false

    private init(ancestor: Int, target: Int, textNode: Int, offset: Int) {
      self.ancestor = ancestor
      self.target = target
      self.textNode = textNode
      self.remaining = offset
    }

    static func text(in data: Data, ancestor: Int, target: Int, textNode: Int, offset: Int)
      -> String?
    {
      let delegate = PointDelegate(
        ancestor: ancestor, target: target, textNode: textNode, offset: offset)
      let parser = XMLParser(data: data)
      parser.shouldResolveExternalEntities = false
      parser.delegate = delegate
      _ = parser.parse()
      return delegate.reached && !delegate.overflowed ? delegate.text : nil
    }

    func parser(
      _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
      qualifiedName: String?, attributes: [String: String]
    ) {
      if depth == targetDepth { inTextNode = false }
      ordinal += 1
      depth += 1
      if ordinal == ancestor { ancestorDepth = depth }
      if ordinal == target { targetDepth = ancestorDepth == nil ? nil : depth }
    }

    func parser(
      _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
      qualifiedName: String?
    ) {
      // Leaving the target or the ancestor without reaching the point: it is not there.
      if depth == targetDepth || depth == ancestorDepth {
        parser.abortParsing()
        return
      }
      depth -= 1
      if depth == targetDepth { inTextNode = false }
    }

    func parser(_ parser: XMLParser, foundComment comment: String) {
      if depth == targetDepth { inTextNode = false }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { read(string, parser) }

    func parser(_ parser: XMLParser, foundCDATA cdataBlock: Data) {
      read(String(decoding: cdataBlock, as: UTF8.self), parser)
    }

    private func read(_ string: String, _ parser: XMLParser) {
      guard ancestorDepth != nil, !reached else { return }
      guard depth == targetDepth else { return append(string, parser) }
      if !inTextNode {
        inTextNode = true
        currentTextNode += 1
      }
      guard currentTextNode == textNode else { return append(string, parser) }
      let units = Array(string.utf16.prefix(remaining))
      remaining -= units.count
      append(String(decoding: units, as: UTF16.self), parser)
      if remaining == 0 {
        reached = true
        parser.abortParsing()
      }
    }

    private func append(_ string: String, _ parser: XMLParser) {
      bytes += string.utf8.count
      guard bytes <= XHTMLElementPath.maximumTextBytes else {
        overflowed = true
        parser.abortParsing()
        return
      }
      text += string
    }
  }
}

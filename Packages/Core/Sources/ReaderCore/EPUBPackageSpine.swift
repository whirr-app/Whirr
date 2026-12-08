import Foundation

/// The OPF `<spine>` as a CFI sees it: every `<itemref>` in order, including `linear="no"` ones and
/// ones with no manifest match, plus `<spine>`'s even index among `<package>`'s element children.
///
/// Readium's reading order drops both kinds of itemref and keeps no `idref`, so it cannot give the
/// itemref numbering a CFI uses.
public struct EPUBPackageSpine: Equatable, Sendable {
  public struct Itemref: Equatable, Sendable {
    public let idref: String
    /// The manifest item's href resolved against the OPF's directory; nil without a manifest match.
    public let href: String?
    public let isLinear: Bool
  }

  public static let maximumItemrefs = 10_000
  public static let packageMediaType = "application/oebps-package+xml"

  public let itemrefs: [Itemref]
  /// The first CFI step: `<spine>`'s position among `<package>`'s element children, times two.
  public let spineStep: Int

  /// The OPF path from `META-INF/container.xml`: the first `rootfile` with the package media type.
  public static func packagePath(containerXML: Data) -> String? {
    let collector = ContainerCollector()
    guard Self.run(containerXML, delegate: collector) || collector.finished else { return nil }
    return collector.path
  }

  /// Parses the OPF; nil when it is malformed, has no `<spine>`, or exceeds the itemref bound.
  /// `packagePath` is the OPF's own path inside the archive; hrefs resolve against its directory.
  public init?(packageXML: Data, packagePath: String) {
    let collector = PackageCollector()
    guard Self.run(packageXML, delegate: collector), !collector.exceededBound,
      let spineStep = collector.spineStep
    else { return nil }
    let directory = packagePath.split(separator: "/", omittingEmptySubsequences: false)
      .dropLast().map(String.init)
    self.spineStep = spineStep
    self.itemrefs = collector.itemrefs.map { raw in
      Itemref(
        idref: raw.idref,
        href: collector.manifest[raw.idref].map { Self.resolve($0, in: directory) },
        isLinear: raw.isLinear)
    }
  }

  private static func run(_ data: Data, delegate: some XMLParserDelegate) -> Bool {
    let parser = XMLParser(data: data)
    parser.shouldResolveExternalEntities = false
    parser.delegate = delegate
    return parser.parse()
  }

  /// Joins a manifest href onto the OPF's directory, folding `.` and `..`; the result never climbs
  /// above the archive root. A fragment or query is dropped.
  static func resolve(_ href: String, in directory: [String]) -> String {
    let cleaned = href.prefix { $0 != "#" && $0 != "?" }
    var parts = cleaned.hasPrefix("/") ? [] : directory
    for component in cleaned.split(separator: "/", omittingEmptySubsequences: true) {
      if component == "." { continue }
      if component == ".." {
        if !parts.isEmpty { parts.removeLast() }
      } else {
        parts.append(String(component))
      }
    }
    return parts.joined(separator: "/")
  }

  private static func localName(_ name: String) -> String {
    name.split(separator: ":", omittingEmptySubsequences: false).last.map(String.init) ?? name
  }
}

extension EPUBPackageSpine {
  fileprivate final class ContainerCollector: NSObject, XMLParserDelegate {
    var path: String?
    var finished = false

    func parser(
      _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
      qualifiedName: String?, attributes: [String: String]
    ) {
      guard EPUBPackageSpine.localName(elementName) == "rootfile",
        attributes["media-type"] == EPUBPackageSpine.packageMediaType,
        let fullPath = attributes["full-path"], !fullPath.isEmpty
      else { return }
      path = fullPath
      finished = true
      parser.abortParsing()
    }
  }

  fileprivate final class PackageCollector: NSObject, XMLParserDelegate {
    struct RawItemref {
      let idref: String
      let isLinear: Bool
    }

    var itemrefs: [RawItemref] = []
    var manifest: [String: String] = [:]
    var spineStep: Int?
    var exceededBound = false
    private var depth = 0
    private var packageChildren = 0
    private var inSpine = false

    func parser(
      _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
      qualifiedName: String?, attributes: [String: String]
    ) {
      depth += 1
      let name = EPUBPackageSpine.localName(elementName)
      if depth == 2 {
        packageChildren += 1
        if name == "spine", spineStep == nil {
          spineStep = packageChildren * 2
          inSpine = true
        }
      } else if depth == 3, inSpine, name == "itemref" {
        guard itemrefs.count < EPUBPackageSpine.maximumItemrefs else {
          exceededBound = true
          parser.abortParsing()
          return
        }
        itemrefs.append(
          RawItemref(idref: attributes["idref"] ?? "", isLinear: attributes["linear"]?.lowercased() != "no"))
      } else if depth == 3, name == "item", let id = attributes["id"], let href = attributes["href"],
        manifest[id] == nil
      {
        manifest[id] = href
      }
    }

    func parser(
      _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
      qualifiedName: String?
    ) {
      if depth == 2 { inSpine = false }
      depth -= 1
    }
  }
}

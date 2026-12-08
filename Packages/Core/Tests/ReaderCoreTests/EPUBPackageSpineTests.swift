import Foundation
import Testing

@testable import ReaderCore

@Suite struct EPUBPackageSpineTests {

  private static func opf(
    beforeSpine: String = "", spine: String, manifest: String
  ) -> Data {
    Data(
      """
      <?xml version="1.0" encoding="UTF-8"?>
      <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Lorem</dc:title></metadata>
        \(beforeSpine)
        <manifest>\(manifest)</manifest>
        <spine>\(spine)</spine>
      </package>
      """.utf8)
  }

  private static let manifest = """
    <item id="c1" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="Text/two.xhtml" media-type="application/xhtml+xml"/>
    <item id="note" href="../Notes/note.xhtml" media-type="application/xhtml+xml"/>
    """

  // MARK: container.xml

  @Test func packagePathIsTheFirstOEBPSRootfile() {
    let container = Data(
      """
      <?xml version="1.0"?>
      <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles>
          <rootfile full-path="alt/other.pdf" media-type="application/pdf"/>
          <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          <rootfile full-path="second.opf" media-type="application/oebps-package+xml"/>
        </rootfiles>
      </container>
      """.utf8)

    #expect(EPUBPackageSpine.packagePath(containerXML: container) == "OEBPS/content.opf")
  }

  @Test func containerWithoutAPackageRootfileYieldsNil() {
    let container = Data(
      "<container><rootfiles><rootfile full-path=\"a.pdf\" media-type=\"application/pdf\"/></rootfiles></container>"
        .utf8)

    #expect(EPUBPackageSpine.packagePath(containerXML: container) == nil)
    #expect(EPUBPackageSpine.packagePath(containerXML: Data("not xml".utf8)) == nil)
  }

  // MARK: spine

  @Test func itemrefsKeepOrderLinearFlagAndResolvedHrefs() throws {
    let data = Self.opf(
      spine: """
        <itemref idref="c1"/><itemref idref="note" linear="no"/><itemref idref="c2" linear="yes"/>
        """,
      manifest: Self.manifest)

    let spine = try #require(EPUBPackageSpine(packageXML: data, packagePath: "OEBPS/content.opf"))

    #expect(spine.itemrefs.map(\.idref) == ["c1", "note", "c2"])
    #expect(spine.itemrefs.map(\.isLinear) == [true, false, true])
    #expect(
      spine.itemrefs.map(\.href) == ["OEBPS/Text/one.xhtml", "Notes/note.xhtml", "OEBPS/Text/two.xhtml"])
  }

  @Test func spineIsThirdUnderPackageByDefault() throws {
    let data = Self.opf(spine: "<itemref idref=\"c1\"/>", manifest: Self.manifest)

    let spine = try #require(EPUBPackageSpine(packageXML: data, packagePath: "content.opf"))

    // metadata, manifest, spine: step 6.
    #expect(spine.spineStep == 6)
  }

  @Test func spineStepFollowsItsRealPositionWhenNotThird() throws {
    let data = Self.opf(
      beforeSpine: "<guide/><bindings/>", spine: "<itemref idref=\"c1\"/>",
      manifest: Self.manifest)

    let spine = try #require(EPUBPackageSpine(packageXML: data, packagePath: "content.opf"))

    #expect(spine.spineStep == 10)
    #expect(spine.itemrefs.count == 1)
  }

  @Test func itemrefsWithoutAManifestMatchStillCountAndHaveNoHref() throws {
    let data = Self.opf(
      spine: "<itemref idref=\"ghost\"/><itemref idref=\"c1\"/><itemref/>",
      manifest: Self.manifest)

    let spine = try #require(EPUBPackageSpine(packageXML: data, packagePath: "content.opf"))

    #expect(spine.itemrefs.count == 3)
    #expect(spine.itemrefs[0].href == nil)
    #expect(spine.itemrefs[1].href == "Text/one.xhtml")
    #expect(spine.itemrefs[2].href == nil)
  }

  @Test func prefixedOPFElementsAreRecognised() throws {
    let data = Data(
      """
      <opf:package xmlns:opf="http://www.idpf.org/2007/opf">
        <opf:manifest><opf:item id="a" href="a.xhtml"/></opf:manifest>
        <opf:spine><opf:itemref idref="a"/></opf:spine>
      </opf:package>
      """.utf8)

    let spine = try #require(EPUBPackageSpine(packageXML: data, packagePath: "x.opf"))

    #expect(spine.spineStep == 4)
    #expect(spine.itemrefs.map(\.href) == ["a.xhtml"])
  }

  @Test func malformedOrSpinelessPackagesYieldNil() {
    #expect(EPUBPackageSpine(packageXML: Data("<package>".utf8), packagePath: "a.opf") == nil)
    #expect(
      EPUBPackageSpine(packageXML: Data("<package><manifest/></package>".utf8), packagePath: "a.opf")
        == nil)
  }

  @Test func itemrefCountIsBounded() {
    func package(itemrefs count: Int) -> Data {
      let refs = String(repeating: "<itemref idref=\"c1\"/>", count: count)
      return Self.opf(spine: refs, manifest: Self.manifest)
    }

    let atLimit = EPUBPackageSpine(
      packageXML: package(itemrefs: EPUBPackageSpine.maximumItemrefs), packagePath: "a.opf")
    let overLimit = EPUBPackageSpine(
      packageXML: package(itemrefs: EPUBPackageSpine.maximumItemrefs + 1), packagePath: "a.opf")

    #expect(atLimit?.itemrefs.count == EPUBPackageSpine.maximumItemrefs)
    #expect(overLimit == nil)
  }

  @Test func externalEntitiesAreNotResolved() throws {
    let data = Data(
      """
      <?xml version="1.0"?>
      <!DOCTYPE package [<!ENTITY secret SYSTEM "file:///etc/hosts">]>
      <package><manifest><item id="a" href="&secret;.xhtml"/></manifest>
      <spine><itemref idref="a"/></spine></package>
      """.utf8)

    let spine = EPUBPackageSpine(packageXML: data, packagePath: "a.opf")

    #expect(spine?.itemrefs.first?.href?.contains("localhost") != true)
    #expect(spine?.itemrefs.first?.href?.contains("127.0.0.1") != true)
  }

  @Test func hrefResolutionNeverClimbsAboveTheArchiveRoot() {
    #expect(EPUBPackageSpine.resolve("../../x.xhtml#frag", in: ["OEBPS"]) == "x.xhtml")
    #expect(EPUBPackageSpine.resolve("./a/./b.xhtml", in: []) == "a/b.xhtml")
    #expect(EPUBPackageSpine.resolve("/abs.xhtml", in: ["OEBPS"]) == "abs.xhtml")
  }
}

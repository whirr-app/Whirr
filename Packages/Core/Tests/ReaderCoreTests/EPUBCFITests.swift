import Foundation
import Testing

@testable import ReaderCore

@Suite struct EPUBCFITests {

  // MARK: epub.js shapes

  @Test func parsesAnEpubJs0393StyleCFIWithoutAssertions() throws {
    let cfi = try #require(EPUBCFI(parsing: "epubcfi(/6/14!/4/2/10/1:0)"))

    #expect(cfi.spineIndex == 6)
    #expect(cfi.elementSteps == [.init(index: 4), .init(index: 2), .init(index: 10)])
    #expect(cfi.textStep == 1)
    #expect(cfi.characterOffset == 0)
  }

  @Test func parsesAnEpubJs0388StyleCFIWithAssertions() throws {
    let cfi = try #require(
      EPUBCFI(parsing: "epubcfi(/6/8[chap03]!/4[body01]/10[para05]/3:12)"))

    #expect(cfi.spineIndex == 3)
    #expect(cfi.elementSteps == [.init(index: 4, id: "body01"), .init(index: 10, id: "para05")])
    #expect(cfi.textStep == 3)
    #expect(cfi.characterOffset == 12)
  }

  @Test func parsesAnElementTerminatingCFI() throws {
    let cfi = try #require(EPUBCFI(parsing: "epubcfi(/6/2!/4/6)"))

    #expect(cfi.spineIndex == 0)
    #expect(cfi.elementSteps.map(\.index) == [4, 6])
    #expect(cfi.textStep == nil)
    #expect(cfi.characterOffset == nil)
  }

  // MARK: ranges and escapes

  @Test func rangeCFIResolvesToItsStart() throws {
    let cfi = try #require(
      EPUBCFI(parsing: "epubcfi(/6/10!/4/2,/6/1:0,/8/1:9)"))

    #expect(cfi.spineIndex == 4)
    #expect(cfi.elementSteps.map(\.index) == [4, 2, 6])
    #expect(cfi.textStep == 1)
    #expect(cfi.characterOffset == 0)
  }

  @Test func caretEscapesInAssertionsAreHonoured() throws {
    let cfi = try #require(
      EPUBCFI(parsing: "epubcfi(/6/4!/4/2[a^]b^,c^[d^^e^;f]/1:3)"))

    #expect(cfi.elementSteps == [.init(index: 4), .init(index: 2, id: "a]b,c[d^e;f")])
  }

  @Test func assertionParametersAreIgnored() throws {
    let cfi = try #require(EPUBCFI(parsing: "epubcfi(/6/4[x;vnd.example=1]!/4/2[para;s=b])"))

    #expect(cfi.elementSteps.last?.id == "para")
  }

  @Test func offsetMayCarryATextAssertion() throws {
    let cfi = try #require(EPUBCFI(parsing: "epubcfi(/6/4!/4/2/1:7[lorem,ipsum])"))

    #expect(cfi.characterOffset == 7)
  }

  // MARK: fail-closed inputs

  @Test(arguments: [
    "",
    "epubcfi()",
    "epubcfi(/6/14)",
    "epubcfi(/6!/4/2)",
    "epubcfi(/6/14!)",
    "epubcfi(/6/14!/4/2!/4)",
    "epubcfi(/6/14/2!/4/2)",
    "epubcfi(/6/13!/4/2)",
    "epubcfi(/6/0!/4/2)",
    "epubcfi(/6/14!/4/3/2)",
    "epubcfi(/6/14!/4/0)",
    "epubcfi(/6/14!/4/2:)",
    "epubcfi(/6/14!/4/2:1:2)",
    "epubcfi(/6/14!/4/2~1.5)",
    "epubcfi(/6/14!/4/2@1:1)",
    "epubcfi(/6/14!/4/2[unterminated)",
    "epubcfi(/6/14!/4/2[a[b]])",
    "epubcfi(/6/14!/4/2^)",
    "epubcfi(/6/14!/4/2,/6)",
    "epubcfi(/6/14!/4/2,/6,)",
    "epubcfi(/6/14!/4/2,/6/1:0,/8/1:9,/9)",
    "epubcfi(/6/14!/4/99999999999)",
    "epubcfi(/6/14!/4//2)",
    "/6/14!/4/2",
    "epubcfi(/6/14!/4/2",
    "EPUBCFI(/6/14!/4/2)",
    "5",
  ])
  func malformedInputFailsClosed(input: String) {
    #expect(EPUBCFI(parsing: input) == nil)
  }

  @Test func oneBaseStepFailsClosed() {
    #expect(EPUBCFI(parsing: "epubcfi(/6!/4/2)") == nil)
    #expect(EPUBCFI(parsing: "epubcfi(/6/4/2!/4/2)") == nil)
  }

  @Test func stepCountIsBounded() {
    let atLimit = "epubcfi(/6/4!" + String(repeating: "/2", count: EPUBCFI.maximumSteps - 2) + ")"
    let overLimit = "epubcfi(/6/4!" + String(repeating: "/2", count: EPUBCFI.maximumSteps - 1) + ")"

    #expect(EPUBCFI(parsing: atLimit) != nil)
    #expect(EPUBCFI(parsing: overLimit) == nil)
  }

  @Test func oversizedInputFailsClosed() {
    let id = String(repeating: "a", count: ReadingPosition.maximumStringBytes)

    #expect(EPUBCFI(parsing: "epubcfi(/6/4!/4/2[\(id)])") == nil)
  }

  // MARK: outbound formatter

  @Test func formatsTheOutboundShape() {
    #expect(
      EPUBCFI.outbound(spineStep: 6, itemrefIndex: 6, elementSteps: [4, 2, 10])
        == "epubcfi(/6/14!/4/2/10)")
  }

  @Test func formattedOutputParsesBack() throws {
    let text = try #require(
      EPUBCFI.outbound(spineStep: 8, itemrefIndex: 0, elementSteps: [4, 12, 2]))
    let cfi = try #require(EPUBCFI(parsing: text))

    #expect(cfi.spineIndex == 0)
    #expect(cfi.elementSteps.map(\.index) == [4, 12, 2])
    #expect(cfi.elementSteps.allSatisfy { $0.id == nil })
  }

  @Test func formatterRefusesWhatEpubJsCannotPlace() {
    // Body itself, a path not starting at body, and odd or zero steps.
    #expect(EPUBCFI.outbound(spineStep: 6, itemrefIndex: 0, elementSteps: [4]) == nil)
    #expect(EPUBCFI.outbound(spineStep: 6, itemrefIndex: 0, elementSteps: []) == nil)
    #expect(EPUBCFI.outbound(spineStep: 6, itemrefIndex: 0, elementSteps: [2, 2]) == nil)
    #expect(EPUBCFI.outbound(spineStep: 6, itemrefIndex: 0, elementSteps: [4, 3]) == nil)
    #expect(EPUBCFI.outbound(spineStep: 6, itemrefIndex: 0, elementSteps: [4, 0]) == nil)
    #expect(EPUBCFI.outbound(spineStep: 6, itemrefIndex: 0, elementSteps: [4, -2]) == nil)
    // A spine step that is odd or zero, and itemref indexes out of range.
    #expect(EPUBCFI.outbound(spineStep: 5, itemrefIndex: 0, elementSteps: [4, 2]) == nil)
    #expect(EPUBCFI.outbound(spineStep: 0, itemrefIndex: 0, elementSteps: [4, 2]) == nil)
    #expect(EPUBCFI.outbound(spineStep: 6, itemrefIndex: -1, elementSteps: [4, 2]) == nil)
    #expect(
      EPUBCFI.outbound(
        spineStep: 6, itemrefIndex: EPUBPackageSpine.maximumItemrefs, elementSteps: [4, 2]) == nil)
  }

  @Test func formatterRefusesTooManyStepsOrTooManyBytes() {
    let tooMany = [4] + Array(repeating: 2, count: EPUBCFI.maximumSteps)
    #expect(EPUBCFI.outbound(spineStep: 6, itemrefIndex: 0, elementSteps: tooMany) == nil)

    let wide = [4] + Array(repeating: 999_999_998, count: 28)
    #expect(EPUBCFI.outbound(spineStep: 6, itemrefIndex: 0, elementSteps: wide) == nil)

    let narrow = [4] + Array(repeating: 2, count: 20)
    #expect(
      EPUBCFI.outbound(spineStep: 6, itemrefIndex: 0, elementSteps: narrow)?.utf8.count ?? 0
        <= EPUBCFI.maximumOutboundBytes)
  }
}

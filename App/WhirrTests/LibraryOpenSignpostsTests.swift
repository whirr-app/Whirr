import Testing

@testable import Whirr

@MainActor
@Suite struct LibraryOpenSignpostsTests {
  @Test func onlyTheOpenedScreenReachesItsMilestones() {
    let signposts = LibraryOpenSignposts()
    let opened = LibraryOpenScreen.creator(.author(id: "b", libraryID: "lib"))
    signposts.consumed(opened)
    signposts.reached(.appeared, on: .creator(.author(id: "a", libraryID: "lib")))
    #expect(signposts.outstanding == [.appeared, .titled, .populated])
    signposts.reached(.appeared, on: opened)
    signposts.reached(.titled, on: opened)
    #expect(signposts.outstanding == [.populated])
  }

  @Test func aNewOpenAbandonsTheLastOne() {
    let signposts = LibraryOpenSignposts()
    signposts.consumed(.book("a"))
    signposts.consumed(.episode("show", "ep"))
    signposts.reached(.populated, on: .book("a"))
    #expect(signposts.outstanding == [.appeared, .titled, .populated])
    signposts.consumed(nil)
    #expect(signposts.outstanding.isEmpty)
  }
}

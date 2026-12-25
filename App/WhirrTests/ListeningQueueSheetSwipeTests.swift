import AppModel
import DesignSystem
import Persistence
import Testing

@testable import Whirr

/// The leading swipes, Move to Top and Move to Bottom (UN.5), and their long-press mirror, which
/// SC 2.5.7 asks for because a swipe is a dragging movement.
@Suite("Up Next jump swipes")
struct ListeningQueueSheetSwipeTests {
  private typealias Presentation = ListeningQueueSheetPresentation

  @Test("Move to Top is offered below the first row, Move to Bottom above the last")
  func jumpsPerPosition() {
    #expect(Presentation.queueJumps(position: 0, total: 3) == [.bottom])
    #expect(Presentation.queueJumps(position: 1, total: 3) == [.top, .bottom])
    #expect(Presentation.queueJumps(position: 2, total: 3) == [.top])
    #expect(Presentation.queueJumps(position: 0, total: 1).isEmpty)
  }

  @Test("a jump lands at the queue's first or last position")
  func destinations() {
    #expect(Presentation.destination(of: .top, total: 4) == 0)
    #expect(Presentation.destination(of: .bottom, total: 4) == 3)
  }

  @Test("the long press lists the same jumps, before removal")
  func longPressMirrorsTheSwipes() {
    let actions = Presentation.rowContextActions(for: .podcast, jumps: [.top, .bottom])
    #expect(
      actions.map(\.id) == [
        "play-now", "open-item", "move-to-top", "move-to-bottom", "remove-from-up-next",
      ])
    #expect(actions[2].label == "Move to Top")
    #expect(actions[3].label == "Move to Bottom")
  }
}

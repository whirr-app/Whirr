import AppModel
import CarPlay

/// Smart lists in the car: the open path for a list's observed screen, its entries' items, and
/// leaving a list that was deleted on the phone.
extension CarPlayCoordinator {
  /// Pushes a list once its first rows have an answer, as `open(_:_:)` does for a paged list.
  /// A list that is not pushed is closed again, so no observation outlives its screen.
  func openSmartList(_ id: Int64, _ completion: @escaping () -> Void) {
    guard isConnected, let graph else {
      completion()
      return
    }
    let screen = CarPlayScreen.list(.smartList(id: id))
    let origin = navigation.top
    let tab = selectedTab
    graph.openSmartList(id)
    Task { [weak self] in
      await graph.smartListSettled(id)
      defer { completion() }
      guard let self, self.graph?.generation == graph.generation else {
        graph.closeSmartList(id)
        return
      }
      // The listener moved on while the list was read: the push is no longer theirs.
      let stayed = self.navigation.top == origin && self.selectedTab == tab
      if stayed == false || self.show(screen) == false, self.screens[screen] == nil {
        graph.closeSmartList(id)
      }
    }
  }

  /// The ids of the smart lists whose screens are held.
  var heldSmartLists: [Int64] {
    screens.keys.compactMap { if case .list(.smartList(let id)) = $0 { id } else { nil } }
  }

  /// A list deleted on the phone leaves the car: its screen, and everything above it, is popped.
  func leaveDeletedSmartLists() {
    guard let graph else { return }
    let stack = navigation.stack
    guard
      let index = stack.firstIndex(where: {
        if case .list(.smartList(let id)) = $0 { graph.smartListState(id) == .gone } else { false }
      }), index > 0
    else { return }
    let parent = stack[index - 1]
    // Navigation re-renders; it must not run inside the tracked render that noticed the deletion.
    Task { @MainActor [weak self] in
      guard let self, self.navigation.stack.count > index, self.navigation.stack[index] == stack[index] else {
        return
      }
      self.show(parent)
    }
  }

  func smartListTitle(_ screen: CarPlayScreen) -> String? {
    guard case .list(.smartList(let id)) = screen, case .list(let name, _)? = graph?.smartListState(id) else {
      return nil
    }
    return name
  }

  func playListItem(listID: Int64, name: String) -> CPListItem {
    let item = CPListItem(text: "Play \(name)", detailText: nil)
    item.handler = { [weak self] _, completion in
      self?.select(.playList(listID: listID), completion) ?? completion()
    }
    return item
  }

  func stopRunItem(name: String) -> CPListItem {
    let item = CPListItem(text: "Stop \(name)", detailText: "Up Next plays next")
    item.handler = { [weak self] _, completion in
      guard let graph = self?.graph else {
        completion()
        return
      }
      Task {
        await graph.stopSmartListRun()
        completion()
      }
    }
    return item
  }
}

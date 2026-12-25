import AppModel
import PlayerCore
import SwiftUI
import Testing
import UIKit

@testable import Whirr

/// The receipt pill is one VoiceOver stop whichever form it takes, carrying its spoken duration
/// and Dismiss. Asserted on the resolved UIKit tree: the glass container and the
/// `ViewThatFits` inside the pill can otherwise leave its text as separate elements.
@MainActor
@Suite("Ad skip receipt accessibility", .serialized)
struct AdSkipReceiptAccessibilityTests {

  private static let bounds = CGRect(x: 0, y: 0, width: 402, height: 200)

  @Test("a receipt without Undo is one element with its announcement and Dismiss")
  func endingReceiptIsOneElement() async {
    await expectOneElement(endsItem: true)
  }

  @Test("a receipt with Undo is one element with its announcement and Dismiss")
  func undoReceiptIsOneElement() async {
    await expectOneElement(endsItem: false)
  }

  // Identifiers are not asserted: the in-process tree does not surface them, even for a `Button`.
  private func expectOneElement(endsItem: Bool) async {
    let receipt = PlaybackSkipReceipt(
      range: PlayerSkipRange(start: 49, end: 183, endsItem: endsItem), sequence: 1)
    let announcement = AdSkipReceiptPresentation.announcement(for: receipt)
    let elements = await hostAndCollectElements(
      AdSkipReceiptCapsule(receipt: receipt, onUndo: {}, onDismiss: {}))

    let summary = elements.map { "\($0.accessibilityLabel ?? "") | \($0.accessibilityValue ?? "")" }
    #expect(elements.count == 1, "expected one element, found \(summary)")
    let element = elements.first
    let spoken = [element?.accessibilityLabel, element?.accessibilityValue].compactMap { $0 }
    #expect(spoken.contains(announcement), "the announcement is missing: \(summary)")
    #expect(
      element?.accessibilityCustomActions?.contains { $0.name == "Dismiss" } == true,
      "the Dismiss action is missing")
  }

  // MARK: - Hosting

  private func hostAndCollectElements(_ view: some View) async -> [NSObject] {
    await withKeyWindow(bounds: Self.bounds) { scope in
      #expect(
        enableAccessibilityRuntimeForTests(),
        "the accessibility runtime is off, so no tree exists to assert against")
      let controller = scope.host(view)
      controller.view.setNeedsLayout()
      controller.view.layoutIfNeeded()
      var elements: [NSObject] = []
      walk(scope.window, depth: 0, into: &elements)
      return elements
    }
  }

  /// Leaves only: the elements VoiceOver stops on.
  private func walk(_ object: Any, depth: Int, into elements: inout [NSObject]) {
    guard depth < 40, let node = object as? NSObject else { return }
    if node.isAccessibilityElement {
      elements.append(node)
      return
    }
    let count = node.accessibilityElementCount()
    if count != NSNotFound, count > 0 {
      var emittedAny = false
      for index in 0..<count {
        if let child = node.accessibilityElement(at: index) {
          walk(child, depth: depth + 1, into: &elements)
          emittedAny = true
        }
      }
      if emittedAny { return }
    }
    if let children = node.accessibilityElements, children.isEmpty == false {
      for child in children { walk(child, depth: depth + 1, into: &elements) }
      return
    }
    if let view = node as? UIView {
      for subview in view.subviews where subview.isHidden == false && subview.alpha > 0.01 {
        walk(subview, depth: depth + 1, into: &elements)
      }
    }
  }
}

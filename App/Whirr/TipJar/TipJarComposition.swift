import AppModel
import Foundation
import SwiftUI

/// The process-lifetime Tip Jar: one store, one marker, and the launch listener that finishes tip
/// transactions StoreKit delivers outside a purchase.
enum TipJarComposition {
  static let preference = UserDefaultsTipPromptPreference()
  static let store = TipJarStore(
    backend: StoreKitTipBackend(), marking: preference,
    recordFirstSeen: { preference.firstSeen(recordingIfAbsent: $0) })

  /// Runs for the life of the process; call from its own launch `.task`.
  static func runForLaunch() async {
    await StoreKitTipBackend.listen { store.noteDeliveredTip() }
  }
}

private struct TipJarKey: EnvironmentKey {
  static let defaultValue: TipJarStore? = nil
}

extension EnvironmentValues {
  /// The Tip Jar for Settings, Stats and Home's card; nil hides all three.
  var tipJar: TipJarStore? {
    get { self[TipJarKey.self] }
    set { self[TipJarKey.self] = newValue }
  }
}

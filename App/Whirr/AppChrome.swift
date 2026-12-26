import DesignSystem
import SwiftUI
import UIKit

/// The app's own chrome styling, applied once at the scene root.
enum AppChrome {
  /// The neutral app tint for controls that name no colour. Read by name because SwiftUI under the
  /// iOS 26 SDK ignores the catalog's global accent and falls back to system blue.
  /// `ExpandedPlayerView`, item detail and the login flow set their own.
  static let tint = Color("AccentColor")

  // Foregrounds are independent of the switch and filled-button background.
  static let promptInk = Color(
    uiColor: UIColor { traits in
      UIColor(white: traits.userInterfaceStyle == .dark ? 0.82 : 0.30, alpha: 1)
    })
  static let actionInk = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 0.65, green: 0.82, blue: 1, alpha: 1)
        : UIColor(red: 0.12, green: 0.23, blue: 0.35, alpha: 1)
    })
  static let destructiveInk = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 1, green: 0.52, blue: 0.52, alpha: 1)
        : UIColor(red: 0.73, green: 0.05, blue: 0.09, alpha: 1)
    })

  /// Whirr's navy for switch on-states in Settings and the setup flow (`SetupFlowView.tint`). Dark
  /// uses a lifted, desaturated navy: the pale `brandInk` loses a switch's white thumb, the light
  /// navy its track. Clears 4.5:1 against white for `.borderedProminent` labels.
  static let brandTint = Color(
    uiColor: UIColor { traits in
      let rgb =
        traits.userInterfaceStyle == .dark
        ? WhirrRGBColor(88.0 / 255.0, 120.0 / 255.0, 154.0 / 255.0)
        : WhirrColorToken.brandInk.lightRGB
      return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    })

  /// The native sidebar draws white labels and symbols over the selected tab's tint.
  static func tabTint(
    for sizeClass: UserInterfaceSizeClass?, placement: TabBarPlacement? = nil, scheme: ColorScheme? = nil
  ) -> Color {
    if placement == .topBar, scheme == .dark { return tint }
    return sizeClass == .regular ? brandTint : tint
  }

  /// The tint of a `List(selection:)` multiselect circle, which always draws a white tick: `tint`
  /// is near-white in dark appearance, so this navy carries a white mark in both.
  static let selectionMarkTint = brandTint

  /// The label colour that reads on top of `tint`. `.borderedProminent` paints its label white
  /// whatever the tint, and `tint` is near-white in dark mode, so a prominent button must state
  /// this itself. The system background is the inverse in both appearances because `tint` tracks
  /// them.
  static let onTint = Color(uiColor: .systemBackground)
}

extension View {
  /// A neutral or artwork-tinted capsule paired with legible label ink.
  /// A prominent style paints its label white whatever the tint, and `AppChrome.tint` is
  /// near-white in dark appearance, so the tint and ink are stated together here rather than at
  /// each call site. A progress spinner inside the label needs `.tint(AppChrome.onTint)` itself.
  func appPrimaryCapsule(accent: Color? = nil) -> some View {
    let colors = accent.map { legibleAccentColors(for: $0) }
    return tint(colors?.fill ?? AppChrome.tint)
      .foregroundStyle(colors?.ink ?? AppChrome.onTint)
      .buttonStyle(.glassProminent)
      .buttonBorderShape(.capsule)
  }
}

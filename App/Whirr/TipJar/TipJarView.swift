import AppModel
import DesignSystem
import SwiftUI

/// Settings › About › Tip Jar, also opened from Home's tip card and the Stats screen. Three
/// one-off tips; nothing is unlocked and nothing nags.
struct TipJarView: View {
  let store: TipJarStore

  var body: some View {
    List {
      Section {
        TipJarHeader(thanked: store.lastOutcome == .thanked)
          .listRowBackground(Color.clear)
          .listRowInsets(EdgeInsets())
      }
      Section {
        if store.canSell {
          ForEach(store.products) { product in
            TipJarRow(
              product: product,
              isPurchasing: store.purchasing == product.id,
              isDisabled: store.purchasing != nil
            ) {
              Task { await store.purchase(product) }
            }
          }
        } else if store.phase == .loading || store.phase == .idle {
          ProgressView()
            .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
        } else {
          Text(TipJarCopy.unavailable)
            .foregroundStyle(WhirrColorToken.textSecondary.color)
        }
      } footer: {
        footer
      }
    }
    .navigationTitle(TipJarCopy.title)
    .navigationBarTitleDisplayMode(.inline)
    .animation(.snappy, value: store.lastOutcome)
    .task { await store.load() }
  }

  @ViewBuilder
  private var footer: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
      // A tip gets the heart's bounce and nothing more.
      switch store.lastOutcome {
      case .pending: Text(TipJarCopy.pending)
      case .failed: Text(TipJarCopy.unavailable)
      case .thanked, .cancelled, nil: EmptyView()
      }
      if store.isTestEnvironment {
        Text(TipJarCopy.testFlight)
      }
    }
    .padding(.top, WhirrSpacing.xxSmall)
  }
}

/// The heart and the note. The heart bounces once when a tip is thanked.
private struct TipJarHeader: View {
  let thanked: Bool

  var body: some View {
    VStack(spacing: WhirrSpacing.medium) {
      Image(systemName: "heart.fill")
        .font(.system(size: 34, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: 76, height: 76)
        .background(AppChrome.brandTint.gradient, in: Circle())
        .symbolEffect(.bounce, value: thanked)
        .accessibilityHidden(true)
      Text(TipJarCopy.note)
        .font(WhirrTypeToken.body.font)
        .foregroundStyle(WhirrColorToken.textSecondary.color)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, WhirrSpacing.medium)
    .padding(.vertical, WhirrSpacing.small)
  }
}

/// One tip: a symbol, its name, and its price as the action.
private struct TipJarRow: View {
  let product: TipProduct
  let isPurchasing: Bool
  let isDisabled: Bool
  let purchase: () -> Void

  var body: some View {
    Button(action: purchase) {
      HStack(spacing: WhirrSpacing.small) {
        Image(systemName: Self.symbol(for: product.id))
          .font(.system(size: 18, weight: .semibold))
          .foregroundStyle(AppChrome.brandTint)
          .frame(width: 40, height: 40)
          .background(
            AppChrome.brandTint.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        Text(product.displayName)
          .font(WhirrTypeToken.body.font.weight(.medium))
          .foregroundStyle(WhirrColorToken.textPrimary.color)
        Spacer(minLength: WhirrSpacing.small)
        price
      }
      .frame(minHeight: WhirrMetric.minimumTouchTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isDisabled)
    .opacity(isDisabled && isPurchasing == false ? 0.45 : 1)
    .accessibilityLabel("\(product.displayName), \(product.displayPrice)")
  }

  private var price: some View {
    ZStack {
      Text(product.displayPrice).opacity(isPurchasing ? 0 : 1)
      if isPurchasing {
        ProgressView().tint(AppChrome.onTint)
      }
    }
    .font(WhirrTypeToken.subheadline.font.weight(.semibold).monospacedDigit())
    .foregroundStyle(AppChrome.onTint)
    .padding(.horizontal, WhirrSpacing.medium)
    .padding(.vertical, WhirrSpacing.xSmall)
    .background(AppChrome.tint, in: Capsule())
  }

  /// Bigger tips get a bigger gesture, in `TipJarStore.productIDs` order. Unknown IDs get the heart.
  private static let symbols = ["cup.and.saucer.fill", "fork.knife", "gift.fill"]

  static func symbol(for productID: String) -> String {
    guard let index = TipJarStore.productIDs.firstIndex(of: productID), symbols.indices.contains(index)
    else { return "heart.fill" }
    return symbols[index]
  }
}
